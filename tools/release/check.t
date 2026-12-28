An incomplete archive must fail before running the binary. In particular,
`set -e` ignores the first failure in `test -s LICENSE && test -s THIRD-PARTY.txt`.

  $ mkdir mori-test
  $ printf '#!/bin/sh\necho ran\nexit 42\n' > mori-test/mori
  $ chmod +x mori-test/mori
  $ check() {
  >   tar -czf release.tar.gz mori-test
  >   sh ./check.sh release.tar.gz 2>/dev/null
  > }
  $ echo notices > mori-test/THIRD-PARTY.txt
  $ check
  [1]
  $ echo license > mori-test/LICENSE
  $ : > mori-test/THIRD-PARTY.txt
  $ check
  [1]
  $ echo notices > mori-test/THIRD-PARTY.txt
  $ check
  ran
  [42]
