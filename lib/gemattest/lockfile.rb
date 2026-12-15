# frozen_string_literal: true

module Gemattest
  # One gem file recorded in a Gemfile.lock: a name, a version and a platform
  # from a GEM section, plus its sha256 from the CHECKSUMS section if present.
  LockedGem = Struct.new(:name, :version, :platform, :remote, :sha256, keyword_init: true) do
    # The .gem file's base name, as RubyGems.org uses it in URLs.
    def full_name
      platform.nil? || platform == "ruby" ? "#{name}-#{version}" : "#{name}-#{version}-#{platform}"
    end

    def label
      full_name
    end
  end

  class LockfileError < StandardError; end

  # A small reader for the parts of Gemfile.lock that matter here. It does not
  # resolve anything; it only reads GEM sections and CHECKSUMS.
  class Lockfile
    SPEC = /\A {4}(?<name>[^ (]+) \((?<full>[^)]+)\)\z/
    CHECKSUM = /\A {2}(?<name>[^ (]+) \((?<full>[^)]+)\)(?: (?<sums>.*))?\z/

    attr_reader :path, :gems, :other_sources

    def self.load(path)
      new(File.read(path), path)
    rescue Errno::ENOENT, Errno::EACCES => e
      raise LockfileError, "#{path}: #{e.message}"
    end

    def initialize(text, path = nil)
      @path = path
      @gems = []
      @other_sources = []
      parse(text)
    end

    def checksums?
      @has_checksums
    end

    private

    def parse(text)
      section = nil
      remote = nil
      sums = {}
      specs = []
      text.each_line(chomp: true) do |line|
        if line.match?(/\A[A-Z]/)
          section = line.strip
          remote = nil
          @has_checksums = true if section == "CHECKSUMS"
          next
        end
        case section
        when "GEM"
          if (m = line.match(/\A {2}remote: (.+)\z/))
            remote = m[1].strip
          elsif (m = line.match(SPEC))
            specs << [m[:name], m[:full], remote]
          end
        when "GIT", "PATH", "PLUGIN SOURCE"
          if (m = line.match(SPEC))
            @other_sources << "#{m[:name]} (#{m[:full]}, #{section.downcase})"
          end
        when "CHECKSUMS"
          next unless (m = line.match(CHECKSUM))

          sha = m[:sums].to_s.split(",").map(&:strip).find { |s| s.start_with?("sha256=") }
          sums["#{m[:name]} (#{m[:full]})"] = sha&.delete_prefix("sha256=")&.downcase
        end
      end
      if specs.empty? && @other_sources.empty?
        raise LockfileError,
              "#{@path || "lockfile"}: no GEM section; not a Gemfile.lock"
      end

      @gems = specs.map do |name, full, rem|
        version, platform = split_version(name, full)
        LockedGem.new(name: name, version: version, platform: platform, remote: rem,
                      sha256: sums["#{name} (#{full})"])
      end
    end

    # "1.19.0-x86_64-linux-gnu" -> ["1.19.0", "x86_64-linux-gnu"], split on the
    # first "-" exactly as Bundler's own lockfile parser does.
    def split_version(_name, full)
      version, platform = full.split("-", 2)
      [version, platform || "ruby"]
    end
  end
end
