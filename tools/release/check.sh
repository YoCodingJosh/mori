#!/bin/sh
# The first release gate (PLAN.md): the archive given, on a machine with only a C compiler and git, makes a
# project, then checks, runs, tests and builds it. It also adds a package and calls C, which are what
# else `mori` needs another program for.
set -eux
work=$(mktemp -d)
tar -xzf "$1" -C "$work"
cd "$work"
PATH=$(echo "$work"/mori-*):$PATH
[ "$(command -v mori)" = "$(echo "$work"/mori-*/mori)" ]
mori --version
test -s mori-*/LICENSE && test -s mori-*/THIRD-PARTY.txt

mori new forest
cd forest
mori check
[ "$(mori run)" = "Hello, forest!" ]
mori test
mori build
[ "$(./forest)" = "Hello, forest!" ]
mori build --release
[ "$(./forest)" = "Hello, forest!" ]

# Big integers use GMP in `mori run`, and the runtime's own code in a binary.
cat > big.mori <<'MORI'
let big: BigInt = 7 ** 200
print("#{big % 1000003}")
MORI
mori build big.mori -o big
[ "$(mori run big.mori)" = "$(./big)" ]

cat > c.mori <<'MORI'
extern "C" from "m" {
  fn cbrt(x: Float) -> Float
}
print("#{unsafe { cbrt(27.0) }}")
MORI
mori check c.mori && mori build c.mori -o c
[ "$(mori run c.mori)" = "$(./c)" ]

(cd .. && mori new oak)
git -C ../oak init -q
git -C ../oak add -A
git -C ../oak -c user.name=mori -c user.email=mori@localhost commit -qm oak
git -C ../oak tag v0.1.0
mori add "file://$work/oak"
mori check
echo "the archive works"
