std/http, built as run (M18). A built program's sockets wait in the system's poller (epoll or
kqueue), so a process waiting on one parks and the others run, as in `mori run` (D0092).
Each request runs in a job of its own, with a copy of the handler in its heap. Built and
run, each program prints the same, standard error and exit status included, with leak
checks on. url-shortener and http-retry use both ends (build-corpus.t).

The interpreter runs one process at a time, and a built program run with `MORI_THREADS=1`
does too, in the same order, so the two print the same. Each case runs again on four
threads (D0111), and prints the same there, but for some whose output
depends on which of two processes that are ready at once runs first, so `ordered` runs
them on one thread only.

  $ both() {
  >   mori run "$1.mori" > run.txt 2>&1; echo "[$?]" >> run.txt
  >   mori build --check-leaks "$1.mori" || return 1
  >   MORI_THREADS=1 ./"$1" > built.txt 2>&1; echo "[$?]" >> built.txt
  >   diff run.txt built.txt || return 1
  >   if [ -z "$one" ]; then
  >     MORI_THREADS=4 ./"$1" > threads.txt 2>&1; echo "[$?]" >> threads.txt
  >     diff built.txt threads.txt || return 1
  >   fi
  >   cat built.txt
  > }
  $ one=
  $ ordered() {
  >   one=1; both "$1"; s=$?; one=; return $s
  > }

Statuses, errors and the response builders, and a `derive(IntoResponse)`'s answers.

  $ cat > values.mori <<'MORI'
  > import std/http.{Response, Status, TimedOut, NotAllowed, Failed}
  > import std/json
  > type Problem =
  >   | Missing
  >   | TooLong(Int, limit: Int)
  >   | Named(String)
  >   derive(IntoResponse)
  > type Rejection = { field: String, reason: String } derive(IntoResponse)
  > // A parameter needs only `Show`, which the answer shows it with.
  > type Twice[T] =
  >   | Twice(T, T)
  >   derive(IntoResponse)
  > for code in [200, 201, 302, 404, 418, 503] {
  >   print("#{Status { code }}")
  > }
  > print("#{TimedOut(250ms)}")
  > print("#{NotAllowed("example.com")}")
  > print("#{Failed("could not connect to localhost:9: connection refused")}")
  > let made = Response.created(json: %{ "code" => "abc" })
  > print("#{made.status} #{made.header("content-type") ?? "none"} #{made.body_text()}")
  > let moved = Response.redirect(~u"https://example.com/forest")
  > print(
  >   "#{moved.status} to #{moved.header("LOCATION") ?? "nowhere"}, body #{json.encode(moved.body_text())}",
  > )
  > print("#{Response.not_found()}")
  > print("#{Response.text("hello", status: 503).status}")
  > let answers: List[Result[Response, Problem]] = [
  >   Ok(Response.text("fine")),
  >   Err(Missing),
  >   Err(TooLong(12, limit: 10)),
  >   Err(Named("plain text, unquoted")),
  > ]
  > for answer in answers {
  >   let r = Response.from_result(answer)
  >   print("#{r.status}: #{r.body_text()}")
  > }
  > let rejected: Result[Response, Rejection] = Err(Rejection { field: "url", reason: "has no scheme" })
  > print(Response.from_result(rejected).body_text())
  > let twice: Result[Response, Twice[Int]] = Err(Twice(1, 2))
  > print(Response.from_result(twice).body_text())
  > MORI
  $ both values
  200 OK
  201 Created
  302 Found
  404 Not Found
  418
  503 Service Unavailable
  timed out after 250ms
  not allowed: example.com
  could not connect to localhost:9: connection refused
  201 Created application/json {"code":"abc"}
  302 Found to https://example.com/forest, body ""
  Response { status: 404 Not Found, headers: [("Content-Type", "text/plain; charset=utf-8")], body: <<78, 111, 116, 32, 70, 111, 117, 110, 100>> }
  503 Service Unavailable
  200 OK: fine
  400 Bad Request: Missing
  400 Bad Request: TooLong: 12, limit: 10
  400 Bad Request: Named: plain text, unquoted
  Rejection: field: url, reason: has no scheme
  Twice: 1, 2
  [0]

A status outside 100 to 599 cannot go on the wire, so building one crashes.

  $ printf 'import std/http.{Response}\nlet r = Response.text("x", status: 99)\n' > bad.mori
  $ both bad
  crash: 99 is not an HTTP status: statuses run from 100 to 599
    at bad.mori:2:9
  [101]

A server and a client in one program. A handler that crashes, or answers with a status HTTP
cannot send, ends only its request's job, whose report goes to standard error, and the
client gets 500. A timeout covers the whole exchange.

  $ cat > serve.mori <<'MORI'
  > import std/http
  > import std/http.{Client, Request, Response, Server, Status, Get, Post, Other}
  > // Echoes each request, except that /crash crashes, /odd answers with a status HTTP cannot
  > // send, and /slow answers after a while.
  > fn route(req: Request, clock: Clock) -> Response {
  >   match req.path {
  >     "/crash" -> {
  >       let empty: List[Int] = []
  >       Response.text("never #{empty[0]}")
  >     }
  >     "/odd"  -> Response { status: Status { code: 42 }, headers: [], body: <<>> }
  >     "/slow" -> {
  >       clock.sleep(for: 300ms)
  >       Response.text("slow")
  >     }
  >     _ -> {
  >       let verb = match req.method {
  >         Get         -> "GET"
  >         Post        -> "POST"
  >         Other(name) -> "other #{name}"
  >         _           -> "another"
  >       }
  >       Response.text("#{verb} #{req.path} with [#{req.body_text()}]")
  >     }
  >   }
  > }
  > let clock = env.clock
  > let Ok(server) = Server.start(env.net, port: 0) { req -> route(req, clock) } else {
  >   panic("no server")
  > }
  > let port = server.port()
  > let base = "http://localhost:#{port}"
  > let client = Client.new(env.net)
  > fn show(result: Result[Response, http.Error], port: Int) -> String {
  >   match result {
  >     Ok(r)  -> "#{r.status}: #{r.body_text()}"
  >     Err(e) -> "error: #{e}".replace("#{port}", with: "PORT")
  >   }
  > }
  > print(show(client.get("#{base}/trees?kind=pine"), port))
  > print(show(client.post("#{base}/links", body: "forest"), port))
  > print(
  >   show(
  >     client.post("#{base}/links", json: %{
  >       "url" => "https://example.com",
  >       "note" => "a \"quote\"",
  >     }),
  >     port,
  >   ),
  > )
  > print(show(client.get("#{base}/crash"), port))
  > print(show(client.get("#{base}/odd"), port))
  > print(show(client.get("#{base}/after"), port))
  > print(show(client.get("#{base}/slow", timeout: 100ms), port))
  > print(show(client.get("#{base}/slow", timeout: 2s), port))
  > print(show(client.get("HTTP://LOCALHOST:#{port}/shouting"), port))
  > let narrow = Client.new(env.net.only(hosts: ["Example.org"]))
  > print(show(narrow.get("#{base}/trees"), port))
  > let narrower = Client.new(
  >   env.net.only(hosts: ["example.org"]).only(hosts: ["localhost", "example.org"]),
  > )
  > print(show(narrower.get("#{base}/trees"), port))
  > print(show(client.get("ftp://localhost/x"), port))
  > print(show(client.get("https://localhost/x"), port))
  > print(show(client.get("http://user@localhost/x"), port))
  > let nothing = { _ -> Response.not_found() }
  > for (net, wanted) in [
  >   (env.net.only(hosts: ["example.org"]), 0),
  >   (env.net, 70000),
  >   (env.net, port),
  > ] {
  >   match Server.start(net, port: wanted, handler: nothing) {
  >     Ok(_)  -> print("served on #{wanted}")
  >     Err(e) -> print("error: #{e}".replace("#{port}", with: "PORT"))
  >   }
  > }
  > server.stop()
  > server.stop()
  > print(show(client.get("#{base}/trees"), port))
  > MORI
  $ both serve
  200 OK: GET /trees?kind=pine with []
  200 OK: POST /links with [forest]
  200 OK: POST /links with [{"url":"https://example.com","note":"a \"quote\""}]
  crash handling GET /crash: index 0 is out of bounds for a list of length 0
    at serve.mori:9:30 in route(_:clock:)
    at serve.mori:28:58 in a block
  500 Internal Server Error: Internal Server Error
  crash handling GET /odd: the handler's answer has status 42, but statuses run from 100 to 599
  500 Internal Server Error: Internal Server Error
  200 OK: GET /after with []
  error: timed out after 100ms
  200 OK: slow
  200 OK: GET /shouting with []
  error: not allowed: localhost
  error: not allowed: localhost
  error: `ftp://localhost/x` is not an http URL
  error: `https://localhost/x` needs TLS, which std/http does not have yet
  error: `http://user@localhost/x` has a user name, which std/http does not send
  error: not allowed: localhost
  error: 70000 is not a port: ports run from 0 to 65535
  error: could not listen on port PORT: address already in use
  error: could not connect to localhost:PORT: connection refused
  [0]

Text that would add a line to a message is refused (D0162). A URL with a space or a control
character fails before anything is sent, and an answer with one in a header, or with a name
that HTTP does not allow, is reported and becomes a 500. A tab may be in a value.

  $ cat > lines.mori <<'MORI'
  > import std/http.{Client, Response, Server, Status}
  > let names = %{
  >   "/name-cr" => "X\rY",
  >   "/name-lf" => "X\nY",
  >   "/name-nul" => "X\u{0}Y",
  >   "/name-space" => "X Y",
  >   "/name-colon" => "X: Y",
  >   "/name-empty" => "",
  >   "/name-letter" => "Forêt",
  > }
  > let values = %{
  >   "/value-cr" => "a\rb",
  >   "/value-lf" => "a\nb",
  >   "/value-nul" => "a\u{0}b",
  >   "/value-del" => "a\u{7f}b",
  >   "/value-lines" => "ada\r\nSet-Cookie: admin=1\r\n\r\n<b>not the body</b>",
  >   "/value-tab" => "a\tb",
  >   "/value-letter" => "forêt",
  > }
  > let Ok(server) = Server.start(env.net, port: 0) { req ->
  >   let header = (names.get(req.path) ?? "X-User", values.get(req.path) ?? "ada")
  >   Response { status: Status { code: 200 }, headers: [header], body: "hi".to_utf8() }
  > } else { panic("no server") }
  > let client = Client.new(env.net)
  > let base = "http://localhost:#{server.port()}"
  > for path in names.keys() {
  >   print("#{client.get("#{base}#{path}").map { (it.status, it.header("set-cookie"), it.body_text()) }}")
  > }
  > for path in values.keys() {
  >   print("#{client.get("#{base}#{path}").map { (it.status, it.header("x-user"), it.body_text()) }}")
  > }
  > for end in ["\r", "\n", "\u{0}", " ", "\t", "\u{7f}", "7 HTTP/1.1\r\nHost: x\r\n\r\nDELETE /7"] {
  >   print("#{client.get("#{base}/items/#{end}")} #{client.post("#{base}/#{end}", body: "x")}")
  > }
  > print("#{client.get("http://local\nhost/")} #{client.get("#{base}/#a b")}")
  > print("#{client.get("#{base}/forêt").map { it.body_text() }}")
  > MORI
  $ both lines
  crash handling GET /name-cr: the handler's answer has a header whose name is not an HTTP token
  Ok((500 Internal Server Error, None, "Internal Server Error"))
  crash handling GET /name-lf: the handler's answer has a header whose name is not an HTTP token
  Ok((500 Internal Server Error, None, "Internal Server Error"))
  crash handling GET /name-nul: the handler's answer has a header whose name is not an HTTP token
  Ok((500 Internal Server Error, None, "Internal Server Error"))
  crash handling GET /name-space: the handler's answer has a header whose name is not an HTTP token
  Ok((500 Internal Server Error, None, "Internal Server Error"))
  crash handling GET /name-colon: the handler's answer has a header whose name is not an HTTP token
  Ok((500 Internal Server Error, None, "Internal Server Error"))
  crash handling GET /name-empty: the handler's answer has a header whose name is not an HTTP token
  Ok((500 Internal Server Error, None, "Internal Server Error"))
  crash handling GET /name-letter: the handler's answer has a header whose name is not an HTTP token
  Ok((500 Internal Server Error, None, "Internal Server Error"))
  crash handling GET /value-cr: the handler's answer has a control character in its X-User header
  Ok((500 Internal Server Error, None, "Internal Server Error"))
  crash handling GET /value-lf: the handler's answer has a control character in its X-User header
  Ok((500 Internal Server Error, None, "Internal Server Error"))
  crash handling GET /value-nul: the handler's answer has a control character in its X-User header
  Ok((500 Internal Server Error, None, "Internal Server Error"))
  crash handling GET /value-del: the handler's answer has a control character in its X-User header
  Ok((500 Internal Server Error, None, "Internal Server Error"))
  crash handling GET /value-lines: the handler's answer has a control character in its X-User header
  Ok((500 Internal Server Error, None, "Internal Server Error"))
  Ok((200 OK, Some("a\tb"), "hi"))
  Ok((200 OK, Some("forêt"), "hi"))
  Err(a URL cannot have a space or a control character) Err(a URL cannot have a space or a control character)
  Err(a URL cannot have a space or a control character) Err(a URL cannot have a space or a control character)
  Err(a URL cannot have a space or a control character) Err(a URL cannot have a space or a control character)
  Err(a URL cannot have a space or a control character) Err(a URL cannot have a space or a control character)
  Err(a URL cannot have a space or a control character) Err(a URL cannot have a space or a control character)
  Err(a URL cannot have a space or a control character) Err(a URL cannot have a space or a control character)
  Err(a URL cannot have a space or a control character) Err(a URL cannot have a space or a control character)
  Err(a URL cannot have a space or a control character) Err(a URL cannot have a space or a control character)
  Ok("hi")
  [0]

An actor's request waits on the server while the main process's is answered.

  $ cat > together.mori <<'MORI'
  > import std/http.{Client, Response, Server}
  > actor Fetcher(client: Client) {
  >   on fetch(url: String) -> String {
  >     match client.get(url) {
  >       Ok(r)  -> r.body_text()
  >       Err(e) -> "#{e}"
  >     }
  >   }
  > }
  > let clock = env.clock
  > let Ok(server) = Server.start(env.net, port: 0) { req ->
  >   if req.path == "/slow" { clock.sleep(for: 200ms) }
  >   Response.text("answered #{req.path}")
  > } else { panic("no server") }
  > let base = "http://localhost:#{server.port()}"
  > let client = Client.new(env.net)
  > let fetcher = spawn Fetcher(client)
  > let slow = async fetcher.fetch("#{base}/slow")
  > match client.get("#{base}/fast") {
  >   Ok(r)  -> print(r.body_text())
  >   Err(e) -> print("#{e}")
  > }
  > print(slow.await())
  > MORI
  $ both together
  answered /fast
  answered /slow
  [0]

`Server.listen` serves until the program ends, and says why it cannot start.

  $ cat > listen.mori <<'MORI'
  > import std/http
  > import std/http.{Client, Response, Server}
  > actor Listener {
  >   on serve(net: Net, port: Int) -> Result[(), http.Error] {
  >     Server.listen(net, port: port) { _ -> Response.text("listening") }
  >   }
  > }
  > print("#{Server.listen(env.net, port: -1) { _ -> Response.not_found() }}")
  > print("#{Server.listen(env.net.only(hosts: []), port: 0) { _ -> Response.not_found() }}")
  > // A port that was free a moment ago, for `listen`, which does not say which port it took.
  > let Ok(probe) = Server.start(env.net, port: 0) { _ -> Response.not_found() } else {
  >   panic("no server")
  > }
  > let port = probe.port()
  > probe.stop()
  > send spawn Listener().serve(env.net, port)
  > env.clock.sleep(for: 10ms)
  > match Client.new(env.net).get("http://localhost:#{port}/") {
  >   Ok(r)  -> print("#{r.status}: #{r.body_text()}")
  >   Err(e) -> print("#{e}")
  > }
  > MORI
  $ both listen
  Err(-1 is not a port: ports run from 0 to 65535)
  Err(not allowed: localhost)
  200 OK: listening
  [0]
