#!/usr/bin/env python3
"""That soak.py fails when it should: `python3 bench/soak/test_soak.py`. Linux only, as soak.py is."""

import contextlib, io, os, socket, sys, tempfile, unittest
from pathlib import Path
from unittest import mock

sys.dont_write_bytecode = True
import soak

# Answers every request with what its first argument says, on the port that soak.py adds.
SERVER = """#!{python}
import http.server, sys
class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200)
        self.end_headers()
        self.wfile.write({body!r})
    def log_message(self, *_): pass
http.server.ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), Handler).serve_forever()
"""


def asking(server, number, stop, args):
    while not stop.wait(0.02):
        server.ask("GET", "/", says="well")


def dying(server, number, stop, args):
    if server.name == "crashing" and number == 1:
        raise RuntimeError("lost")
    asking(server, number, stop, args)


def silent(server, number, stop, args):
    stop.wait()


def free_ports():
    """The first of two ports in a row that nothing listens on."""
    while True:
        with socket.socket() as a, socket.socket() as b:
            a.bind(("127.0.0.1", 0))
            port = a.getsockname()[1]
            with contextlib.suppress(OSError, OverflowError):
                b.bind(("127.0.0.1", port + 1))
                return port


class Soak(unittest.TestCase):
    def run_soak(self, client, body=b"well"):
        """The exit code of a run of two seconds, its summary, and what failures.txt has."""
        with tempfile.TemporaryDirectory() as dir:
            server, out = os.path.join(dir, "server"), os.path.join(dir, "out")
            with open(server, "w") as f:
                f.write(SERVER.format(python=sys.executable, body=body))
            os.chmod(server, 0o755)
            argv = ["soak.py", "--server", server, "--out", out, "--port", str(free_ports()),
                    "--hours", str(2 / 3600), "--sample", "0.5"]
            quiet = io.StringIO()
            with mock.patch.object(soak, "client", client), mock.patch.object(sys, "argv", argv), \
                    contextlib.redirect_stdout(quiet), contextlib.redirect_stderr(quiet), \
                    self.assertRaises(SystemExit) as ended:
                soak.main()
            failures = Path(out, "failures.txt")
            return (ended.exception.code, Path(out, "summary.txt").read_text(),
                    failures.read_text() if failures.exists() else "")

    def test_right_answers_pass(self):
        code, summary, failures = self.run_soak(asking)
        self.assertEqual((code, failures), (0, ""), summary)

    def test_an_answer_that_is_not_text_is_a_failure(self):
        code, _, failures = self.run_soak(asking, b"\xff\xfe")
        self.assertEqual(code, 1)
        self.assertIn("UnicodeDecodeError", failures)

    def test_a_client_that_ends_is_named(self):
        code, summary, _ = self.run_soak(dying)
        self.assertEqual(code, 1)
        self.assertIn("client 1 of the crashing server ended: RuntimeError('lost')", summary)

    def test_no_traffic_is_a_failure(self):
        code, summary, _ = self.run_soak(silent)
        self.assertEqual(code, 1)
        self.assertIn("the steady server gave no right answer", summary)


if __name__ == "__main__":
    unittest.main()
