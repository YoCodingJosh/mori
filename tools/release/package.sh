#!/bin/sh
# Builds `mori` for a release and packs it, with its licenses, as DIR/mori-VERSION-PLATFORM.tar.gz.
# GMP_PREFIX is the private installation made by build-gmp.sh.
set -eu
out=$1
root=$(cd "$(dirname "$0")/../.." && pwd)
cd "$root"

case $(uname -s)-$(uname -m) in
  Linux-x86_64) platform=linux-x86_64 ;;
  Linux-aarch64) platform=linux-arm64 ;;
  Darwin-arm64) platform=macos-arm64 ;;
  *) echo "no releases for $(uname -s) on $(uname -m)" >&2; exit 1 ;;
esac

# The archive we publish must be the source of the GMP Zarith actually uses.
prefix=$(opam var prefix)
test -s "$GMP_PREFIX/lib/libgmp.a"
if ! ocamlobjinfo "$prefix/lib/zarith/zarith.cmxa" | grep -F -- "-L$GMP_PREFIX/lib -lgmp" >/dev/null; then
  echo "Rebuild Zarith with PKG_CONFIG_PATH=$GMP_PREFIX/lib/pkgconfig" >&2
  exit 1
fi
# Zarith's installer omits LICENSE. tools/release/zarith-LICENSE is the file
# from Zarith-release-1.14/LICENSE in the tarball pinned by opam.
test "$(opam var zarith:version)" = 1.14

dune build --profile release bin/main.exe
binary=_build/default/bin/main.exe

# What is left once the system's own libraries are taken away.
case $platform in
  linux-*) needs=$(ldd $binary | grep -vE 'linux-vdso|ld-linux|lib(c|m|dl|pthread)\.so' || true) ;;
  macos-*) needs=$(otool -L $binary | tail -n +2 | grep -v '/usr/lib/' || true) ;;
esac
if [ -n "$needs" ]; then
  echo "the binary needs libraries that a user may not have:" >&2
  echo "$needs" >&2
  exit 1
fi

version=$($binary --version)
source=https://github.com/YoCodingJosh/mori
case $version in
  *-dev) ;; # A local trial has no release page.
  *) source=$source/releases/tag/v$version ;;
esac
name=mori-$version-$platform
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/$name" "$out"
cp $binary "$work/$name/mori"
chmod 755 "$work/$name/mori"
cp LICENSE "$work/$name/"
docs=$prefix/doc
{
  printf 'Mori %s · Copyright 2026 Josh Kennedy · Apache License 2.0 (see LICENSE)\n' "$version"
  printf 'Source and downloads: %s\n\n' "$source"
  cat tools/release/third-party.txt
  for text in "$docs/ocaml/LICENSE" tools/release/zarith-LICENSE "$docs/cmdliner/LICENSE.md" \
    "$docs/yojson/LICENSE.md" "$GMP_PREFIX/COPYING.LESSERv3" "$GMP_PREFIX/COPYINGv3"; do
    test -s "$text"
    printf '\n%s\n\n' "------------------------------------------------------------------------"
    cat "$text"
  done
} > "$work/$name/THIRD-PARTY.txt"
tar -czf "$out/$name.tar.gz" -C "$work" "$name"
echo "$out/$name.tar.gz"
