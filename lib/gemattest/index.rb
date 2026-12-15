# frozen_string_literal: true

require "json"
require "net/http"
require "uri"
require_relative "version"

module Gemattest
  class FetchError < StandardError; end

  # Fetches JSON over HTTPS with retries. Returns nil on 404.
  class HttpFetcher
    def initialize(timeout: 30, retries: 3)
      @timeout = timeout
      @retries = retries
    end

    def get_json(url)
      uri = URI(url)
      delay = 0.5
      last = nil
      (@retries + 1).times do |attempt|
        begin
          res = Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == "https",
                                                    open_timeout: @timeout, read_timeout: @timeout) do |http|
            req = Net::HTTP::Get.new(uri)
            req["Accept"] = "application/json"
            req["User-Agent"] = "gemattest/#{VERSION}"
            http.request(req)
          end
          case res
          when Net::HTTPSuccess then return JSON.parse(res.body)
          when Net::HTTPNotFound then return nil
          end
          last = "HTTP #{res.code}"
          break if res.code.to_i < 500 && res.code != "429"
        rescue JSON::ParserError => e
          raise FetchError, "#{url}: invalid JSON: #{e.message}"
        rescue SocketError, SystemCallError, Timeout::Error, OpenSSL::SSL::SSLError, IOError => e
          last = e.message
        end
        if attempt < @retries
          sleep delay
          delay *= 2
        end
      end
      raise FetchError, "#{url}: #{last}"
    end
  end

  # RubyGems.org's attestation API: GET /api/v1/attestations/<full_name>.json
  # returns an array of Sigstore bundles (empty if the file has none).
  class Index
    RUBYGEMS = "https://rubygems.org"

    def initialize(fetcher = nil)
      @fetcher = fetcher || HttpFetcher.new
    end

    def self.supported?(remote)
      remote.to_s.sub(%r{/+\z}, "") == RUBYGEMS
    end

    # => Array of bundle Hashes (possibly empty). Raises FetchError.
    def attestations(gem)
      body = @fetcher.get_json("#{RUBYGEMS}/api/v1/attestations/#{gem.full_name}.json")
      return [] if body.nil?
      raise FetchError, "#{gem.full_name}: unexpected attestation response" unless body.is_a?(Array)

      body
    end
  end
end
