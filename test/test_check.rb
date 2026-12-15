# frozen_string_literal: true

require_relative "test_helper"

class TestCheck < Minitest::Test
  include TestSupport

  OTHER_ID = { "kind" => "GitHub", "repository" => "evil/rake", "workflow" => "push_gem.yml" }.freeze

  def pins(entries = {})
    Gemattest::Pins.new(entries.to_h do |name, (ids, unattested)|
      [name, Gemattest::Pins::Entry.new(identities: ids, unattested: unattested || [])]
    end)
  end

  def run_verify(lock_ = lock, pins_ = pins, overrides = {})
    Gemattest::Check.verify(lock_, pins_, index: index(overrides), verifier: verifier, jobs: 2)
  end

  def run_pin(lock_ = lock, pins_ = pins, overrides = {}, **kw)
    Gemattest::Check.pin(lock_, pins_, index: index(overrides), verifier: verifier, jobs: 2, **kw)
  end

  # --------------------------------------------------------------- verify

  def test_verify_ok_and_unpinned
    report = run_verify(lock, pins("rake" => [[RAKE_ID]]))
    assert_equal({ "rake" => :ok, "thor" => :unattested }, statuses(report))
    refute report.failed?
    assert report.failed?(strict: true)
  end

  def test_verify_unpinned_attested_gem
    report = run_verify
    assert_equal :unpinned, statuses(report)["rake"]
    assert_equal [RAKE_ID], report.findings.first.identities
    refute report.failed?
  end

  def test_verify_mismatch
    report = run_verify(lock, pins("rake" => [[OTHER_ID]]))
    assert_equal :mismatch, statuses(report)["rake"]
    assert report.failed?
  end

  def test_verify_lost_attestation
    report = run_verify(lock, pins("rake" => [[RAKE_ID]]), "rake-13.4.2" => [])
    assert_equal :lost, statuses(report)["rake"]
    assert report.failed?
  end

  def test_verify_known_unattested
    report = run_verify(lock, pins("thor" => [[RAKE_ID], ["thor-1.4.0"]]))
    assert_equal :known_unattested, statuses(report)["thor"]
    refute report.failed?
  end

  def test_verify_wrong_checksum_is_invalid
    report = run_verify(lock(rake_sha: "0" * 64), pins("rake" => [[RAKE_ID]]))
    assert_equal :invalid, statuses(report)["rake"]
    assert report.failed?
  end

  def test_verify_missing_checksum
    report = run_verify(lock(rake_sha: nil), pins("rake" => [[RAKE_ID]]))
    assert_equal :no_checksum, statuses(report)["rake"]
    assert report.failed?
  end

  def test_verify_fetch_error
    report = run_verify(lock, pins, "rake-13.4.2" => Gemattest::FetchError.new("HTTP 503"))
    assert_equal :error, statuses(report)["rake"]
    assert report.failed?
  end

  def test_verify_skips_other_sources_and_ignored
    text = lock_text.sub("remote: https://rubygems.org/", "remote: https://gems.example.com/")
    report = Gemattest::Check.verify(Gemattest::Lockfile.new(text), pins, index: index, verifier: verifier,
                                                                          ignore: [])
    assert_equal %i[skipped skipped], report.findings.map(&:status)
    report = Gemattest::Check.verify(lock, pins, index: index, verifier: verifier, ignore: ["thor"])
    assert_equal :skipped, statuses(report)["thor"]
  end

  # ------------------------------------------------------------------ pin

  def test_pin_records_identities
    p = pins
    report = run_pin(lock, p)
    assert_equal({ "rake" => :pinned, "thor" => :new_unpinned }, statuses(report))
    assert report.pins_changed
    assert_equal [RAKE_ID], p.identities("rake")
    assert_nil p["thor"]
    refute report.failed?
  end

  def test_pin_is_idempotent
    p = pins
    run_pin(lock, p)
    report = run_pin(lock, p)
    assert_equal :unchanged, statuses(report)["rake"]
    refute report.pins_changed
  end

  def test_pin_refuses_changed_publisher
    p = pins("rake" => [[OTHER_ID]])
    report = run_pin(lock, p)
    assert_equal :changed, statuses(report)["rake"]
    assert_match "--accept rake", report.findings.find { |f| f.gem == "rake" }.detail
    assert_equal [OTHER_ID], p.identities("rake")
    assert report.failed?
  end

  def test_pin_accept_replaces_publisher
    p = pins("rake" => [[OTHER_ID]])
    report = run_pin(lock, p, {}, accept: ["rake"])
    assert_equal :pinned, statuses(report)["rake"]
    assert_equal [RAKE_ID], p.identities("rake")
    refute report.failed?
  end

  def test_pin_dropped_when_attestation_disappears
    p = pins("rake" => [[RAKE_ID]])
    report = run_pin(lock, p, { "rake-13.4.2" => [] })
    assert_equal :dropped, statuses(report)["rake"]
    assert_equal [RAKE_ID], p.identities("rake")
    assert report.failed?
  end

  def test_pin_invalid_attestation_is_not_recorded
    p = pins
    report = run_pin(lock(rake_sha: "0" * 64), p)
    assert_equal :invalid, statuses(report)["rake"]
    assert_nil p["rake"]
  end

  def test_pin_prunes_gems_that_left_the_lock
    p = pins("rack" => [[RAKE_ID]])
    report = run_pin(lock, p)
    assert_equal :removed, statuses(report)["rack"]
    assert_nil p["rack"]
    p = pins("rack" => [[RAKE_ID]])
    run_pin(lock, p, {}, prune: false)
    refute_nil p["rack"]
  end

  def test_pin_records_unattested_platform_files
    text = lock_text.sub("    rake (13.4.2)\n", "    rake (13.4.2)\n    rake (13.4.2-java)\n")
                    .sub("  rake (13.4.2) sha256", "  rake (13.4.2-java) sha256=#{"1" * 64}\n  rake (13.4.2) sha256")
    p = pins
    report = run_pin(Gemattest::Lockfile.new(text), p)
    assert_equal :pinned, statuses(report)["rake"]
    assert_equal ["rake-13.4.2-java"], p["rake"].unattested
    assert_match "1 of 2 files unattested", report.findings.find { |f| f.gem == "rake" }.detail
  end

  # ----------------------------------------------------------------- diff

  def test_diff
    base = pins("rake" => [[RAKE_ID]], "thor" => [[RAKE_ID]], "rack" => [[RAKE_ID]], "json" => [[RAKE_ID]])
    head = pins("rake" => [[OTHER_ID]], "rack" => [[RAKE_ID], ["rack-3.0.0"]], "json" => [[RAKE_ID]],
                "puma" => [[RAKE_ID]])
    report = Gemattest::Check.diff(base, head, lock)
    assert_equal({ "json" => :unchanged, "puma" => :pinned, "rack" => :more_unattested,
                   "rake" => :changed, "thor" => :dropped }, statuses(report))
    assert report.failed?
    report = Gemattest::Check.diff(base, head)
    assert_equal :removed, statuses(report)["thor"]
  end

  # ---------------------------------------------------------------- pins

  def test_pins_round_trip
    p = pins("rake" => [[RAKE_ID], ["rake-13.4.2-java"]], "thor" => [[RAKE_ID]])
    text = p.dump
    assert text.start_with?("# Publisher identities pinned by gemattest")
    again = Gemattest::Pins.parse(text)
    assert_equal p["rake"].to_h, again["rake"].to_h
    assert_equal [RAKE_ID], again.identities("thor")
  end

  def test_pins_reject_bad_files
    assert_raises(Gemattest::PinsError) { Gemattest::Pins.parse("- a list\n") }
    assert_raises(Gemattest::PinsError) { Gemattest::Pins.parse("version: 9\n") }
    assert_raises(Gemattest::PinsError) { Gemattest::Pins.parse("gems: [\n") }
  end
end
