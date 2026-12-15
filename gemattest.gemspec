# frozen_string_literal: true

require_relative "lib/gemattest/version"

Gem::Specification.new do |spec|
  spec.name = "gemattest"
  spec.version = Gemattest::VERSION
  spec.authors = ["Eren Yeager"]
  spec.summary = "Pin and verify who published each gem in Gemfile.lock, using RubyGems.org's Sigstore attestations."
  spec.description = <<~TEXT
    gemattest records the publisher identity (GitHub or GitLab repository and workflow) proven by each
    locked gem's Sigstore attestation on RubyGems.org, and fails CI when a gem is no longer attested by
    the publisher you pinned: a release pushed with a stolen API key, or from a different repository.
  TEXT
  spec.homepage = "https://github.com/ErenYeager1836/gemattest"
  spec.license = "Apache-2.0"
  spec.required_ruby_version = ">= 3.3"
  spec.metadata = {
    "homepage_uri" => spec.homepage,
    "source_code_uri" => spec.homepage,
    "changelog_uri" => "#{spec.homepage}/blob/main/CHANGELOG.md",
    "bug_tracker_uri" => "#{spec.homepage}/issues",
    "rubygems_mfa_required" => "true"
  }
  spec.files = Dir["lib/**/*.rb", "exe/*", "plugins.rb", "README.md", "LICENSE", "CHANGELOG.md", "docs/*.md"]
  spec.bindir = "exe"
  spec.executables = ["gemattest"]
  spec.require_paths = ["lib"]
  spec.add_dependency "sigstore", "~> 0.3"
end
