# frozen_string_literal: true

require_relative "identity"
require_relative "index"
require_relative "lockfile"
require_relative "pins"
require_relative "verifier"

module Gemattest
  # One line of a report. `gem` is a gem name; `file` a full name like
  # "nokogiri-1.19.0-x86_64-linux-gnu" (nil for per-gem findings).
  Finding = Struct.new(:gem, :file, :status, :detail, :identities, keyword_init: true) do
    def to_h
      { "gem" => gem, "file" => file, "status" => status.to_s, "detail" => detail,
        "identities" => identities || [] }
    end
  end

  class Report
    FAILURES = %i[lost mismatch invalid no_checksum error changed dropped].freeze
    STRICT_FAILURES = (FAILURES + %i[unpinned unattested new_unpinned]).freeze

    attr_reader :command, :findings
    attr_accessor :pins_changed

    def initialize(command)
      @command = command
      @findings = []
      @pins_changed = false
    end

    def add(**kw)
      @findings << Finding.new(**kw)
    end

    def failed?(strict: false)
      bad = strict ? STRICT_FAILURES : FAILURES
      @findings.any? { |f| bad.include?(f.status) }
    end

    def counts
      @findings.group_by(&:status).transform_keys(&:to_s).transform_values(&:size).sort.to_h
    end
  end

  # What the index says about one gem file, after verification.
  Evidence = Struct.new(:gem, :attested, :valid, :invalid, :error, keyword_init: true)

  module Check
    module_function

    # Fetch and verify the attestations of every gem file, in parallel.
    def gather(gems, index, verifier, jobs: 8)
      queue = Queue.new
      gems.each { |g| queue << g }
      results = {}
      lock = Mutex.new
      workers = Array.new([jobs, 1].max) do
        Thread.new do
          loop do
            gem = begin
              queue.pop(true)
            rescue ThreadError
              break
            end
            ev = evidence(gem, index, verifier)
            lock.synchronize { results[gem.full_name] = ev }
          end
        end
      end
      workers.each(&:join)
      results
    end

    def evidence(gem, index, verifier)
      ev = Evidence.new(gem: gem, attested: false, valid: [], invalid: [], error: nil)
      return ev unless gem.sha256

      bundles = index.attestations(gem)
      ev.attested = !bundles.empty?
      bundles.each do |b|
        ev.valid << verifier.verify(b, gem.sha256)
      rescue AttestationInvalid => e
        ev.invalid << e.message
      end
      ev.valid = Identity.dedupe(ev.valid)
      ev
    rescue FetchError => e
      ev.error = e.message
      ev
    end

    def partition(lock, ignore)
      checked = []
      skipped = []
      lock.gems.each do |g|
        if ignore.include?(g.name)
          skipped << [g, "ignored"]
        elsif !Index.supported?(g.remote)
          skipped << [g, "source #{g.remote} has no attestation API"]
        else
          checked << g
        end
      end
      [checked, skipped]
    end

    # -------------------------------------------------------------- verify

    def verify(lock, pins, index:, verifier:, jobs: 8, ignore: [])
      report = Report.new("verify")
      checked, skipped = partition(lock, ignore)
      skipped.each { |g, why| report.add(gem: g.name, file: g.full_name, status: :skipped, detail: why) }
      lock.other_sources.each { |s| report.add(gem: s, file: nil, status: :skipped, detail: "not from a gem server") }
      evidence = gather(checked, index, verifier, jobs: jobs)
      checked.each { |g| report.add(**judge(g, pins[g.name], evidence[g.full_name])) }
      report
    end

    def judge(gem, entry, ev)
      base = { gem: gem.name, file: gem.full_name }
      pinned = entry && !entry.identities.empty?
      unless gem.sha256
        return base.merge(status: pinned ? :no_checksum : :unattested,
                          detail: "no sha256 in Gemfile.lock CHECKSUMS (run `bundle lock --add-checksums`)")
      end
      return base.merge(status: :error, detail: ev.error) if ev.error

      if pinned
        matching = ev.valid.select { |v| entry.identities.any? { |p| Identity.same?(p, v) } }
        return base.merge(status: :ok, detail: Identity.describe_all(matching), identities: matching) if matching.any?

        unless ev.attested
          if entry.unattested.include?(gem.full_name)
            return base.merge(status: :known_unattested, detail: "had no attestation when pinned")
          end

          return base.merge(status: :lost,
                            detail: "no attestation, but #{Identity.describe_all(entry.identities)} is pinned")
        end
        if ev.valid.any?
          return base.merge(status: :mismatch, identities: ev.valid,
                            detail: "attested by #{Identity.describe_all(ev.valid)}; " \
                                    "pinned #{Identity.describe_all(entry.identities)}")
        end
        return base.merge(status: :invalid, detail: ev.invalid.first || "no attestation verifies")
      end

      if ev.valid.any?
        return base.merge(status: :unpinned, detail: Identity.describe_all(ev.valid),
                          identities: ev.valid)
      end
      return base.merge(status: :invalid, detail: ev.invalid.first || "no attestation verifies") if ev.attested

      base.merge(status: :unattested, detail: "no attestation on rubygems.org")
    end

    # ----------------------------------------------------------------- pin

    # Record verified identities for gems that have none pinned; check gems
    # that do. A changed publisher is refused unless the gem is in `accept`.
    def pin(lock, pins, index:, verifier:, jobs: 8, ignore: [], accept: [], prune: true)
      report = Report.new("pin")
      checked, skipped = partition(lock, ignore)
      skipped.each { |g, why| report.add(gem: g.name, file: g.full_name, status: :skipped, detail: why) }
      evidence = gather(checked, index, verifier, jobs: jobs)

      checked.group_by(&:name).each do |name, files|
        evs = files.map { |g| evidence[g.full_name] }
        prior = pins.identities(name)
        if (err = evs.find(&:error))
          report.add(gem: name, file: err.gem.full_name, status: :error, detail: err.error)
          next
        end
        if (nosum = files.find { |g| g.sha256.nil? })
          report.add(gem: name, file: nosum.full_name, status: prior.empty? ? :new_unpinned : :no_checksum,
                     detail: "no sha256 in Gemfile.lock CHECKSUMS (run `bundle lock --add-checksums`)")
          next
        end
        if (bad = evs.find { |e| e.attested && e.valid.empty? })
          report.add(gem: name, file: bad.gem.full_name, status: :invalid,
                     detail: bad.invalid.first || "no attestation verifies")
          next
        end

        found = Identity.dedupe(evs.flat_map(&:valid))
        unattested = evs.reject(&:attested).map { |e| e.gem.full_name }
        if found.empty?
          if prior.empty?
            report.add(gem: name, status: :new_unpinned, detail: "no attestation on rubygems.org")
          else
            report.add(gem: name, status: :dropped,
                       detail: "no file has an attestation now; was #{Identity.describe_all(prior)}")
          end
          next
        end
        if !prior.empty? && !Identity.same_set?(prior, found) && !accept.include?(name)
          report.add(gem: name, status: :changed, identities: found,
                     detail: "#{Identity.describe_all(prior)} -> #{Identity.describe_all(found)} " \
                             "(re-run with --accept #{name} if expected)")
          next
        end

        before = pins[name]
        pins.set(name, found, unattested)
        after = pins[name]
        report.pins_changed = true if before.nil? || before.to_h != after.to_h
        status = !prior.empty? && Identity.same_set?(prior, found) ? :unchanged : :pinned
        detail = Identity.describe_all(found)
        detail += " (#{unattested.size} of #{files.size} files unattested)" unless unattested.empty?
        report.add(gem: name, status: status, detail: detail, identities: found)
      end

      if prune
        locked = lock.gems.map(&:name)
        (pins.entries.keys - locked).each do |name|
          pins.delete(name)
          report.pins_changed = true
          report.add(gem: name, status: :removed, detail: "no longer in Gemfile.lock")
        end
      end
      report
    end

    # ---------------------------------------------------------------- diff

    # Offline comparison of two pin files (e.g. the base branch and HEAD).
    # With the head Gemfile.lock, a pin deleted while its gem is still locked
    # counts as dropped rather than removed.
    def diff(base, head, lock = nil)
      report = Report.new("diff")
      locked = lock ? lock.gems.map(&:name) : []
      names = (base.entries.keys + head.entries.keys).uniq.sort
      names.each do |name|
        old = base.identities(name)
        new = head.identities(name)
        if head[name].nil? && locked.include?(name) && !old.empty?
          report.add(gem: name, status: :dropped, detail: "pin deleted; was #{Identity.describe_all(old)}")
        elsif head[name].nil?
          report.add(gem: name, status: :removed, detail: "pin removed (#{Identity.describe_all(old)})")
        elsif !old.empty? && new.empty?
          report.add(gem: name, status: :dropped, detail: "was #{Identity.describe_all(old)}")
        elsif !old.empty? && !Identity.same_set?(old, new)
          report.add(gem: name, status: :changed, identities: new,
                     detail: "#{Identity.describe_all(old)} -> #{Identity.describe_all(new)}")
        elsif old.empty?
          report.add(gem: name, status: :pinned, identities: new, detail: Identity.describe_all(new))
        elsif (grown = head[name].unattested - base[name].unattested).any?
          report.add(gem: name, status: :more_unattested, detail: "newly unattested: #{grown.join(", ")}")
        else
          report.add(gem: name, status: :unchanged, identities: new, detail: Identity.describe_all(new))
        end
      end
      report
    end
  end
end
