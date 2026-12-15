# frozen_string_literal: true

require "json"
require "protobug"

module Gemattest
  # protobug 0.2.0 (used by the sigstore gem to read bundles and trust roots)
  # passes JSON.parse options that json 3.x no longer accepts
  # (allow_blank, create_additions, allow_infinity), so any bundle with json
  # 3.x installed fails with "unknown keywords". This re-implements
  # decode_json with the options json 3.x still has, and is a no-op on json 2.
  module JSONCompat
    def decode_json(json, registry:, ignore_unknown_fields: false)
      hash = begin
        JSON.parse(json, allow_nan: false)
      rescue JSON::ParserError => e
        raise Protobug::DecodeError, "JSON failed to parse: #{e.message}"
      end
      raise Protobug::DecodeError, "expected hash, got #{hash.inspect}" unless hash.is_a?(Hash)

      decode_json_hash(hash, registry: registry, ignore_unknown_fields: ignore_unknown_fields)
    end

    def self.needed?
      JSON.parse("{}", allow_blank: false, create_additions: false, allow_infinity: false)
      false
    rescue ArgumentError
      true
    end

    Protobug::Message.prepend(self) if needed?
  end
end
