A `String` always holds UTF-8 (D0170). Each way that text comes into a program is given bytes that are
not, interpreted and built.

  $ both() {
  >   name=$1
  >   mori build --check-leaks "$name.mori" || return 1
  >   for threads in 1 4; do
  >     mori run "$name.mori" "$(printf 'a\377b')" < input > run.txt 2>&1
  >     MORI_THREADS=$threads ./"$name" "$(printf 'a\377b')" < input > built.txt 2>&1
  >     diff run.txt built.txt || return 1
  >   done
  >   iconv -f UTF-8 -t UTF-8 run.txt
  > }

One U+FFFD stands for each start of a character that breaks off, and for each byte that starts none:
an overlong form, a surrogate, a character past the last one, and one that the end cuts short.

  $ : > input
  $ cat > replacing.mori <<'MORI'
  > let cases = [
  >   <<>>, <<0x61>>, <<0xC3, 0xA9>>, <<0xF0, 0x9F, 0x8C, 0xB2>>, <<0xEF, 0xBF, 0xBD>>,
  >   <<0x61, 0xFF, 0x62>>, <<0x80, 0x80>>, <<0xC3>>, <<0xC3, 0x28>>, <<0xC0, 0xAF>>,
  >   <<0xE0, 0x80, 0xAF>>, <<0xED, 0xA0, 0x80>>, <<0xF4, 0x90, 0x80, 0x80>>, <<0xF5, 0x80>>,
  >   <<0xE2, 0x82>>, <<0xE2, 0x82, 0x41>>, <<0xF0, 0x9F, 0x8C>>, <<0xF0, 0x9F, 0x8C, 0xF0, 0x9F>>,
  >   <<0xE2, 0x82, 0xAC, 0xE2>>,
  > ]
  > for bytes in cases {
  >   let text = String.from_utf8(replacing: bytes)
  >   let same = String.from_utf8(bytes) == Some(text)
  >   print("#{bytes.to_hex()}: #{text} #{text.to_utf8().to_hex()} #{same}")
  > }
  > MORI
  $ both replacing
  :   true
  61: a 61 true
  c3a9: é c3a9 true
  f09f8cb2: 🌲 f09f8cb2 true
  efbfbd: � efbfbd true
  61ff62: a�b 61efbfbd62 false
  8080: �� efbfbdefbfbd false
  c3: � efbfbd false
  c328: �( efbfbd28 false
  c0af: �� efbfbdefbfbd false
  e080af: ��� efbfbdefbfbdefbfbd false
  eda080: ��� efbfbdefbfbdefbfbd false
  f4908080: ���� efbfbdefbfbdefbfbdefbfbd false
  f580: �� efbfbdefbfbd false
  e282: � efbfbd false
  e28241: �A efbfbd41 false
  f09f8c: � efbfbd false
  f09f8cf09f: �� efbfbdefbfbd false
  e282ace2: €� e282acefbfbd false

Standard input, an argument and an environment variable.

  $ printf 'oak\nb\377d\n\303\251\342\202' > input
  $ export TREE="$(printf 'f\303r')"
  $ cat > entering.mori <<'MORI'
  > print("#{env.args.map { (it, it.length()) }}")
  > print("#{env.vars.get("TREE").map { it.to_utf8().to_hex() }}")
  > let all = env.stdio.read_all()
  > print("#{all.lines()}")
  > print(all.to_utf8().to_hex())
  > MORI
  $ both entering
  [("a�b", 3)]
  Some("66efbfbd72")
  ["oak", "b�d", "é�"]
  6f616b0a62efbfbd640ac3a9efbfbd

A file that is not text is an error, so it is never written back damaged.

  $ mkdir -p data && printf 'b\377d' > data/bad.txt && printf 'caf\303\251' > data/good.txt && : > data/empty.txt
  $ cat > files.mori <<'MORI'
  > let dir = env.fs.dir("data")
  > for name in ["bad.txt", "good.txt", "empty.txt"] {
  >   print("#{dir.read(name)}")
  > }
  > MORI
  $ both files
  Err(could not use bad.txt: it is not UTF-8 text)
  Ok("café")
  Ok("")

JSON can name half of a character with an escape, and an error's message quotes a number of bytes that
can end inside one.

  $ cat > halves.mori <<'MORI'
  > import std/json
  > 
  > type Tree = { name: String } derive(FromJson)
  > 
  > let documents = [
  >   "\"\\ud83c\\udf32\"", "\"a\\udc00\"", "\"a\\ud800\"", "[{\"k\\udc01\": \"\\udc02\"}]",
  >   "[\"\\udc00\", \"\\q\"]", "{\"name\": \"\\uDC0a\"}", "{\"name\": \"\\udc00\"} x",
  >   "x森森森森森森森森森森森森",
  > ]
  > for document in documents {
  >   print("#{json.parse(document)}")
  >   print("#{json.decode[Tree](document).map { it.name }}")
  > }
  > MORI
  $ both halves
  Ok(String("🌲"))
  Err(expected an object, found a string)
  Err(\udc00 is half of a character, without its other half)
  Err(\udc00 is half of a character, without its other half)
  Err(Line 1, bytes 8-9:
  Missing escape sequence representing low surrogate for code point beyond U+FFFF '"')
  Err(Line 1, bytes 8-9:
  Missing escape sequence representing low surrogate for code point beyond U+FFFF '"')
  Err(\udc01 is half of a character, without its other half)
  Err(\udc01 is half of a character, without its other half)
  Err(Line 1, bytes 13-16:
  Invalid escape sequence 'q"]')
  Err(Line 1, bytes 13-16:
  Invalid escape sequence 'q"]')
  Err(\udc0a is half of a character, without its other half)
  Err(\udc0a is half of a character, without its other half)
  Err(Line 1, bytes 19-20:
  Junk after end of JSON value: 'x')
  Err(Line 1, bytes 19-20:
  Junk after end of JSON value: 'x')
  Err(Line 1, bytes 0-34:
  Invalid token 'x森森森森森森森森森森�')
  Err(Line 1, bytes 0-34:
  Invalid token 'x森森森森森森森森森森�')

HTTP bodies are bytes, and go both ways unchanged. A header's bad parts are replaced, and a request for a
path that is not UTF-8 never reaches the handler.

  $ cat > web.mori <<'MORI'
  > import std/http
  > import std/http.{Client, Request, Response, Server, Status}
  > 
  > fn echo(_ req: Request) -> Response {
  >   let kind = req.header("content-type") ?? "none"
  >   let headers = [("X-Seen", kind)]
  >   Response { status: Status { code: 200 }, headers, body: req.body }
  > }
  > 
  > let Ok(server) = Server.start(env.net, port: 0, handler: echo) else { panic("no server") }
  > let url = "http://localhost:#{server.port()}/"
  > let client = Client.new(env.net)
  > fn show(_ result: Result[Response, http.Error]) -> String {
  >   match result {
  >     Ok(r)  -> "#{r.header("x-seen")} #{r.body.to_hex()} #{[r.body_text()]}"
  >     Err(e) -> "failed: #{e}"
  >   }
  > }
  > print(show(client.post(url, bytes: <<0x89, 0x50, 0x00, 0xFF>>)))
  > print(show(client.with_header("Content-Type", "image/png").post(url, bytes: <<0x89, 0x50>>)))
  > print(show(client.post(url, body: "é")))
  > print(show(client.post(url, json: %{ "a" => "é" })))
  > server.stop()
  > MORI
  $ both web
  Some("application/octet-stream") 895000ff ["�P\u{0}�"]
  Some("image/png") 8950 ["�P"]
  Some("text/plain; charset=utf-8") c3a9 ["é"]
  Some("application/json") 7b2261223a22c3a9227d ["{\"a\":\"é\"}"]

  $ cat > raw.mori <<'MORI'
  > import std/http.{Request, Response, Server}
  > 
  > fn answer(_ req: Request) -> Response {
  >   Response.text("#{req.path} #{req.header("x-name")}")
  > }
  > 
  > let Ok(server) = Server.start(env.net, port: 0, handler: answer) else { panic("no server") }
  > let Ok(_) = env.fs.dir(".").write(env.args[0], text: "#{server.port()}\n") else { panic("no file") }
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
  >             assert server.poll() is None, "the server ended"
  >             time.sleep(0.05)
  >             port = open(name).read() if os.path.exists(name) else ""
  >         for path in b"/caf\xe9", b"/caf\xc3\xa9":
  >             s = socket.create_connection(("127.0.0.1", int(port)), timeout=30)
  >             s.sendall(b"GET " + path + b" HTTP/1.1\r\nX-Name: Andr\xe9\r\n\r\n")
  >             answer = b""
  >             while chunk := s.recv(65536):
  >                 answer += chunk
  >             head, body = answer.split(b"\r\n\r\n")
  >             print(name, head.split(b"\r\n")[0].decode(), "|", body.decode("utf-8"), flush=True)
  >     finally:
  >         server.kill()
  >         server.wait()
  > PY
  $ PYTHONIOENCODING=utf-8 python3 send.py
  run HTTP/1.1 400 Bad Request | Bad Request
  run HTTP/1.1 200 OK | /café Some("Andr�")
  built HTTP/1.1 400 Bad Request | Bad Request
  built HTTP/1.1 200 OK | /café Some("Andr�")
