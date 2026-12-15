# frozen_string_literal: true

$LOAD_PATH.unshift File.expand_path("../lib", __dir__)
require "gemattest"
require "gemattest/cli"
require "minitest/autorun"
require "json"
require "stringio"
require "tmpdir"

FIXTURES = File.expand_path("fixtures", __dir__)

# Serves recorded rubygems.org responses from test/fixtures/http/<full_name>.json.
# A missing file is a 404; `overrides` maps a URL suffix to a body or an error.
class FakeFetcher
  attr_reader :urls

  def initialize(overrides = {})
    @overrides = overrides
    @urls = []
  end

  def get_json(url)
    @urls << url
    name = File.basename(url, ".json")
    if @overrides.key?(name)
      value = @overrides[name]
      raise value if value.is_a?(Exception)

      return value
    end
    path = File.join(FIXTURES, "http", "#{name}.json")
    File.exist?(path) ? JSON.parse(File.read(path, encoding: "UTF-8")) : nil
  end
end

RAKE_SHA = "cb825b2bd5f1f8e91ca37bddb4b9aaf345551b4731da62949be002fa89283701"
THOR_SHA = "8763e822ccb0f1d7bee88cde131b19a65606657b847cc7b7b4b82e772bcd8a3d"
RAKE_ID = { "kind" => "GitHub", "repository" => "ruby/rake", "workflow" => "push_gem.yml" }.freeze

module TestSupport
  def lock_text(rake_sha: RAKE_SHA, thor_sha: THOR_SHA, extra: "")
    sums = +"CHECKSUMS\n"
    sums << "  rake (13.4.2)#{" sha256=#{rake_sha}" if rake_sha}\n"
    sums << "  thor (1.4.0)#{" sha256=#{thor_sha}" if thor_sha}\n"
    <<~LOCK
      GEM
        remote: https://rubygems.org/
        specs:
          rake (13.4.2)
          thor (1.4.0)
      #{extra}
      PLATFORMS
        ruby

      DEPENDENCIES
        rake
        thor

      #{sums}
      BUNDLED WITH
         4.0.18
    LOCK
  end

  def lock(**kw)
    Gemattest::Lockfile.new(lock_text(**kw), "Gemfile.lock")
  end

  def verifier
    @@verifier ||= Gemattest::Verifier.new(offline: true) # rubocop:disable Style/ClassVars
  end

  def index(overrides = {})
    Gemattest::Index.new(FakeFetcher.new(overrides))
  end

  def statuses(report)
    report.findings.to_h { |f| [f.gem, f.status] }
  end
end
