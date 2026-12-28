#!/bin/sh
# The first release gate (PLAN.md): the archive given, on a machine with only a C compiler and git, makes a
# project, then checks, runs, tests and builds it. It also adds a package and calls C, which are what
# else `mori` needs another program for.
set -eux
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
tar -xzf "$1" -C "$work"
cd "$work"
test -s mori-*/LICENSE
test -s mori-*/THIRD-PARTY.txt
PATH=$(echo "$work"/mori-*):$PATH
[ "$(command -v mori)" = "$(echo "$work"/mori-*/mori)" ]
mori --version

# Fails unless the command succeeds and prints just the text given first. A command inside `[ ]` or
# before `&&` may fail unseen, since `set -e` looks at neither.
prints() {
  want=$1
  shift
  got=$("$@")
  [ "$got" = "$want" ]
}

mori new forest
cd forest
mori check
prints "Hello, forest!" mori run
mori test
mori build
prints "Hello, forest!" ./forest
rm forest
mori build --release
prints "Hello, forest!" ./forest

mori new oak
git -C oak init -q
git -C oak add -A
git -C oak -c user.name=mori -c user.email=mori@localhost commit -qm oak
git -C oak tag v0.1.0
mori add "file://$PWD/oak"
mori check

# Files in no project, which need not declare that they call C.
mkdir ../files
cd ../files

# Big integers use GMP in `mori run`, and the runtime's own code in a binary.
cat > big.mori <<'MORI'
let big: BigInt = 7 ** 50
print("#{big}")
MORI
seven=1798465042647412146620280340569649349251249
prints $seven mori run big.mori
mori build big.mori -o big
prints $seven ./big

cat > c.mori <<'MORI'
extern "C" from "m" {
  fn sqrt(x: Float) -> Float
}
print("#{unsafe { sqrt(16.0) }}")
MORI
mori check c.mori
prints 4.0 mori run c.mori
mori build c.mori -o c
prints 4.0 ./c
echo "the archive works"
