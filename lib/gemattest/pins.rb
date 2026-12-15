# frozen_string_literal: true

require "json"
require "yaml"
require_relative "identity"

module Gemattest
  class PinsError < StandardError; end

  # The pin file, Gemfile.attest by default: one entry per gem name, kept
  # across `bundle update`, so a new version must come from the same
  # publisher as the one before it.
  #
  #   version: 1
  #   gems:
  #     rails:
  #       identities:
  #       - kind: GitHub
  #         repository: rails/rails
  #         workflow: release.yml
  #       unattested: []          # files with no attestation when pinned
  class Pins
    HEADER = <<~TEXT
      # Publisher identities pinned by gemattest (https://github.com/ErenYeager1836/gemattest).
      # Commit this file next to Gemfile.lock. A gem listed here must keep being
      # published, with a Sigstore attestation, by one of these identities.
    TEXT

    Entry = Struct.new(:identities, :unattested, keyword_init: true)

    attr_reader :path, :entries

    def self.load(path, missing_ok: true)
      return new({}, path) if missing_ok && !File.exist?(path)

      parse(File.read(path), path)
    rescue Errno::ENOENT, Errno::EACCES => e
      raise PinsError, "#{path}: #{e.message}"
    end

    def self.parse(text, path = nil)
      data = YAML.safe_load(text) || {}
      raise PinsError, "#{path}: not a gemattest pin file" unless data.is_a?(Hash)
      raise PinsError, "#{path}: unsupported version #{data["version"]}" unless [nil, 1].include?(data["version"])

      entries = (data["gems"] || {}).to_h do |name, entry|
        entry ||= {}
        ids = Array(entry["identities"]).map { |i| Identity.normalize(i) }
        [name.to_s, Entry.new(identities: ids, unattested: Array(entry["unattested"]).map(&:to_s))]
      end
      new(entries, path)
    rescue Psych::Exception, KeyError => e
      raise PinsError, "#{path}: #{e.message}"
    end

    def initialize(entries, path = nil)
      @entries = entries
      @path = path
    end

    def [](name)
      @entries[name]
    end

    def identities(name)
      @entries[name]&.identities || []
    end

    def set(name, identities, unattested = [])
      @entries[name] = Entry.new(identities: Identity.dedupe(identities), unattested: unattested.sort.uniq)
    end

    def delete(name)
      @entries.delete(name)
    end

    def dump
      gems = @entries.keys.sort.to_h do |name|
        e = @entries[name]
        h = { "identities" => e.identities }
        h["unattested"] = e.unattested unless e.unattested.empty?
        [name, h]
      end
      # Round-trip through JSON so that no two nodes share an object: Psych
      # would otherwise write YAML aliases, which safe_load refuses.
      plain = JSON.parse(JSON.dump({ "version" => 1, "gems" => gems }))
      HEADER + YAML.dump(plain).delete_prefix("---\n")
    end

    def write(path = @path)
      File.write(path, dump)
    end
  end
end
