`mori build --cpu` names the processor to build for, as the C compiler does (D0140). It reaches every file
compiled, and the link. `CFLAGS` comes after it.

  $ cat > sums.mori <<'MORI'
  > var total = 0.0
  > for i in 0..<1000 { total += (i.to_float() * 0.1).sqrt() * 0.3 }
  > print("#{total}")
  > MORI
  $ mori run sums.mori > run.txt
  $ cat > cc.sh <<'SH'
  > #!/bin/sh
  > echo "$@" >> "$LOG"
  > exec $REAL "$@"
  > SH
  $ chmod +x cc.sh
  $ export REAL="${CC:-cc}" LOG="$PWD/log"
  $ CC="$PWD/cc.sh" mori build --cpu=native sums.mori -o tuned
  $ ./tuned | diff run.txt -
  $ grep -E -- 'program\.(c|o)' log | grep -cE -- '-m(arch|cpu)=native'
  2
  $ grep -vE -- '-m(arch|cpu)=native|-dumpmachine' log
  [1]
  $ mori build --cpu=no-such sums.mori 2>&1 | sed 's/`[^`]*` cannot/`CC` cannot/'
  mori build: `CC` cannot build for the processor `no-such`
  $ test -e sums
  [1]
