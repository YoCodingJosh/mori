A link can end a request's process in the middle of its handler. The connection closes, the server no
longer counts it, and its client gets 500, as when the handler crashes (D0163).

  $ cat > linked.mori <<'MORI'
  > import std/http.{Client, Request, Response, Server}
  > 
  > actor Worker {
  >   on work() -> Int {
  >     panic("worker broke")
  >   }
  > }
  > 
  > fn route(_ req: Request) -> Response {
  >   return Response.text("ok") if req.path != "/link"
  >   let worker = spawn Worker()
  >   link(worker)
  >   let _ = try worker.work()
  >   Response.text("not reached")
  > }
  > 
  > let Ok(server) = Server.start(env.net, port: 0) { req -> route(req) } else { panic("no server") }
  > let client = Client.new(env.net)
  > fn ask(_ client: Client, port: Int, path: String) -> String {
  >   match client.get("http://localhost:#{port}/#{path}", timeout: 5s) {
  >     Ok(r)  -> "#{r.status}, #{r.body_text()}"
  >     Err(e) -> "failed: #{e}"
  >   }
  > }
  > let answers = (0..<250).map { _ -> ask(client, port: server.port(), path: "link") }
  > print("#{answers.group_by { it }.entries().map { (answer, same) -> (answer, same.length()) }}")
  > print(ask(client, port: server.port(), path: "plain"))
  > server.stop()
  > MORI

There are more of them than either tier holds connections: 192 when interpreted, and three quarters of
the descriptors it may have when built. The first one's reports say what happened.

  $ mori run linked.mori 2> run.err
  [("500 Internal Server Error, Internal Server Error", 250)]
  200 OK, ok
  $ head -6 run.err
  crash in Worker#3 handling work(): worker broke
    at linked.mori:5:5 in Worker.work()
  crash handling GET /link: linked to Worker#3, which crashed: worker broke
    at linked.mori:12:3
  crash in Worker#5 handling work(): worker broke
    at linked.mori:5:5 in Worker.work()
  $ grep -c '^crash handling GET /link' run.err
  250
  $ mori build --check-leaks linked.mori
  $ for threads in 1 4; do
  >   (ulimit -n 100; MORI_THREADS=$threads ./linked 2> built.err)
  >   head -6 built.err
  >   grep -c '^crash handling GET /link' built.err
  > done
  [("500 Internal Server Error, Internal Server Error", 250)]
  200 OK, ok
  crash in Worker#3 handling work(): worker broke
    at linked.mori:5:5 in Worker.work()
  crash handling GET /link: linked to Worker#3, which crashed: worker broke
    at linked.mori:12:3
  crash in Worker#5 handling work(): worker broke
    at linked.mori:5:5 in Worker.work()
  250
  [("500 Internal Server Error, Internal Server Error", 250)]
  200 OK, ok
  crash in Worker#3 handling work(): worker broke
    at linked.mori:5:5 in Worker.work()
  crash handling GET /link: linked to Worker#3, which crashed: worker broke
    at linked.mori:12:3
  crash in Worker#5 handling work(): worker broke
    at linked.mori:5:5 in Worker.work()
  250

A request that has been answered has finished, so what its handler linked to goes on (D0178). One that
crashed, or that a link ended, takes it along, as an actor does (D0084). A supervisor that restarts one actor beside another ends whatever is linked to it with `stopped`, which is
no crash, so nothing is reported, but the client has no answer other than 500.

  $ cat > ends.mori <<'MORI'
  > import std/http.{Client, Request, Response, Server}
  > import std/supervisor.{OneForAll, Supervisor}
  > 
  > actor Worker {
  >   on work() -> Int { 1 }
  > }
  > 
  > actor Keeper {
  >   state last: Ref[Worker]? = None
  >   on keep(worker: Ref[Worker]) { last = Some(worker) }
  >   on ask() -> String {
  >     match last {
  >       Some(worker) -> {
  >         let answer = try worker.work()
  >         "#{answer}"
  >       }
  >       None         -> "no worker"
  >     }
  >   }
  > }
  > 
  > actor Child {
  >   on break_down() {
  >     panic("child broke")
  >   }
  >   on ping() {}
  > }
  > 
  > let keeper = spawn Keeper()
  > let first = spawn Child()
  > let second = spawn Child()
  > let _ = Supervisor.start(strategy: OneForAll, children: [first, second])
  > let clock = env.clock
  > let Ok(server) = Server.start(env.net, port: 0) { req ->
  >   if req.path == "/sibling" {
  >     link(second)
  >     send first.break_down()
  >     clock.sleep(for: 1m)
  >   } else {
  >     let worker = spawn Worker()
  >     link(worker)
  >     keeper.keep(worker)
  >     if req.path == "/crash" { panic("handler broke") }
  >   }
  >   Response.text("ok")
  > } else { panic("no server") }
  > let client = Client.new(env.net)
  > for path in ["ok", "crash", "sibling"] {
  >   let answer = client.get("http://localhost:#{server.port()}/#{path}", timeout: 5s)
  >   env.clock.sleep(for: 50ms)
  >   print("#{path}: #{answer.map { it.status }}, then its worker: #{keeper.ask()}")
  > }
  > server.stop()
  > MORI
  $ mori run ends.mori 2> run.err; sort run.err
  ok: Ok(200 OK), then its worker: Ok(1)
  crash: Ok(500 Internal Server Error), then its worker: Err(stopped)
  sibling: Ok(500 Internal Server Error), then its worker: Err(stopped)
    at ends.mori:24:5 in Child.break_down()
    at ends.mori:41:5
    at ends.mori:43:31 in a block
  crash handling GET /crash: handler broke
  crash in Child#2 handling break_down(): child broke
  crash in Worker#9: linked to request#8, which crashed: handler broke
  $ mori build --check-leaks ends.mori
  $ for threads in 1 4; do
  >   MORI_THREADS=$threads ./ends 2> built.err
  >   sort built.err
  > done
  ok: Ok(200 OK), then its worker: Ok(1)
  crash: Ok(500 Internal Server Error), then its worker: Err(stopped)
  sibling: Ok(500 Internal Server Error), then its worker: Err(stopped)
    at ends.mori:24:5 in Child.break_down()
    at ends.mori:41:5
    at ends.mori:43:31 in a block
  crash handling GET /crash: handler broke
  crash in Child#2 handling break_down(): child broke
  crash in Worker#9: linked to request#8, which crashed: handler broke
  ok: Ok(200 OK), then its worker: Ok(1)
  crash: Ok(500 Internal Server Error), then its worker: Err(stopped)
  sibling: Ok(500 Internal Server Error), then its worker: Err(stopped)
    at ends.mori:24:5 in Child.break_down()
    at ends.mori:41:5
    at ends.mori:43:31 in a block
  crash handling GET /crash: handler broke
  crash in Child#2 handling break_down(): child broke
  crash in Worker#9: linked to request#8, which crashed: handler broke

So a handler can link to an actor that every request shares.
  $ cat > shared.mori <<'MORI'
  > import std/http.{Client, Response, Server}
  > 
  > actor Store {
  >   state reads: Int = 0
  >   on read() -> Int {
  >     reads += 1
  >     reads
  >   }
  > }
  > 
  > let store = spawn Store()
  > let Ok(server) = Server.start(env.net, port: 0) { _ ->
  >   link(store)
  >   Response.text("read #{store.read()}")
  > } else { panic("no server") }
  > let client = Client.new(env.net)
  > for i in 1..=2 {
  >   let answer = client.get("http://localhost:#{server.port()}/").map { "#{it.status}, #{it.body_text()}" }
  >   print("request #{i}: #{answer}")
  > }
  > print("store: #{try store.read()}")
  > server.stop()
  > MORI
  $ mori run shared.mori
  request 1: Ok("200 OK, read 1")
  request 2: Ok("200 OK, read 2")
  store: Ok(3)
  $ mori build --check-leaks shared.mori
  $ for threads in 1 4; do MORI_THREADS=$threads ./shared; done
  request 1: Ok("200 OK, read 1")
  request 2: Ok("200 OK, read 2")
  store: Ok(3)
  request 1: Ok("200 OK, read 1")
  request 2: Ok("200 OK, read 2")
  store: Ok(3)
