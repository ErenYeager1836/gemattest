# frozen_string_literal: true

require "openssl"

module Gemattest
  # Publisher identities, read from Sigstore (Fulcio) certificates.
  #
  # RubyGems.org stores attestations as plain Sigstore bundles with no
  # separate publisher claim, so the identity always comes from the signed
  # certificate itself. An identity is a Hash with string keys:
  #
  #   {"kind" => "GitHub", "repository" => "rails/rails", "workflow" => "release.yml"}
  module Identity
    OID_ISSUER_V1 = "1.3.6.1.4.1.57264.1.1"
    OID_ISSUER_V2 = "1.3.6.1.4.1.57264.1.8"
    OID_SOURCE_REPO_URI = "1.3.6.1.4.1.57264.1.12"
    OID_BUILD_CONFIG_URI = "1.3.6.1.4.1.57264.1.18"

    GITHUB_ISSUER = "https://token.actions.githubusercontent.com"
    GITLAB_ISSUER = "https://gitlab.com"

    # The fields that decide whether two identities are the same publisher.
    PROVEN_KEYS = {
      "GitHub" => %w[repository workflow],
      "GitLab" => %w[repository workflow_filepath],
      "OIDC" => %w[issuer subject]
    }.freeze

    module_function

    def from_certificate(cert)
      exts = extensions(cert)
      issuer = exts[OID_ISSUER_V2] || exts[OID_ISSUER_V1]
      build_config = exts[OID_BUILD_CONFIG_URI]
      repo_uri = exts[OID_SOURCE_REPO_URI]

      if issuer == GITHUB_ISSUER && build_config && repo_uri
        repository = repo_uri.delete_prefix("https://github.com/")
        path = build_config.delete_prefix("https://github.com/#{repository}/").sub(/@[^@]*\z/, "")
        workflow = path.delete_prefix(".github/workflows/")
        return { "kind" => "GitHub", "repository" => repository, "workflow" => workflow }
      end
      if issuer == GITLAB_ISSUER && build_config && repo_uri
        repository = repo_uri.delete_prefix("https://gitlab.com/")
        filepath = build_config.delete_prefix("https://gitlab.com/#{repository}//").sub(/@[^@]*\z/, "")
        return { "kind" => "GitLab", "repository" => repository, "workflow_filepath" => filepath }
      end

      { "kind" => "OIDC", "issuer" => issuer.to_s, "subject" => subject(cert) }
    end

    def extensions(cert)
      cert.extensions.each_with_object({}) do |ext, out|
        next unless ext.oid.start_with?("1.3.6.1.4.1.57264.")

        out[ext.oid] = decode(ext)
      end
    end

    # Fulcio's v1 extensions hold raw strings; v2 ones hold a DER UTF8String.
    def decode(ext)
      value = OpenSSL::ASN1.decode(ext.value_der)
      value.respond_to?(:value) && value.value.is_a?(String) ? value.value : ext.value
    rescue OpenSSL::ASN1::ASN1Error
      ext.value
    end

    # The SAN, with a trailing "@ref" removed so that tags do not count as a
    # different signer (e.g. an email address or a workflow URI).
    def subject(cert)
      san = cert.extensions.find { |e| e.oid == "subjectAltName" }
      return "" unless san

      value = san.value.split(",").map(&:strip).first.to_s.sub(/\A(URI|email|DNS):/, "")
      value.include?("://") ? value.sub(%r{@[^@/]*\z}, "") : value
    end

    def key(identity)
      kind = identity["kind"]
      fields = PROVEN_KEYS[kind] || identity.keys.reject { |k| k == "kind" }.sort
      [kind, *fields.map { |f| f == "repository" ? identity[f].to_s.downcase : identity[f] }]
    end

    def same?(a, b)
      key(a) == key(b)
    end

    def same_set?(a, b)
      a.map { |i| key(i) }.uniq.sort_by(&:inspect) == b.map { |i| key(i) }.uniq.sort_by(&:inspect)
    end

    def normalize(identity)
      out = { "kind" => identity.fetch("kind").to_s }
      identity.keys.map(&:to_s).sort.each do |k|
        v = identity[k] || identity[k.to_sym]
        out[k] = v.to_s unless k == "kind" || v.nil? || v == ""
      end
      out
    end

    def dedupe(identities)
      identities.map { |i| normalize(i) }.uniq { |i| key(i) }.sort_by { |i| key(i).inspect }
    end

    def describe(identity)
      case identity["kind"]
      when "GitHub" then "GitHub #{identity["repository"]} (#{identity["workflow"]})"
      when "GitLab" then "GitLab #{identity["repository"]} (#{identity["workflow_filepath"]})"
      when "OIDC" then "#{identity["subject"]} via #{identity["issuer"]}"
      else identity.map { |k, v| "#{k}=#{v}" }.join(", ")
      end
    end

    def describe_all(identities)
      identities.nil? || identities.empty? ? "none" : identities.map { |i| describe(i) }.join("; ")
    end
  end
end
