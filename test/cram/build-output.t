What a program has printed is sent before it waits, in both tiers, even to a file or a pipe (D0169).

`write` ends no line, and `print_error` writes one to standard error, after what was printed before.

  $ cat > both.mori <<'MORI'
  > env.stdio.write("a")
  > env.stdio.write("\u{0}é ")
  > env.stdio.print_error("to standard error")
  > env.stdio.print("b")
  > stdin.write("")
  > env.stdio.write("no newline")
  > MORI
  $ mori build --check-leaks both.mori
  $ for run in "mori run both.mori" ./both; do
  >   $run > out 2> err; od -c out | head -3; cat err
  >   $run 2>&1 | tr '\0' 0; echo
  > done
  0000000   a  \0 303 251       b  \n   n   o       n   e   w   l   i   n
  0000020   e
  0000021
  to standard error
  a0é to standard error
  b
  no newline
  0000000   a  \0 303 251       b  \n   n   o       n   e   w   l   i   n
  0000020   e
  0000021
  to standard error
  a0é to standard error
  b
  no newline

Each of these prints and then waits, with another process that never stops running, or with none. Its
output is a file, and each has to be there while the program still waits.

  $ cat > waits.mori <<'MORI'
  > import std/http.{Client, Response, Server}
  > actor Spinner {
  >   on spin() { for _ in 0..<1_000_000_000_000 {} }
  > }
  > actor Sleeper {
  >   on sleep(_ clock: Clock) { clock.sleep(for: 1h) }
  >   on answer() -> Int { 1 }
  > }
  > let kind = env.args[0]
  > if env.args.length() > 1 {
  >   let spinner = spawn Spinner()
  >   send spinner.spin()
  > }
  > let sleeper = spawn Sleeper()
  > match kind {
  >   "input" -> {
  >     env.stdio.write("prompt? ")
  >     let _ = stdin.read_line()
  >   }
  >   "clock" -> {
  >     print("sleeping")
  >     env.clock.sleep(for: 1h)
  >   }
  >   "socket" -> {
  >     let clock = env.clock
  >     let Ok(server) = Server.start(env.net, port: 0) { _ ->
  >       clock.sleep(for: 1h)
  >       Response.text("late")
  >     } else { panic("no server") }
  >     let client = Client.new(env.net)
  >     print("asking")
  >     let _ = client.get("http://localhost:#{server.port()}/", timeout: 1h)
  >   }
  >   "reply" -> {
  >     send sleeper.sleep(env.clock)
  >     env.clock.sleep(for: 50ms)
  >     print("calling")
  >     let _ = sleeper.answer() within 1h
  >   }
  >   _ -> panic("what?")
  > }
  > MORI
  $ mori build waits.mori
  $ mkfifo silent; exec 3<> silent
  $ shows() {
  >   out=$1; shift; rm -f "$out"
  >   "$@" < silent > "$out" 2>&1 &
  >   for _ in $(seq 400); do test -s "$out" && break; sleep 0.05; done
  >   kill -0 $! && kill $!; wait $! 2> /dev/null
  >   echo "$* -> $(cat "$out")"
  > }
  $ for kind in input clock socket reply; do
  >   shows $kind.run mori run waits.mori $kind
  >   shows $kind.built ./waits $kind
  > done 2> /dev/null
  mori run waits.mori input -> prompt? 
  ./waits input -> prompt? 
  mori run waits.mori clock -> sleeping
  ./waits clock -> sleeping
  mori run waits.mori socket -> asking
  ./waits socket -> asking
  mori run waits.mori reply -> calling
  ./waits reply -> calling
  $ for kind in input clock socket; do
  >   shows $kind.run mori run waits.mori $kind busy
  >   shows $kind.built ./waits $kind busy
  >   MORI_THREADS=1 shows $kind.built ./waits $kind busy
  > done 2> /dev/null
  mori run waits.mori input busy -> prompt? 
  ./waits input busy -> prompt? 
  ./waits input busy -> prompt? 
  mori run waits.mori clock busy -> sleeping
  ./waits clock busy -> sleeping
  ./waits clock busy -> sleeping
  mori run waits.mori socket busy -> asking
  ./waits socket busy -> asking
  ./waits socket busy -> asking

A pipe whose reader has gone ends the program at once, with SIGPIPE, as it ends any command. Opening a
socket makes writes to a closed one fail instead, and must not change this.

  $ cat > pipe.mori <<'MORI'
  > import std/http.{Client, Response, Server}
  > let kind = env.args[0]
  > if kind == "server" {
  >   let _ = Server.start(env.net, port: 0) { Response.text("hello") }
  > }
  > if kind == "client" {
  >   let _ = Client.new(env.net).get("http://localhost:1/")
  > }
  > for i in 0..<9_000_000_000_000 { print("line #{i}") }
  > MORI
  $ mori build pipe.mori
  $ ends() { (timeout 10 "$@" 2> err; echo $? > code) | head -1; cat err code; }
  $ for kind in neither server client; do
  >   ends mori run pipe.mori $kind
  >   ends ./pipe $kind
  > done
  line 0
  141
  line 0
  141
  line 0
  141
  line 0
  141
  line 0
  141
  line 0
  141

If the signal was already ignored when the program started, the program goes on, as with a full disk.

  $ cat > ignored.mori <<'MORI'
  > import std/http.{Response, Server}
  > let _ = Server.start(env.net, port: 0) { Response.text("hello") }
  > for i in 0..<100_000 { print("line #{i}") }
  > env.stdio.print_error("going on")
  > MORI
  $ mori build ignored.mori
  $ (trap '' PIPE; ends mori run ignored.mori; ends ./ignored)
  line 0
  going on
  error: cannot write to standard output: Broken pipe
  1
  line 0
  going on
  error: cannot write to standard output: Broken pipe
  1

Output that was closed fails too, and what is printed does not go to a file the program opens instead.

  $ cat > closed.mori <<'MORI'
  > print("small")
  > let wrote = env.fs.dir(".").write("mine.txt", text: "mine\n")
  > env.stdio.print_error("#{wrote}")
  > MORI
  $ mori build --check-leaks closed.mori
  $ for run in "mori run closed.mori" ./closed; do
  >   $run >&-; echo $?; cat mine.txt
  > done
  Ok(())
  error: cannot write to standard output: Bad file descriptor
  1
  mine
  Ok(())
  error: cannot write to standard output: Bad file descriptor
  1
  mine

The other commands say so as well.

  $ mori version >&-
  mori: cannot write to standard output: Bad file descriptor
  [1]
