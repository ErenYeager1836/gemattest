# Changelog

## 0.1.0 (unreleased)

First release.

- `gemattest pin`, `verify` and `diff`, also available as `bundle attest`.
- Verifies RubyGems.org Sigstore attestations against the sha256 in `Gemfile.lock`'s CHECKSUMS section.
- Pins GitHub, GitLab and generic OIDC identities per gem name in `Gemfile.attest`.
- Text, JSON, Markdown and GitHub annotation output; composite GitHub Action.
