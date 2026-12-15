# Releasing

1. Bump `lib/gemattest/version.rb`, date the CHANGELOG entry, merge to main.
2. Run the **Release** workflow from the Actions tab on `main`. It runs the
   tests, then `rubygems/release-gem`, which tags `vX.Y.Z`, pushes the gem to
   RubyGems.org through trusted publishing and attaches a Sigstore attestation.
3. Create a GitHub release for the new tag so the Action can be pinned to it.

The trusted publisher on RubyGems.org is this repository, workflow
`release.yml`, environment `rubygems`.
