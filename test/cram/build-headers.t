The headers of HTTP requests (D0169), interpreted and built: a server reads them, and a client sends
its own.

  $ both() {
  >   mori run "$1.mori" > run.txt 2>&1; echo "[$?]" >> run.txt
  >   mori build --check-leaks "$1.mori" || return 1
  >   for threads in 1 4; do
  >     MORI_THREADS=$threads ./"$1" > built.txt 2>&1; echo "[$?]" >> built.txt
  >     diff run.txt built.txt || return 1
  >   done
  >   cat run.txt
  > }

A service that asks for a token. A header's name is the same in any case, and a client's later header
takes the place of an earlier one by that name.

  $ cat > tokens.mori <<'MORI'
  > import std/http.{Client, Request, Response, Server}
  > 
  > fn answer(_ req: Request) -> Response {
  >   match req.header("Authorization") {
  >     Some("Bearer moss") -> Response.text("the notes")
  >     Some(_)             -> Response.text("wrong token", status: 403)
  >     None                -> Response.text("no token", status: 401)
  >   }
  > }
  > 
  > let Ok(server) = Server.start(env.net, port: 0, handler: answer) else { panic("no server") }
  > let url = "http://localhost:#{server.port()}/"
  > let plain = Client.new(env.net)
  > let wrong = plain.with_header("Authorization", "Bearer fern")
  > let right = wrong.with_header("authorization", "Bearer moss")
  > for client in [plain, wrong, right, plain] {
  >   match client.get(url) {
  >     Ok(r)  -> print("#{r.status} #{r.body_text()}")
  >     Err(e) -> print("#{e}")
  >   }
  > }
  > server.stop()
  > MORI
  $ both tokens
  401 Unauthorized no token
  403 Forbidden wrong token
  200 OK the notes
  401 Unauthorized no token
  [0]

What a request carries: the client's own framing cannot be replaced, `post` keeps a `Content-Type`
that the program chose, and a header that would add a line is refused before anything is sent.

  $ cat > carried.mori <<'MORI'
  > import std/http
  > import std/http.{Client, Request, Response, Server}
  > 
  > fn seen(_ req: Request) -> Response {
  >   let lines = req.headers.filter { (k, _) -> k != "Host" }.map { (k, v) -> "#{k}=#{v}" }
  >   let host = (req.header("host") ?? "").starts_with("localhost:")
  >   Response.text("#{req.method} #{lines.join(", ")} | #{host} | #{req.body_text()}")
  > }
  > 
  > let Ok(server) = Server.start(env.net, port: 0, handler: seen) else { panic("no server") }
  > let url = "http://localhost:#{server.port()}/"
  > let client = Client.new(env.net)
  > 
  > fn say(_ r: Result[Response, http.Error]) -> String {
  >   match r {
  >     Ok(r)  -> r.body_text()
  >     Err(e) -> "failed: #{e}"
  >   }
  > }
  > 
  > print(say(client.get(url)))
  > print(say(client.with_header("X-Tree", "né").with_header("X-Empty", "").get(url, timeout: 5s)))
  > print(say(client.post(url, json: %{ "tree" => "né \"oak\"" })))
  > print(say(client.post(url, body: "oak")))
  > print(say(client.with_header("content-type", "text/csv").post(url, body: "a,b")))
  > let framed = client.with_header("Host", "example.org").with_header("Content-Length", "0")
  > print(say(framed.with_header("Transfer-Encoding", "chunked").post(url, body: "oak")))
  > print(say(client.with_header("X-A", "1\r\nX-B: 2").get(url)))
  > print(say(client.with_header("X A", "1").get(url)))
  > print(say(client.with_header("", "1").post(url, body: "oak")))
  > server.stop()
  > MORI
  $ both carried
  Get Content-Length=0, Connection=close | true | 
  Get X-Tree=né, X-Empty=, Content-Length=0, Connection=close | true | 
  Post Content-Type=application/json, Content-Length=22, Connection=close | true | {"tree":"né \"oak\""}
  Post Content-Type=text/plain; charset=utf-8, Content-Length=3, Connection=close | true | oak
  Post content-type=text/csv, Content-Length=3, Connection=close | true | a,b
  Post Content-Type=text/plain; charset=utf-8, Content-Length=3, Connection=close | true | oak
  failed: a request cannot have a control character in its X-A header
  failed: a request cannot have a header whose name is not an HTTP token
  failed: a request cannot have a header whose name is not an HTTP token
  [0]

Headers from another client arrive as they were sent, in order, with repeats, and trimmed.

  $ cat > raw.mori <<'MORI'
  > import std/http.{Response, Server}
  > let Ok(server) = Server.start(env.net, port: 0) { req ->
  >   Response.text("#{req.headers} #{req.header("x-a")}")
  > } else { panic("no server") }
  > let _ = env.fs.dir(".").write(env.args[0], text: "#{server.port()}\n")
  > env.clock.sleep(for: 2m)
  > MORI
  $ mori build raw.mori
  $ cat > send.py <<'PY'
  > import os, socket, subprocess, time
  > for name, command in ("run", ["mori", "run", "raw.mori"]), ("built", ["./raw"]):
  >     server = subprocess.Popen(command + [name])
  >     try:
  >         port = ""
  >         while not port.endswith("\n"):
  >             time.sleep(0.05)
  >             port = open(name).read() if os.path.exists(name) else ""
  >         for head in b"X-A:  1 \r\nx-a: 2\r\nCookie: a=b; c=d\r\nX-Empty:\r\n", b"":
  >             s = socket.create_connection(("127.0.0.1", int(port)), timeout=30)
  >             s.sendall(b"GET / HTTP/1.1\r\n" + head + b"\r\n")
  >             answer = b""
  >             while chunk := s.recv(65536):
  >                 answer += chunk
  >             print(name, answer.split(b"\r\n\r\n")[1].decode(), flush=True)
  >     finally:
  >         server.kill()
  >         server.wait()
  > PY
  $ python3 send.py
  run [("X-A", "1"), ("x-a", "2"), ("Cookie", "a=b; c=d"), ("X-Empty", "")] Some("1")
  run [] None
  built [("X-A", "1"), ("x-a", "2"), ("Cookie", "a=b; c=d"), ("X-Empty", "")] Some("1")
  built [] None
