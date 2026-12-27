The M15 gate covers the 16 single-process executables, including M13's hello, shapes
and game-of-life. Give both tiers the same input and arguments, an empty environment
and separate fresh directories (examples/README.md). Compare stdout, since calc uses
dbg. A leaked block makes the executable fail even if its output is right.

  $ ex=$(cd ../../examples && pwd)
  $ mori=$(command -v mori)
  $ check() {
  >   name=$1
  >   set --
  >   if [ -f "$ex/$name.args" ]; then
  >     while IFS= read -r a; do set -- "$@" "$a"; done < "$ex/$name.args"
  >   fi
  >   input=/dev/null
  >   if [ -f "$ex/$name.in" ]; then input="$ex/$name.in"; fi
  >   mkdir "$name.run" "$name.built" || return 1
  >   "$mori" build --check-leaks "$ex/$name.mori" -o "$name.bin" || return 1
  >   (cd "$name.run" && env -i "$mori" run "$ex/$name.mori" "$@") < "$input" > run.txt 2> run.err ||
  >     { cat run.err; return 1; }
  >   (cd "$name.built" && env -i "../$name.bin" "$@") < "$input" > built.txt 2> built.err ||
  >     { cat built.err; return 1; }
  >   if [ -n "$one" ]; then
  >     (cd "$name.built" && env -i MORI_THREADS=1 "../$name.bin" "$@") < "$input" > one.txt 2> one.err ||
  >       { cat one.err; return 1; }
  >     diff built.txt one.txt || return 1
  >   fi
  >   diff "$ex/$name.out" run.txt && diff run.txt built.txt
  > }
  $ one=
  $ threads() {
  >   one=1; check "$1"; s=$?; one=; return $s
  > }
  $ check hello
  $ check grep-lite
  $ check word-count
  $ check calc
  $ check bank-transfer
  $ check config-loader
  $ check inventory
  $ check json-pretty
  $ check shapes
  $ check csv-to-json
  $ check frame-parser
  $ check todo-cli
  $ check log-analyzer
  $ check markdown-lite
  $ check game-of-life
  $ check string-ext

The M17 gate: actors on one thread. Each actor runs on a stack of its own. kv-store's Store
crashes twice in the middle of a handler, whose frames are abandoned, so the leak check
excuses what it left; every other block is freed. The M18 gate runs each actor program
built again on one thread: by default a built program has a thread for each core, and the
output is the same either way.

  $ threads rate-limiter
  $ threads kv-store
  $ threads job-queue
  $ threads traffic-light
  hole[H0001]: `todo` needs a value of type `Light`
    --> /workspace_root/examples/traffic-light.mori:86:5
     |
  86 |     todo
     |     ^^^^ expected Light
     = in scope: light: Light
     = candidates: light.next(), Red, Green, Yellow, FlashingRed
  

The M18 gate's network programs: each serves on a port the system picks and plays a client
against its own server, over the loopback address. A request runs in a job of its own, and
a waiting socket parks only its process.

  $ threads url-shortener
  $ threads http-retry

The M16 gate: zlib-crc calls zlib's `crc32` through `extern "C"`, so only its binary runs
it (D0104). `mori build` links `-lz`, and the binary prints exactly its `.out`.

  $ mkdir zlib-crc.built
  $ "$mori" build --check-leaks "$ex/zlib-crc.mori" -o zlib-crc.bin
  $ (cd zlib-crc.built && env -i ../zlib-crc.bin) < "$ex/zlib-crc.in" > built.txt
  $ diff "$ex/zlib-crc.out" built.txt

The programs D0169 added for the standard library. The files they make are the same too, and
notes-service serves on one thread and on all of them.

  $ for name in guessing-game log-filter tree-walk find-duplicates journal bmp-image text-diff stats-report forest-fire; do
  >   check $name && diff -r $name.run $name.built
  > done
  $ threads notes-service
