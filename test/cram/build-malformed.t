A server refuses a request that breaks HTTP's rules with 400, before its handler sees it, so nothing in
front of the server can read the request in another way (D0092).

  $ cat > raw.mori <<'MORI'
  > import std/http.{Response, Server}
  > let Ok(server) = Server.start(env.net, port: 0) { req ->
  >   Response.text("#{[req.path]} #{req.headers} #{[req.body_text()]}")
  > } else { panic("no server") }
  > let _ = env.fs.dir(".").write(env.args[0], text: "#{server.port()}\n")
  > env.clock.sleep(for: 2m)
  > MORI
  $ mori build raw.mori
  $ cat > send.py <<'PY'
  > import os, socket, subprocess, time
  > start = b"POST /a HTTP/1.1\r\n"
  > refused = {
  >     "NUL in the path": b"GET /a\0b HTTP/1.1\r\n",
  >     "tab in the path": b"GET /a\tb HTTP/1.1\r\n",
  >     "escape in the path": b"GET /a\x1b[31m HTTP/1.1\r\n",
  >     "delete in the path": b"GET /a\x7f HTTP/1.1\r\n",
  >     "NUL in the method": b"GE\0T /a HTTP/1.1\r\n",
  >     "a method that is no token": b"GE(T /a HTTP/1.1\r\n",
  >     "two lengths": start + b"Content-Length: 3\r\nContent-Length: 5\r\n",
  >     "two lengths in one": start + b"Content-Length: 3, 5\r\n",
  >     "one length written two ways": start + b"Content-Length: 3\r\ncontent-length: 03\r\n",
  >     "space before a colon": start + b"Authorization : x\r\n",
  >     "a framing header with a space": start + b"Transfer-Encoding : chunked\r\n",
  >     "a folded header": start + b"X-A: 1\r\n  x: 2\r\n",
  >     "NUL in a value": start + b"X-A: a\0b\r\n",
  >     "return in a value": start + b"X-A: a\rX-B: b\r\n",
  >     "form feed after a value": start + b"X-A: a\x0c\r\n",
  > }
  > accepted = {
  >     "one length twice": start + b"Content-Length: 3\r\nContent-Length: 3\r\n",
  >     "a tab in a value": start + b"X-A:\ta\tb \r\nContent-Length: 3\r\n",
  > }
  > for name, command in ("run", ["mori", "run", "raw.mori"]), ("built", ["./raw"]):
  >     server = subprocess.Popen(command + [name])
  >     try:
  >         port = ""
  >         while not port.endswith("\n"):
  >             assert server.poll() is None, "the server ended"
  >             time.sleep(0.05)
  >             port = open(name).read() if os.path.exists(name) else ""
  >         def ask(head):
  >             s = socket.create_connection(("127.0.0.1", int(port)), timeout=30)
  >             s.sendall(head + b"\r\noak")
  >             answer = b""
  >             try:
  >                 while chunk := s.recv(65536):
  >                     answer += chunk
  >             except ConnectionResetError:
  >                 pass
  >             return answer
  >         for case, head in refused.items():
  >             status = ask(head).split(b"\r\n")[0].decode()
  >             if status != "HTTP/1.1 400 Bad Request":
  >                 print(name, case, status)
  >         for case, head in accepted.items():
  >             print(name, case, ask(head).split(b"\r\n\r\n")[1].decode(), flush=True)
  >     finally:
  >         server.kill()
  >         server.wait()
  > PY
  $ python3 send.py
  run one length twice ["/a"] [("Content-Length", "3"), ("Content-Length", "3")] ["oak"]
  run a tab in a value ["/a"] [("X-A", "a\tb"), ("Content-Length", "3")] ["oak"]
  built one length twice ["/a"] [("Content-Length", "3"), ("Content-Length", "3")] ["oak"]
  built a tab in a value ["/a"] [("X-A", "a\tb"), ("Content-Length", "3")] ["oak"]
