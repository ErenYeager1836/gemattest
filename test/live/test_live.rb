# frozen_string_literal: true

# Talks to rubygems.org and Sigstore's TUF repository. Run with `rake live`.
require_relative "../test_helper"

class TestLive < Minitest::Test
  include TestSupport

  def online_verifier
    @@online_verifier ||= Gemattest::Verifier.new(offline: ENV["GEMATTEST_OFFLINE"] == "1") # rubocop:disable Style/ClassVars
  end

  def test_rake_is_attested_by_ruby_rake
    l = lock
    report = Gemattest::Check.pin(l, Gemattest::Pins.new({}), index: Gemattest::Index.new, verifier: online_verifier)
    assert_equal :pinned, statuses(report)["rake"]
    assert_equal [RAKE_ID], report.findings.find { |f| f.gem == "rake" }.identities
  end

  def test_unknown_file_is_unattested
    gem = Gemattest::LockedGem.new(name: "rake", version: "0.0.0-nope", platform: "ruby",
                                   remote: "https://rubygems.org/", sha256: "0" * 64)
    assert_empty Gemattest::Index.new.attestations(gem)
  end
end
