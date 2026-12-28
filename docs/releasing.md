# Releasing Mori

1. Set the version in `dune-project`, without `-dev`. Run `dune build` to update `mori.opam`, change the
   version in `mori.opam.locked`, and run `dune promote` for the tests that print it.
2. Commit, push, and wait for CI.
3. Tag the commit and push the tag: `git tag v0.1.0 && git push origin v0.1.0`.
   [release.yml](../.github/workflows/release.yml) builds the archives, tries each on clean machines
   and drafts a release. A tag that is not the version in `dune-project` fails at once.
4. Edit the draft's [notes](../tools/release/notes.md) and publish it. Keep the source instructions and
   `gmp-6.3.0.tar.xz` alongside the binaries for as long as they are available. Each binary archive
   contains Mori's `LICENSE` and a `THIRD-PARTY.txt` with the licenses and a link to that release.
5. After publishing the first release, set `binariesAvailable` to `true` in
   [site.ts](../playground/src/lib/site.ts), then [rebuild and deploy the site](../playground/README.md#deploying).
6. Set the next version, with `-dev`.

To try the archives without a release, run the workflow by hand: `gh workflow run release.yml`. To build
the Linux one on your own machine, see [Containerfile](../tools/release/Containerfile).

## Relinking with a modified GMP

The CLI links GNU MP statically through Zarith. Both Linux and macOS use the same
[build script](../tools/release/build-gmp.sh) and verified source. Download **Source code** and
`gmp-6.3.0.tar.xz` from the same [release](https://github.com/YoCodingJosh/mori/releases).
Unpack them side by side and make your changes in `gmp-6.3.0/`.

Start in the freshly unpacked Mori directory with an initialized opam 2.2 or newer, a C compiler,
make, m4 and pkg-config. Use a fresh switch so Zarith picks up the new GMP headers and library.

```sh
export GMP_PREFIX="$(dirname "$PWD")/gmp-local"
tools/release/build-gmp.sh "$GMP_PREFIX" ../gmp-6.3.0
export PKG_CONFIG_PATH="$GMP_PREFIX/lib/pkgconfig"
opam switch create . ocaml-base-compiler.5.5.2 --no-install
opam install . --deps-only --locked --no-depexts
opam exec -- dune build --profile release bin/main.exe
_build/default/bin/main.exe --version
```

To install the relinked CLI, copy `_build/default/bin/main.exe` to a directory on your `PATH`
under the name `mori`. The standard [archive check](../tools/release/check.sh) exercises big
integers in both the interpreter and a native program.
