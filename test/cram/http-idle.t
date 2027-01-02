Clients that hold connections open do not end a server (D0163). Both tiers are tested at once,
since the limits take 10 seconds to pass.

  $ cat > server.mori <<'MORI'
  > import std/http.{Response, Server}
  > let Ok(server) = Server.start(env.net, port: 0) { req ->
  >   if req.path == "/large" { Response.text("x".repeat(30_000_000)) } else { Response.text("ok") }
  > } else { panic("no server") }
  > let _ = env.fs.dir(".").write(env.args[0], text: "#{server.port()}\n")
  > env.clock.sleep(for: 2m)
  > MORI
  $ mori build server.mori

Each server is allowed 100 descriptors, of which 30 are taken before it starts, so it runs out
of them however few connections it means to hold.

  $ cat > idle.py <<'PY'
  > import os, resource, socket, subprocess, sys, threading, time
  > 
  > def limit():
  >     resource.setrlimit(resource.RLIMIT_NOFILE, (100, 100))
  >     null = os.open("/dev/null", os.O_RDONLY)
  >     for _ in range(30):
  >         os.set_inheritable(os.dup(null), True)
  > 
  > def status(s):
  >     return s.recv(1000).split(b"\r\n")[0].decode()
  > 
  > def waits(s):
  >     s.setblocking(False)
  >     try:
  >         s.recv(1)
  >     except BlockingIOError:
  >         return True
  >     except ConnectionResetError:
  >         pass
  >     return False
  > 
  > def test(name, command, say):
  >     server = subprocess.Popen(command + [name], preexec_fn=limit, close_fds=False)
  >     try:
  >         port = ""
  >         while not port.endswith("\n"):
  >             time.sleep(0.05)
  >             port = open(name).read() if os.path.exists(name) else ""
  >         def ask(text):
  >             s = socket.create_connection(("127.0.0.1", int(port)), timeout=30)
  >             s.sendall(text)
  >             return s
  >         half, whole = b"GET / HTTP/1.1\r\n", b"GET / HTTP/1.1\r\n\r\n"
  >         idle = [ask(half) for _ in range(150)]
  >         time.sleep(0.5)
  >         say(f"running with {len(idle)} idle connections: {server.poll() is None}")
  >         say(f"none of them dropped: {all(waits(s) for s in idle)}")
  >         for s in idle:
  >             s.close()
  >         start = time.monotonic()
  >         say(f"once they close: {status(ask(whole))}")
  >         say(f"at once: {time.monotonic() - start < 5}")
  >         start = time.monotonic()
  >         late, large = ask(half), ask(b"GET /large HTTP/1.1\r\n\r\n")
  >         say(f"beside a slow client: {status(ask(whole))}")
  >         say(f"half a request: {status(late)}")
  >         say(f"after 10 seconds: {9 < time.monotonic() - start < 20}")
  >         # macOS sends a stalled client a little more after 5 seconds, which starts the 10 again.
  >         time.sleep(8)
  >         taken = 0
  >         try:
  >             while chunk := large.recv(1 << 20):
  >                 taken += len(chunk)
  >         except ConnectionResetError:
  >             pass
  >         say(f"an answer nobody took was dropped: {taken < 30_000_000}")
  >     except OSError as e:
  >         say(f"failed: {e}")
  >     finally:
  >         server.kill()
  >         server.wait()
  > 
  > said = {"run": [], "built": []}
  > commands = {"run": ["mori", "run", "server.mori"], "built": ["./server"]}
  > threads = [threading.Thread(target=test, args=(n, c, said[n].append)) for n, c in commands.items()]
  > for t in threads: t.start()
  > for t in threads: t.join()
  > for name, lines in said.items():
  >     print(name, *lines, sep="\n  ")
  > PY
  $ python3 idle.py
  run
    running with 150 idle connections: True
    none of them dropped: True
    once they close: HTTP/1.1 200 OK
    at once: True
    beside a slow client: HTTP/1.1 200 OK
    half a request: HTTP/1.1 408 Request Timeout
    after 10 seconds: True
    an answer nobody took was dropped: True
  built
    running with 150 idle connections: True
    none of them dropped: True
    once they close: HTTP/1.1 200 OK
    at once: True
    beside a slow client: HTTP/1.1 200 OK
    half a request: HTTP/1.1 408 Request Timeout
    after 10 seconds: True
    an answer nobody took was dropped: True
