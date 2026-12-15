# frozen_string_literal: true

require_relative "test_helper"

class TestLockfile < Minitest::Test
  include TestSupport

  def test_reads_gems_and_checksums
    l = lock
    assert l.checksums?
    assert_equal %w[rake-13.4.2 thor-1.4.0], l.gems.map(&:full_name)
    assert_equal RAKE_SHA, l.gems.first.sha256
    assert_equal "https://rubygems.org/", l.gems.first.remote
  end

  def test_platform_gems_split_on_first_dash
    text = <<~LOCK
      GEM
        remote: https://rubygems.org/
        specs:
          nokogiri (1.19.7-x86_64-linux-gnu)
          nokogiri (1.19.7)

      CHECKSUMS
        nokogiri (1.19.7) sha256=AA
        nokogiri (1.19.7-x86_64-linux-gnu) sha256=bb
    LOCK
    gems = Gemattest::Lockfile.new(text).gems
    assert_equal %w[nokogiri-1.19.7-x86_64-linux-gnu nokogiri-1.19.7], gems.map(&:full_name)
    assert_equal %w[bb aa], gems.map(&:sha256)
    assert_equal "1.19.7", gems.first.version
  end

  def test_missing_checksum_section
    text = lock_text.sub(/CHECKSUMS.*?\n\n/m, "")
    l = Gemattest::Lockfile.new(text)
    refute l.checksums?
    assert(l.gems.all? { |g| g.sha256.nil? })
  end

  def test_git_and_path_sources_are_listed_separately
    text = <<~LOCK
      GIT
        remote: https://github.com/example/widget.git
        revision: abc
        specs:
          widget (0.1.0)

      PATH
        remote: .
        specs:
          app (1.0.0)

      GEM
        remote: https://rubygems.org/
        specs:
          rake (13.4.2)
    LOCK
    l = Gemattest::Lockfile.new(text)
    assert_equal ["rake"], l.gems.map(&:name)
    assert_equal ["widget (0.1.0, git)", "app (1.0.0, path)"], l.other_sources
  end

  def test_rejects_non_lockfile
    assert_raises(Gemattest::LockfileError) { Gemattest::Lockfile.new("hello\n") }
    assert_raises(Gemattest::LockfileError) { Gemattest::Lockfile.load("/nonexistent/Gemfile.lock") }
  end
end
