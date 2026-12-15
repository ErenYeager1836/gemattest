# frozen_string_literal: true

require "json"
require "logger"
require "sigstore"
require_relative "json_compat"
require_relative "identity"

module Gemattest
  class TrustRootError < StandardError; end
  class AttestationInvalid < StandardError; end

  # Checks one Sigstore bundle against a gem's sha256 and returns the
  # publisher identity its certificate proves.
  class Verifier
    # online: refresh Sigstore's trust root over TUF once, then verify every
    # bundle against it, requiring a transparency-log inclusion proof.
    # offline: use the trust root bundled with the sigstore gem.
    def initialize(offline: false)
      Sigstore.logger = Logger.new(nil) if Sigstore.respond_to?(:logger=)
      @trust_root = Sigstore::TrustedRoot.production(offline: offline)
      @verifier = Sigstore::Verifier.for_trust_root(trust_root: @trust_root)
      @offline = offline
    rescue StandardError => e
      raise TrustRootError,
            "cannot load Sigstore's trust root (#{e.message}); use --offline to rely on the bundled one"
    end

    # => identity Hash. Raises AttestationInvalid.
    def verify(bundle_hash, sha256)
      raise AttestationInvalid, "no sha256 to verify against" unless sha256

      input = build_input(bundle_hash, sha256)
      result = @verifier.verify(input: input, policy: Sigstore::Policy::UnsafeNoOp.new, offline: @offline)
      raise AttestationInvalid, result.reason.to_s.lines.first.to_s.strip unless result.verified?

      Identity.from_certificate(input.sbundle.leaf_certificate.openssl)
    rescue AttestationInvalid
      raise
    rescue StandardError => e
      raise AttestationInvalid, "#{e.class.name.split("::").last}: #{e.message.lines.first.to_s.strip}"
    end

    private

    def build_input(bundle_hash, sha256)
      bundle = Sigstore::Bundle::V1::Bundle.decode_json(JSON.dump(bundle_hash), registry: Sigstore::REGISTRY)
      input = Sigstore::Verification::V1::Input.new
      input.artifact = Sigstore::Verification::V1::Artifact.new
      input.artifact.artifact_uri = "sha256:#{sha256}"
      input.bundle = bundle
      input.artifact_trust_root = @trust_root
      Sigstore::VerificationInput.new(input)
    end
  end
end
