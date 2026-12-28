#!/bin/sh
# Builds `mori` for a release and packs it, with its licenses, as DIR/mori-VERSION-PLATFORM.tar.gz.
# It refuses a binary that would need a library its user may not have. GMP_LICENSES is the
# directory with GMP's license texts.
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

name=mori-$($binary --version)-$platform
work=$(mktemp -d)
mkdir -p "$work/$name" "$out"
cp $binary "$work/$name/mori"
chmod 755 "$work/$name/mori"
cp LICENSE "$work/$name/"
docs=$(opam var prefix)/doc
{
  cat tools/release/third-party.txt
  for text in "$docs/ocaml/LICENSE" "$docs/cmdliner/LICENSE.md" "$docs/yojson/LICENSE.md" \
    "$GMP_LICENSES/COPYING.LESSERv3" "$GMP_LICENSES/COPYINGv3"; do
    printf '\n%s\n\n' "------------------------------------------------------------------------"
    cat "$text"
  done
} > "$work/$name/THIRD-PARTY.txt"
tar -czf "$out/$name.tar.gz" -C "$work" "$name"
rm -rf "$work"
echo "$out/$name.tar.gz"
