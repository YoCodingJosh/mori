#!/bin/sh
# Build the same static GMP on every runner. Keep the verified source archive
# for the release. A second argument selects an unpacked source tree to modify.
set -eu
prefix=$1
mkdir -p "$prefix"
prefix=$(cd "$prefix" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
if [ "$#" -eq 2 ]; then
  src=$(cd "$2" && pwd)
else
  archive=$prefix/gmp-6.3.0.tar.xz
  curl -fsSL https://ftp.gnu.org/gnu/gmp/gmp-6.3.0.tar.xz -o "$archive"
  sum=a3c2b80201b89e68616f4ad30bc66aee4927c3ce50e33929ca819d5c43538898
  case $(uname -s) in
    Darwin) echo "$sum  $archive" | shasum -a 256 -c ;;
    *) echo "$sum  $archive" | sha256sum -c ;;
  esac
  tar -xJf "$archive" -C "$work"
  src=$work/gmp-6.3.0
fi

mkdir "$work/build"
cd "$work/build"
set -- --prefix="$prefix" --disable-shared --with-pic
case $(uname -s)-$(uname -m) in
  Linux-x86_64) set -- "$@" --enable-fat ;;
  Darwin-arm64) set -- "$@" --build=aarch64-apple-darwin ;;
esac
# GMP 6.3.0's configure probes predate the C23 meaning of f().
CFLAGS="${CFLAGS:--O2 -std=gnu11}" "$src/configure" "$@"
case $(uname -s) in
  Darwin) jobs=$(sysctl -n hw.ncpu) ;;
  *) jobs=$(nproc) ;;
esac
make -j"$jobs"
make install
cp "$src/COPYING.LESSERv3" "$src/COPYINGv3" "$prefix/"
