# frozen_string_literal: true

require_relative "test_helper"

class TestIdentity < Minitest::Test
  include TestSupport

  def bundle
    JSON.parse(File.read(File.join(FIXTURES, "http", "rake-13.4.2.json"), encoding: "UTF-8")).first
  end

  def test_identity_from_real_certificate
    assert_equal RAKE_ID, verifier.verify(bundle, RAKE_SHA)
  end

  def test_wrong_digest_is_invalid
    err = assert_raises(Gemattest::AttestationInvalid) { verifier.verify(bundle, "0" * 64) }
    refute_empty err.message
  end

  def test_tampered_bundle_is_invalid
    b = bundle
    b["verificationMaterial"]["tlogEntries"][0]["logIndex"] = "1"
    assert_raises(Gemattest::AttestationInvalid) { verifier.verify(b, RAKE_SHA) }
  end

  def test_garbage_bundle_is_invalid
    assert_raises(Gemattest::AttestationInvalid) { verifier.verify({ "mediaType" => "nope" }, RAKE_SHA) }
  end

  def test_same_ignores_case_and_extra_keys
    a = { "kind" => "GitHub", "repository" => "Ruby/Rake", "workflow" => "push_gem.yml", "environment" => "x" }
    assert Gemattest::Identity.same?(a, RAKE_ID)
    refute Gemattest::Identity.same?(RAKE_ID.merge("workflow" => "other.yml"), RAKE_ID)
    refute Gemattest::Identity.same?(RAKE_ID.merge("kind" => "GitLab"), RAKE_ID)
  end

  def test_same_set_and_dedupe
    other = RAKE_ID.merge("repository" => "ruby/other")
    assert Gemattest::Identity.same_set?([RAKE_ID, other], [other, RAKE_ID, RAKE_ID])
    refute Gemattest::Identity.same_set?([RAKE_ID], [RAKE_ID, other])
    assert_equal 2, Gemattest::Identity.dedupe([RAKE_ID, other, RAKE_ID.dup]).size
  end

  def test_describe
    assert_equal "GitHub ruby/rake (push_gem.yml)", Gemattest::Identity.describe(RAKE_ID)
  end
end
