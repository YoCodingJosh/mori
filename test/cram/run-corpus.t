The M7 gate: each corpus program that runs prints exactly its `.out`. A program runs as
examples/README.md says: in an empty directory, with NAME.in on standard input, NAME.args
as its arguments, one per line, and no environment variables. A library, with no `main`
and no script statements, runs under `mori test` instead (D0039). Only standard output is
compared, since calc's `dbg` writes to standard error. A program that prints something
else shows the difference and what it wrote to standard error; one that exits with a
status other than 0 shows it.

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
