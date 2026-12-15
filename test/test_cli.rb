# frozen_string_literal: true

require_relative "test_helper"

class TestCLI < Minitest::Test
  include TestSupport

  def setup
    # `bundle exec` sets BUNDLE_GEMFILE, which would point the CLI at this
    # repository's own lockfile.
    @gemfile = ENV.delete("BUNDLE_GEMFILE")
    @dir = Dir.mktmpdir("gemattest")
    File.write(File.join(@dir, "Gemfile.lock"), lock_text)
  end

  def teardown
    FileUtils.rm_rf(@dir)
    ENV["BUNDLE_GEMFILE"] = @gemfile if @gemfile
  end

  def cli(*argv, overrides: {})
    out = StringIO.new
    err = StringIO.new
    code = Dir.chdir(@dir) do
      Gemattest::CLI.start(argv, out: out, err: err, index: index(overrides), verifier: verifier)
    end
    [code, out.string, err.string]
  end

  def git(*args)
    system("git", "-C", @dir, *args, out: File::NULL, err: File::NULL) or flunk("git #{args.join(" ")} failed")
  end

  def pins_file
    File.join(@dir, "Gemfile.attest")
  end

  def test_version_and_usage
    assert_equal [0, "gemattest #{Gemattest::VERSION}\n", ""], cli("--version")
    code, out, = cli
    assert_equal 2, code
    assert_match "Commands:", out
    assert_equal 2, cli("frobnicate")[0]
    assert_equal 2, cli("verify", "--bogus")[0]
  end

  def test_pin_writes_file_then_verify_passes
    code, out, = cli("pin")
    assert_equal 0, code
    assert_match "pinned", out
    assert_equal [RAKE_ID], Gemattest::Pins.load(pins_file).identities("rake")
    code, out, = cli("verify")
    assert_equal 0, code, out
    code, = cli("verify", "--strict")
    assert_equal 1, code
  end

  def test_pin_check_writes_nothing
    code, = cli("pin", "--check")
    assert_equal 1, code
    refute File.exist?(pins_file)
    cli("pin")
    assert_equal 0, cli("pin", "--check")[0]
  end

  def test_verify_catches_swapped_publisher
    cli("pin")
    text = File.read(pins_file).sub("ruby/rake", "evil/rake")
    File.write(pins_file, text)
    code, out, = cli("verify")
    assert_equal 1, code
    assert_match "mismatch", out
  end

  def test_json_output
    cli("pin")
    code, out, = cli("verify", "--format", "json")
    assert_equal 0, code
    data = JSON.parse(out)
    assert_equal "verify", data["command"]
    rake = data["findings"].find { |f| f["gem"] == "rake" }
    assert_equal "ok", rake["status"]
    assert_equal [RAKE_ID], rake["identities"]
  end

  def test_github_and_markdown_output
    File.write(pins_file, Gemattest::Pins.new({}).tap do |p|
      p.set("rake", [RAKE_ID.merge("repository" => "evil/rake")])
    end.dump)
    code, out, = cli("verify", "--format", "github")
    assert_equal 1, code
    assert_match(/^::error file=Gemfile.attest/, out)
    code, out, = cli("verify", "--format", "markdown")
    assert_equal 1, code
    assert_match "| rake-13.4.2 | mismatch |", out
  end

  def test_missing_lockfile_is_usage_error
    code, _, err = cli("verify", "--lockfile", "nope.lock")
    assert_equal 2, code
    assert_match "nope.lock", err
  end

  def test_diff_against_git_baseline
    git("init", "-q", "-b", "main")
    git("config", "user.email", "test@example.com")
    git("config", "user.name", "test")
    git("add", "Gemfile.lock")
    git("commit", "-q", "-m", "lock")
    # No pin file at the base yet: everything is new.
    cli("pin")
    code, out, = cli("diff", "git:HEAD")
    assert_equal 0, code, out
    git("add", "Gemfile.attest")
    git("commit", "-q", "-m", "pins")
    File.write(pins_file, File.read(pins_file).sub("ruby/rake", "evil/rake"))
    code, out, = cli("diff", "git:HEAD")
    assert_equal 1, code
    assert_match "changed", out
    code, = cli("diff", "git:HEAD", "git:HEAD")
    assert_equal 0, code
    code, _, err = cli("diff", "git:no-such-ref")
    assert_equal 2, code
    refute_empty err
  end
end
