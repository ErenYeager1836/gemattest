# gemattest design

Status: implemented in 0.1.0. Last reviewed 2026-12-15.

## The gap

RubyGems.org accepts Sigstore attestations with a gem push made through
trusted publishing, and serves them at
`GET /api/v1/attestations/<full_name>.json`: an array of Sigstore bundles
(v0.3, `messageSignature`) whose signature covers the `.gem` file's sha256 and
whose short-lived Fulcio certificate names the CI workflow that pushed it.

Nothing on the install side consumes them:

- Bundler and `gem install` do not fetch or verify attestations. Trail of
  Bits' October 2026 survey of package managers lists Bundler among those that
  do not verify, and proposes lockfiles that pin publisher identities.
- Bundler's `CHECKSUMS` section pins bytes, not publishers: an attacker's
  release gets a checksum on the next `bundle update` like any other.
- gem-guardian (2026) reports provenance for each run, but keeps no memory of
  who published a gem before, and treats a gem with no provenance as
  "unsupported", not as a failure.

The useful question is not "is this gem attested?" but "is it still attested
by the same publisher as last time?". Pushing an unattested release with a
stolen API key, or a release from a fork's workflow, is the attack that
trusted publishing makes visible, and only continuity catches it.

## What it does

```
gemattest pin                       # record verified publishers in Gemfile.attest
gemattest verify                    # CI: every locked file still attested by them
gemattest diff git:origin/main      # PR review: publisher changes, offline
```

### Inputs

`Gemfile.lock` is read directly; nothing is resolved or installed. From each
`GEM` section with remote `https://rubygems.org/` it takes name, version and
platform (split on the first `-`, as Bundler does) and joins the sha256 from
the `CHECKSUMS` section. `GIT`, `PATH` and other remotes are reported as
skipped. A gem without a checksum cannot be verified (the attestation signs a
digest and there is nothing to compare it with), so it is `no-checksum` when
pinned and `unattested` otherwise.

### Verification

For each file, fetch the bundles (8 requests in parallel by default) and, for
each bundle, with sigstore-ruby 0.3:

1. Decode it as a `dev.sigstore.bundle.v1.Bundle`.
2. Verify with `artifact_uri = "sha256:<lockfile digest>"` against Sigstore's
   production trust root: certificate chain to Fulcio, the signature over the
   digest, the Rekor entry's inclusion proof and signed entry timestamp, and the
   certificate's validity at the integrated time.
3. Read the identity from the leaf certificate's Fulcio extensions, never from
   anything the uploader controls:
   - GitHub (issuer `token.actions.githubusercontent.com`): `repository` from
     the source repository URI (OID 1.3.6.1.4.1.57264.1.12), `workflow` from
     the build config URI (…1.18) with `.github/workflows/` and `@ref` removed.
   - GitLab: `repository` and `workflow_filepath` the same way.
   - Anything else: `{issuer, subject}` (the SAN without `@ref`).

The verifier policy is `UnsafeNoOp` on purpose: there is no expected identity
at verification time. The identity is extracted and compared with the pin in
gemattest's own code, which keeps the comparison rules in one place.

The trust root is refreshed over TUF once per run, then every bundle is
verified against that in-memory root (lockattest learned that concurrent TUF
refreshes race on the cache). `--offline` uses the root bundled with the
sigstore gem; Rekor proofs inside the bundles are still checked.

### Identity comparison

Two identities are the same publisher when `kind` and the kind's proven keys
match: GitHub `repository` + `workflow`; GitLab `repository` +
`workflow_filepath`; OIDC `issuer` + `subject`. Repository names compare
case-insensitively. The ref (tag) is deliberately ignored, so every release
tag matches.

### Pins: `Gemfile.attest`

YAML, one entry per gem *name*:

```yaml
version: 1
gems:
  rake:
    identities: [{kind: GitHub, repository: ruby/rake, workflow: push_gem.yml}]
    unattested: [rake-13.4.2-java]   # (example) files with no attestation when pinned
```

Keying by name, not version, is what makes continuity work across
`bundle update`. A gem can have more than one identity (a project that moved
repositories, or builds platform gems elsewhere); any of them matches.

### Commands

`pin`, per gem name:

- fetch error → `error`, missing checksum → `no-checksum`/`new-unpinned`,
  an attestation that does not verify → `invalid`; nothing is written for it.
- no attestation on any file → `new-unpinned` (no pin) or `dropped` (pin kept).
- verified identities differ from the pin → `changed`, refused unless
  `--accept GEM`.
- otherwise record identities and the list of unattested files: `pinned` or
  `unchanged`.
- pins of gems no longer locked are `removed` (`--no-prune` keeps them).

`pin --check` writes nothing and fails if the file would change, so CI can
insist pins are current.

`verify`, per file: `ok` if any verified identity matches a pin; else
`known-unattested` if the file is listed as unattested; `lost` if it has no
attestation; `mismatch` if it is attested by someone else; `invalid` if
nothing verifies. Unpinned gems are `unpinned`/`unattested`, which fail only
with `--strict`.

`diff BASE [HEAD]` compares two pin files with no network: `changed`,
`dropped` (including a pin deleted while the gem is still locked),
`more-unattested`, `pinned`, `removed`, `unchanged`. `BASE` may be a path or
`git:REF[:PATH]`.

## Limits

- Trust on first use: the first identity seen for a gem is recorded. That is
  what the reviewed `Gemfile.attest` diff is for.
- Only RubyGems.org serves attestations; mirrors and private servers are
  skipped.
- An attacker who controls the legitimate repository's release workflow gets
  a matching identity. gemattest detects a change of publisher, not a
  compromised publisher.
- Yanked or re-pushed files keep their lockfile sha256; a re-push under the
  same version is caught by Bundler's checksum, not by gemattest.

## Alternatives considered

- **Verifying at install time.** Installs are often skipped (cached bundles in
  CI, deploy images), and a check that runs only on install misses them. A
  lockfile check runs on every pull request whether or not anything is
  installed. `bundle attest` is offered as a Bundler command, not a hook.
- **Storing identities inside `Gemfile.lock`.** Bundler rewrites the lockfile
  and drops unknown sections, so a separate file is the only stable place.
