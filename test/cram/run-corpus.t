The M7 and M8 gates: each corpus program that runs prints exactly its `.out`. A program
runs as examples/README.md says: in an empty directory, with NAME.in on standard input,
NAME.args as its arguments, one per line, and no environment variables. A library, with no
`main` and no script statements, runs under `mori test` instead (D0039). Only standard
output is compared, since calc's `dbg` writes to standard error. A program that prints
something else shows the difference and what it wrote to standard error; one that exits
with a status other than 0 shows it.

  $ ex=$(cd ../../examples && pwd)
  $ mori=$(command -v mori)
  $ run() {
  >   name=$1; command=${2:-run}
  >   set --
  >   if [ -f "$ex/$name.args" ]; then
  >     while IFS= read -r a; do set -- "$@" "$a"; done < "$ex/$name.args"
  >   fi
  >   input=/dev/null
  >   if [ -f "$ex/$name.in" ]; then input="$ex/$name.in"; fi
  >   dir=$(mktemp -d); out=$(mktemp); err=$(mktemp)
  >   status=0
  >   (cd "$dir" && env -i "$mori" "$command" "$ex/$name.mori" "$@") < "$input" > "$out" 2> "$err" || status=$?
  >   if ! cmp -s "$ex/$name.out" "$out"; then
  >     echo "$name prints something else:"
  >     diff "$ex/$name.out" "$out"
  >     cat "$err"
  >   fi
  >   if [ "$status" != 0 ]; then echo "$name exits with $status"; fi
  > }

  $ run hello
  $ run grep-lite
  $ run word-count
  $ run calc
  $ run bank-transfer
  $ run config-loader
  $ run inventory
  $ run json-pretty
  $ run shapes
  $ run csv-to-json
  $ run frame-parser
  $ run todo-cli
  $ run log-analyzer
  $ run markdown-lite
  $ run game-of-life
  $ run string-ext
  $ run list-props test

The M8 gate: the actor programs, each on the one scheduler. kv-store's store crashes twice,
and each crash's report goes to standard error, which is not compared.

  $ run rate-limiter
  $ run kv-store
  $ run job-queue
  $ run traffic-light

The M10 gate: chat-room is a library whose tests run under the simulated scheduler (D0083),
with links, monitors and a supervisor (D0047, D0084).

  $ run chat-room test

The M11 gate: plugin-sandbox runs each plugin with `Mori.eval`, granted only `Stdio` and
under a budget (D0049, D0085).

  $ run plugin-sandbox

The M12 gate: url-shortener and http-retry each serve on a port the system picks, and act as
clients of their own server over local sockets, each request in a process of its own (D0050,
D0092). http-retry's timeouts are real, so it takes about two seconds.

  $ run url-shortener
  $ run http-retry

The M19 gate: zlib-crc calls zlib's `crc32`, through a library `mori run` compiles for it
(D0122). The C compiler finds its own parts through `PATH`, so this run keeps it.

  $ (cd "$(mktemp -d)" && env -i PATH="$PATH" "$mori" run "$ex/zlib-crc.mori") < "$ex/zlib-crc.in" > zlib-crc.txt
  $ diff "$ex/zlib-crc.out" zlib-crc.txt

The programs D0169 added for the standard library. notes-service serves over local sockets.

  $ run guessing-game
  $ run log-filter
  $ run tree-walk
  $ run find-duplicates
  $ run journal
  $ run bmp-image
  $ run text-diff
  $ run stats-report
  $ run forest-fire
  $ run notes-service

bank-transfer defaults the count of payments only when the request has none. A count too
large for an `Int` stops the run with an error rather than sending one payment.

  $ printf '2 x 10.00 from chk-1 to sav-1\n9223372036854775808 x 1.00 from chk-1 to sav-1\n' |
  >   "$mori" run "$ex/bank-transfer.mori"
  sent $20.00 from chk-1 to sav-1
  error: line 2: `9223372036854775808` is too many payments
  [1]
