# gemattest

[![CI](https://github.com/ErenYeager1836/gemattest/actions/workflows/ci.yml/badge.svg)](https://github.com/ErenYeager1836/gemattest/actions/workflows/ci.yml)
[![Gem Version](https://img.shields.io/gem/v/gemattest)](https://rubygems.org/gems/gemattest)

**Pin who published each gem in your `Gemfile.lock`, and fail CI when that changes.**

Gems pushed to RubyGems.org through trusted publishing (for example with
`rubygems/release-gem`) carry a Sigstore attestation: a signature, logged in Rekor, that binds the `.gem` file's
sha256 to the GitHub or GitLab repository and workflow that built it. Rails,
rake, the `ruby/*` default gems and many others ship them today.

Nothing on the consuming side uses them. Bundler and `gem install` do not check
attestations, and nothing remembers that `rake` has always come from
`ruby/rake`'s `push_gem.yml` workflow. So the attack attestations were meant to
stop still works: someone with a stolen API key pushes `rake 13.4.3` from their
laptop, with no attestation, or with one from their own repository, and every
`bundle update` takes it.

gemattest closes that loop, the way SSH's `known_hosts` does for servers:

1. `gemattest pin` verifies every locked gem's attestations and records the
   proven publisher identity in `Gemfile.attest`, next to `Gemfile.lock`.
2. `gemattest verify` (in CI) requires each locked gem to still be attested by
   its pinned publisher. Pins follow the gem *name* across versions, so a new
   release must come from the same place as the old one.
3. `gemattest diff git:origin/main` shows, in a pull request, any pin that
   changed or disappeared, so a publisher change is a reviewed decision.

## Install

```sh
gem install gemattest
# or, as a Bundler plugin: bundle plugin install gemattest   (then `bundle attest ...`)
```

Requires Ruby 3.3 or later (3.2 reached end of life in March 2026). The only runtime dependency is
[sigstore-ruby](https://github.com/sigstore/sigstore-ruby).

## Use

Your `Gemfile.lock` needs a `CHECKSUMS` section (recent Bundler versions write
one; add it to an existing lockfile with `bundle lock --add-checksums`). The
checksum is what the attestation is checked against, so nothing is downloaded.

```console
$ gemattest pin
pass pinned           actioncable: GitHub rails/rails (release.yml)
...
pass pinned           rake: GitHub ruby/rake (push_gem.yml)
warn new-unpinned     zeitwerk: no attestation on rubygems.org
gemattest pin passed: 60 new-unpinned, 32 pinned
```

That is a real Rails 8.1 app: 32 of its 92 gems are attested today (all of
Rails, rake, bcrypt and the `ruby/*` gems), and pinning took about 3 seconds.
Commit `Gemfile.attest`:

```yaml
version: 1
gems:
  rake:
    identities:
    - kind: GitHub
      repository: ruby/rake
      workflow: push_gem.yml
```

From then on, any locked `rake` must be attested by `ruby/rake`. Editing the
pin to name another repository shows what a foreign publisher looks like:

```console
$ gemattest verify
FAIL mismatch         rake-13.4.2: attested by GitHub ruby/rake (push_gem.yml); pinned GitHub someone-else/rake (push_gem.yml)
gemattest verify FAILED: 1 mismatch, 31 ok, 80 unattested
$ gemattest pin
FAIL changed          rake: GitHub someone-else/rake (push_gem.yml) -> GitHub ruby/rake (push_gem.yml) (re-run with --accept rake if expected)
```

### What fails

| Status | Meaning | Fails |
|---|---|---|
| `ok` | attested by a pinned identity | |
| `mismatch` | attested and verified, but by someone else | yes |
| `lost` | the gem has a pin, this file has no attestation | yes |
| `invalid` | an attestation exists but does not verify against the lockfile's sha256 | yes |
| `no-checksum` | the gem has a pin but the lockfile has no sha256 for it | yes |
| `error` | rubygems.org could not be reached | yes |
| `known-unattested` | this file had no attestation when it was pinned either (e.g. one platform build) | |
| `unpinned` / `unattested` | no pin yet / no attestation and no pin | with `--strict` |

`pin` adds `changed` (a gem's publisher differs from its pin; refused unless
you pass `--accept GEM`) and `dropped` (a pinned gem lost every attestation).
`diff` reports `changed`, `dropped`, `pinned`, `removed` and
`more-unattested`. Exit codes: 0 pass, 1 fail, 2 usage error.

Gems from git, path or other gem servers are listed as `skipped`: only
RubyGems.org serves attestations.

### In CI

```yaml
- uses: ErenYeager1836/gemattest@v0.1.0
  # with: { command: verify, lockfile: Gemfile.lock, strict: false }
- if: github.event_name == 'pull_request'
  uses: ErenYeager1836/gemattest@v0.1.0
  with:
    command: diff    # changed/dropped pins against the PR's base branch, offline
```

`--format github` writes annotations and a job summary; `--format json` and
`--format markdown` are also available.

### After `bundle update`

Run `gemattest pin` again. Gems already pinned are checked (a new publisher is
refused), newly attested gems are pinned, and pins for gems that left the
lockfile are removed. The pull request diff of `Gemfile.attest` shows exactly
which trust decisions changed.

## How it compares

* **Bundler `CHECKSUMS`** prove you get the same bytes every time. They do not
  say who published them: a malicious release gets a checksum too.
* **[gem-guardian](https://github.com/kanutocd/gem-guardian)** checks
  checksums against the registry and reports provenance for each run. It does
  not remember a publisher across versions, and a gem with no provenance is
  reported as unsupported rather than failed, which is exactly what a
  key-theft release looks like. gemattest's subject is that continuity.
* **[lockattest](https://github.com/ErenYeager1836/lockattest)** is the same
  idea for Python's `pylock.toml` and PEP 740.

## Trust model

See [docs/DESIGN.md](docs/DESIGN.md). In short: each bundle is verified with
sigstore-ruby against Sigstore's production trust root, refreshed once per run
over TUF (or the root bundled with the gem, with `--offline`), including the
certificate chain, the Rekor inclusion proof and signed entry timestamp, and
the signature over the lockfile's sha256. The identity is read from the Fulcio
certificate's extensions, so it cannot be claimed by whoever uploads the
attestation. What gemattest cannot do: decide that the *first* identity it sees
is the right one (that is your review of `Gemfile.attest`), or protect a gem
that has never been attested.

## License

Apache-2.0
