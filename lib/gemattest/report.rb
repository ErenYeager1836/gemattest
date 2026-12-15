# frozen_string_literal: true

require "json"

module Gemattest
  # Text, JSON, Markdown and GitHub Actions renderings of a Report.
  module Render
    QUIET = %i[ok unchanged known_unattested skipped].freeze
    PASSING = %i[ok unchanged known_unattested skipped pinned removed].freeze

    module_function

    def status_name(status)
      status.to_s.tr("_", "-")
    end

    def severity(finding, strict)
      bad = strict ? Report::STRICT_FAILURES : Report::FAILURES
      return :error if bad.include?(finding.status)
      return :info if PASSING.include?(finding.status)

      :warning
    end

    def where(f)
      f.file || f.gem
    end

    def summary(report, strict)
      counts = report.counts.map { |k, v| "#{v} #{status_name(k)}" }.join(", ")
      counts = "nothing to check" if counts.empty?
      "gemattest #{report.command} #{report.failed?(strict: strict) ? "FAILED" : "passed"}: #{counts}"
    end

    def text(report, strict: false, verbose: false)
      lines = report.findings.filter_map do |f|
        next if !verbose && QUIET.include?(f.status)

        mark = { error: "FAIL", warning: "warn", info: "pass" }[severity(f, strict)]
        format("%s %-16s %s: %s", mark, status_name(f.status), where(f), f.detail)
      end
      (lines << summary(report, strict)).join("\n")
    end

    def json(report, strict: false)
      JSON.pretty_generate(
        "command" => report.command, "passed" => !report.failed?(strict: strict), "strict" => strict,
        "counts" => report.counts.transform_keys { |k| status_name(k) },
        "pins_changed" => report.pins_changed,
        "findings" => report.findings.map { |f| f.to_h.merge("status" => status_name(f.status)) }
      )
    end

    def markdown(report, strict: false)
      rows = report.findings.reject { |f| QUIET.include?(f.status) }
      verdict = report.failed?(strict: strict) ? "failed" : "passed"
      out = ["### gemattest #{report.command}: #{verdict}", "", summary(report, strict).split(": ", 2).last]
      unless rows.empty?
        icon = { error: ":x:", warning: ":warning:", info: ":white_check_mark:" }
        out += ["", "| | Gem | Status | Detail |", "|---|---|---|---|"]
        rows.each do |f|
          detail = f.detail.to_s.gsub("|", "\\|").tr("\n", " ")
          out << "| #{icon[severity(f, strict)]} | #{where(f)} | #{status_name(f.status)} | #{detail} |"
        end
      end
      "#{out.join("\n")}\n"
    end

    def github(report, file, strict: false)
      lines = report.findings.filter_map do |f|
        sev = severity(f, strict)
        next if sev == :info

        msg = "#{where(f)}: #{status_name(f.status)}: #{f.detail}"
        msg = msg.gsub("%", "%25").gsub("\r", "%0D").gsub("\n", "%0A")
        "::#{sev} file=#{file},title=gemattest #{status_name(f.status)}::#{msg}"
      end
      (lines << summary(report, strict)).join("\n")
    end
  end
end
