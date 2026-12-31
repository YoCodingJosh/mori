Standard input a line at a time, in both tiers (D0169).

  $ both() {
  >   mori run $1.mori < $2 > run.txt 2>&1; echo "[$?]" >> run.txt
  >   ./$1 < $2 > built.txt 2>&1; echo "[$?]" >> built.txt
  >   cat run.txt; diff run.txt built.txt
  > }

Each line is given once, whoever asks: `read_line`, a loop, `to_list` and `read_all` each go on from
where the last one stopped. A loop takes no more than it uses.

  $ cat > once.mori <<'MORI'
  > print("#{stdin.read_line()}")
  > for (n, line) in stdin.lines().filter({ it != "skip" }).enumerate() {
  >   if line == "next" { continue }
  >   if line == "stop" { break }
  >   print("#{n}: #{line}")
  > }
  > let more = stdin.lines()
  > print("#{more.next()} #{stdin.lines().next()} #{more.next()}")
  > let lengths = stdin.lines().filter_map { if it.is_empty() { None } else { Some(it.length()) } }
  > print("#{lengths.next()} #{lengths.next()}")
  > print("#{[stdin.read_all()]}")
  > print("#{[stdin.read_all()]} #{stdin.read_line()} #{stdin.lines().to_list()}")
  > MORI
  $ mori build --check-leaks once.mori
  $ printf 'one\ntwo\nskip\nnext\r\nthree\nstop\na\nb\nc\n\n\nfour\nh\303\251\nthe\r\nrest\r' > input
  $ both once input
  Some("one")
  0: two
  2: three
  Some("a") Some("b") Some("c")
  Some(4) Some(2)
  ["the\r\nrest\r"]
  [""] None []
  [0]
  $ both once /dev/null
  None
  None None None
  None None
  [""]
  [""] None []
  [0]

Nothing is computed before it is asked for.

  $ cat > lazy.mori <<'MORI'
  > let shouted = stdin.lines().map { line ->
  >   print("mapping #{line}")
  >   line.capitalized()
  > }
  > print("before")
  > for word in shouted {
  >   print(word)
  >   if word == "Fern" { break }
  > }
  > print("left: #{stdin.lines().to_list()}")
  > MORI
  $ mori build --check-leaks lazy.mori
  $ printf 'oak\nfern\nmoss' > input
  $ both lazy input
  before
  mapping oak
  Oak
  mapping fern
  Fern
  left: ["moss"]
  [0]

Lines longer than a read, many short ones, a character split between two reads, and text that ends
without a newline, or with a return alone.

  $ cat > sizes.mori <<'MORI'
  > var (lines, letters, last) = (0, 0, "")
  > for line in stdin.lines() {
  >   lines += 1
  >   letters += line.length()
  >   last = line
  > }
  > print("#{lines} #{letters} #{[last.take(3)]}")
  > MORI
  $ mori build --check-leaks sizes.mori
  $ awk 'BEGIN { for (i = 0; i < 300000; i++) printf "é"; print ""; for (i = 0; i < 50000; i++) print i; for (i = 0; i < 90000; i++) printf "森" }' > input
  $ both sizes input
  50002 628890 ["森森森"]
  [0]
  $ printf 'a\n\r' > input && both sizes input
  1 1 ["a"]
  [0]
  $ printf 'a\nb\n\n' > input && both sizes input
  3 2 [""]
  [0]

A closed input and a directory hold nothing.

  $ for run in "mori run sizes.mori" ./sizes; do $run <&-; $run < .; done
  0 0 [""]
  0 0 [""]
  0 0 [""]
  0 0 [""]

Only the process that reads waits. The clock ticks while the main process waits for a line, two that
wait at once share what comes, and a reader that a link ends takes nothing with it. The input stays
open to the end, and each line is sent once the program says it is ready for it. If the program dies
first, this goes on without it, and shows how it ended.

  $ cat > waits.mori <<'MORI'
  > import std/fs
  > actor Ticker {
  >   on tick(_ clock: Clock, _ dir: fs.Dir) {
  >     clock.sleep(for: 50ms)
  >     let _ = dir.write("ticked", text: "")
  >   }
  > }
  > actor Doomed {
  >   on crash() { panic("over") }
  > }
  > actor Reader {
  >   on line(_ stdio: Stdio) -> String? { stdio.read_line() }
  >   on line_with(_ other: Ref[Doomed], _ stdio: Stdio) {
  >     link(other)
  >     let _ = stdio.read_line()
  >   }
  > }
  > let here = env.fs.dir(".")
  > let ticker = spawn Ticker()
  > send ticker.tick(env.clock, here)
  > print("#{stdin.read_line()}")
  > let answers = (0..<2).map { _ ->
  >   let reader = spawn Reader()
  >   async reader.line(stdin)
  > }
  > let _ = here.write("both", text: "")
  > print("#{answers.filter_map { it.await() }.sorted()}")
  > let doomed = spawn Doomed()
  > let reader = spawn Reader()
  > send reader.line_with(doomed, stdin)
  > env.clock.sleep(for: 100ms)
  > send doomed.crash()
  > env.clock.sleep(for: 100ms)
  > let _ = here.write("ended", text: "")
  > print("#{stdin.read_line()}")
  > MORI
  $ mori build --check-leaks waits.mori
  $ expect() { for _ in $(seq 400); do test -e $1 && return; sleep 0.05; done; echo "no $1"; }
  $ trap : PIPE
  $ converse() {
  >   rm -f ticked both ended feed; mkfifo feed
  >   timeout 60 "$@" < feed 2> err &
  >   exec 3> feed
  >   expect ticked; echo first >&3
  >   expect both; printf 'oak\nfern\n' >&3
  >   expect ended; echo last >&3
  >   wait $! || { echo "[$?]"; cat err; }
  >   exec 3>&-
  > }
  $ converse mori run waits.mori
  Some("first")
  ["fern", "oak"]
  Some("last")
  $ for threads in 1 4; do MORI_THREADS=$threads converse ./waits; done
  Some("first")
  ["fern", "oak"]
  Some("last")
  Some("first")
  ["fern", "oak"]
  Some("last")

One read can drain the pipe and put both lines in the runtime's buffer.
Keep the writer open and send nothing else until both actors have replied.
An actor that missed the refill would wait for the next write.

  $ cat > pairs.mori <<'MORI'
  > actor Reader {
  >   on line(_ stdio: Stdio) -> String? { stdio.read_line() }
  > }
  > let readers = (0..<2).map { _ -> spawn Reader() }
  > for i in 0..<256 {
  >   let calls = readers.map { reader -> async reader.line(stdin) }
  >   print("ready")
  >   let lines = calls.filter_map { it.await() }.sorted()
  >   if lines != ["#{i}-a", "#{i}-b"] { panic("wrong pair at #{i}: #{lines}") }
  > }
  > MORI
  $ mori build --check-leaks pairs.mori
  $ MORI_THREADS=4 python3 - <<'PY'
  > import subprocess
  > with subprocess.Popen(["timeout", "60", "./pairs"], stdin=subprocess.PIPE,
  >                       stdout=subprocess.PIPE) as p:
  >     for i in range(256):
  >         if p.stdout.readline() != b"ready\n":
  >             raise SystemExit(f"stopped before pair {i}")
  >         p.stdin.write(f"{i}-a\n{i}-b\n".encode())
  >         p.stdin.flush()
  >     raise SystemExit(p.wait())
  > PY

A stream is not a list, and where one is needed the fix keeps the values: once, where the name gets
them, since a second `.to_list()` would find nothing left.

  $ cat > needs.mori <<'MORI'
  > let lines = stdin.lines()
  > print(lines[0])
  > print("#{lines.length()} #{lines}")
  > fn count(_ xs: List[String]) -> Int { xs.length() }
  > print("#{count(lines)} #{count(stdin.lines())}")
  > test "drawn" {
  >   forall n in 3 { assert n == 3 }
  > }
  > MORI
  $ mori check needs.mori
  error[E0129]: `Stream[String]` has no index
   --> needs.mori:2:7
    |
  2 | print(lines[0])
    |       ^^^^^
    = note: a `Stream` gives each value once, as it comes; `.to_list()` keeps them all
    = help: keep all its values with `.to_list()`
  
  error[E0083]: `Stream[String]` has no method `length`
   --> needs.mori:3:16
    |
  3 | print("#{lines.length()} #{lines}")
    |                ^^^^^^
    = note: a `Stream` gives each value once, as it comes; `.to_list()` keeps them all
    = help: keep all its values with `.to_list()`
  
  error[E0075]: `Stream[String]` does not implement `Show`
   --> needs.mori:3:28
    |
  3 | print("#{lines.length()} #{lines}")
    |                            ^^^^^ `#{...}` shows its value with `Show`
    = note: a `Stream` gives each value once, as it comes; `.to_list()` keeps them all
  
  error[E0057]: expected `List[String]`, found `Stream[String]`
   --> needs.mori:5:16
    |
  5 | print("#{count(lines)} #{count(stdin.lines())}")
    |                ^^^^^ expected `List[String]`
    = note: a `Stream` gives each value once, as it comes; `.to_list()` keeps them all
    = help: keep all its values with `.to_list()`
  
  error[E0057]: expected `List[String]`, found `Stream[String]`
   --> needs.mori:5:32
    |
  5 | print("#{count(lines)} #{count(stdin.lines())}")
    |                                ^^^^^^^^^^^^^ expected `List[String]`
    = note: a `Stream` gives each value once, as it comes; `.to_list()` keeps them all
    = help: keep all its values with `.to_list()`
  
  error[E0057]: `forall` cannot draw from an integer
   --> needs.mori:7:15
    |
  7 |   forall n in 3 { assert n == 3 }
    |               ^ expected a `List` or a `Range`
    = note: `forall x in xs` draws a list's elements or a range's integers
  
  [1]
  $ mori check --json needs.mori | grep -A 12 '"edits"' | grep '"\(line\|column\|replacement\)"' | tr -d ' \n'
  "start":{"offset":25,"line":1,"column":26},"end":{"offset":25,"line":1,"column":26}"replacement":".to_list()""start":{"offset":25,"line":1,"column":26},"end":{"offset":25,"line":1,"column":26}"replacement":".to_list()""start":{"offset":25,"line":1,"column":26},"end":{"offset":25,"line":1,"column":26}"replacement":".to_list()""start":{"offset":174,"line":5,"column":45},"end":{"offset":174,"line":5,"column":45}"replacement":".to_list()"
