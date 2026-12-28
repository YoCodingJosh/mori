# Releasing Mori

1. Set the version in `dune-project`, without `-dev`. Run `dune build` to update `mori.opam`, change the
   version in `mori.opam.locked`, and run `dune promote` for the tests that print it.
2. Commit, push, and wait for CI.
3. Tag the commit and push the tag: `git tag v0.1.0 && git push origin v0.1.0`.
   [release.yml](../.github/workflows/release.yml) builds the archives, tries each on clean machines
   and drafts a release. A tag that is not the version in `dune-project` fails at once.
4. Edit the draft's notes, whose start comes from [notes.md](../tools/release/notes.md), and publish it.
5. Set the next version, with `-dev`.

To try the archives without a release, run the workflow by hand: `gh workflow run release.yml`. To build
the Linux one on your own machine, see [Containerfile](../tools/release/Containerfile).
