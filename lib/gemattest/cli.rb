# frozen_string_literal: true

require "open3"
require "optparse"
require_relative "check"
require_relative "report"
require_relative "version"

module Gemattest
  # `gemattest pin|verify|diff`, also reachable as `bundle attest ...`.
  class CLI
    EXIT_OK = 0
    EXIT_FAIL = 1
    EXIT_USAGE = 2

    USAGE = <<~TEXT
      Usage: gemattest COMMAND [options]

      Pin and verify who published each gem in Gemfile.lock, using the Sigstore
      attestations RubyGems.org stores for each .gem file.

      Commands:
        pin       verify attestations and record publisher identities in Gemfile.attest
        verify    require every locked gem to be attested by its pinned publisher
        diff      compare two pin files offline: gemattest diff git:origin/main
    TEXT

    def self.start(argv = ARGV, out: $stdout, err: $stderr, index: nil, verifier: nil)
      new(out: out, err: err, index: index, verifier: verifier).run(argv.dup)
    end

    def initialize(out:, err:, index: nil, verifier: nil)
      @out = out
      @err = err
      @index = index
      @verifier = verifier
      @opts = { format: "text", jobs: 8, ignore: [], accept: [], strict: false, check: false,
                prune: true, verbose: false, offline: ENV["GEMATTEST_OFFLINE"] == "1" }
    end

    def run(argv)
      command = argv.shift
      case command
      when "pin", "verify", "diff" then nil
      when "-v", "--version"
        @out.puts "gemattest #{VERSION}"
        return EXIT_OK
      when nil, "-h", "--help", "help"
        @out.puts USAGE
        return command.nil? ? EXIT_USAGE : EXIT_OK
      else
        @err.puts "gemattest: unknown command #{command.inspect}\n\n#{USAGE}"
        return EXIT_USAGE
      end
      rest = parser(command).parse(argv)
      send(command, rest)
    rescue OptionParser::ParseError, LockfileError, PinsError, TrustRootError => e
      @err.puts "gemattest: #{e.message}"
      EXIT_USAGE
    end

    private

    def parser(command)
      OptionParser.new do |o|
        o.banner = "Usage: gemattest #{command} [options]#{" BASE [HEAD]" if command == "diff"}"
        o.on("--lockfile PATH", "Gemfile.lock to read (default: Gemfile.lock, or $BUNDLE_GEMFILE.lock)") do |v|
          @opts[:lockfile] = v
        end
        o.on("--pins PATH", "pin file (default: Gemfile.attest next to the lockfile)") { |v| @opts[:pins] = v }
        o.on("--format FORMAT", %w[text json markdown github], "text, json, markdown or github") do |v|
          @opts[:format] = v
        end
        o.on("-v", "--verbose", "also list passing entries") { @opts[:verbose] = true }
        o.on("--strict", "also fail on gems without a pinned identity") { @opts[:strict] = true } if command != "pin"
        next if command == "diff"

        o.on("--offline", "use the Sigstore trust root bundled with the sigstore gem") { @opts[:offline] = true }
        o.on("-j", "--jobs N", Integer, "parallel requests (default 8)") { |v| @opts[:jobs] = v }
        o.on("--ignore GEM", "skip a gem (repeatable)") { |v| @opts[:ignore] << v }
        next unless command == "pin"

        o.on("--accept GEM", "accept a changed publisher for this gem (repeatable)") { |v| @opts[:accept] << v }
        o.on("--check", "write nothing; exit 1 if pins are missing or would change") { @opts[:check] = true }
        o.on("--no-prune", "keep pins for gems no longer in the lockfile") { @opts[:prune] = false }
      end
    end

    def lockfile_path
      @opts[:lockfile] || (ENV["BUNDLE_GEMFILE"] ? "#{ENV["BUNDLE_GEMFILE"]}.lock" : "Gemfile.lock")
    end

    def pins_path
      return @opts[:pins] if @opts[:pins]

      dir = File.dirname(lockfile_path)
      dir == "." ? "Gemfile.attest" : File.join(dir, "Gemfile.attest")
    end

    def index
      @index ||= Index.new
    end

    def verifier
      @verifier ||= Verifier.new(offline: @opts[:offline])
    end

    def verify(_rest)
      lock = Lockfile.load(lockfile_path)
      pins = Pins.load(pins_path)
      report = Check.verify(lock, pins, index: index, verifier: verifier, jobs: @opts[:jobs],
                                        ignore: @opts[:ignore])
      emit(report, pins_path)
      report.failed?(strict: @opts[:strict]) ? EXIT_FAIL : EXIT_OK
    end

    def pin(_rest)
      lock = Lockfile.load(lockfile_path)
      pins = Pins.load(pins_path)
      report = Check.pin(lock, pins, index: index, verifier: verifier, jobs: @opts[:jobs],
                                     ignore: @opts[:ignore], accept: @opts[:accept], prune: @opts[:prune])
      emit(report, pins_path)
      if @opts[:check]
        return report.failed? || report.pins_changed ? EXIT_FAIL : EXIT_OK
      end

      pins.write(pins_path) if report.pins_changed || !File.exist?(pins_path)
      report.failed? ? EXIT_FAIL : EXIT_OK
    end

    def diff(rest)
      raise OptionParser::MissingArgument, "BASE" if rest.empty?

      base = load_ref(rest[0], missing_ok: true)
      head = rest[1] ? load_ref(rest[1]) : Pins.load(pins_path, missing_ok: false)
      lock = File.exist?(lockfile_path) ? Lockfile.load(lockfile_path) : nil
      report = Check.diff(base, head, lock)
      emit(report, rest[1] || pins_path)
      report.failed?(strict: @opts[:strict]) ? EXIT_FAIL : EXIT_OK
    end

    # A pin file from a path, git:REF (the pin file's path at REF) or git:REF:PATH.
    def load_ref(spec, missing_ok: false)
      return Pins.load(spec, missing_ok: false) unless spec.start_with?("git:")

      ref, path = spec.delete_prefix("git:").split(":", 2)
      ref = "HEAD" if ref.nil? || ref.empty?
      if path
        object = "#{ref}:#{path}"
        dir = Dir.pwd
      else
        object = "#{ref}:./#{File.basename(pins_path)}"
        dir = File.dirname(File.expand_path(pins_path))
      end
      text, errtext, status = Open3.capture3("git", "show", object, chdir: dir)
      unless status.success?
        missing = errtext.include?("does not exist in") || errtext.include?("exists on disk, but not in")
        return Pins.new({}, object) if missing_ok && missing

        raise PinsError, "#{spec}: #{errtext.strip}"
      end
      Pins.parse(text, object)
    end

    def emit(report, file)
      strict = @opts[:strict]
      text = case @opts[:format]
             when "json" then Render.json(report, strict: strict)
             when "markdown" then Render.markdown(report, strict: strict)
             when "github" then Render.github(report, file, strict: strict)
             else Render.text(report, strict: strict, verbose: @opts[:verbose])
             end
      @out.puts text
      summary = ENV.fetch("GITHUB_STEP_SUMMARY", nil)
      File.write(summary, Render.markdown(report, strict: strict), mode: "a") if @opts[:format] == "github" && summary
    end
  end
end
