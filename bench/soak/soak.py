#!/usr/bin/env python3
"""The soak before a release (PLAN.md): two servers of notes-soak.mori under the same steady traffic,
of which one also gets requests that crash. A server that dies or answers wrongly, or a client
that stops asking, fails it.

  python3 soak.py --server ./notes-soak --hours 72 --out results

Each minute adds a line for each server to OUT/samples.csv. OUT/NAME.err has what a server wrote
to standard error, and OUT/failures.txt each answer that was wrong. At the end, OUT/summary.txt has the
totals and how much memory each server had as time went on.

Memory grows quickly for some hours and then ever more slowly, for days. Each of a server's threads
keeps the small blocks it frees (KEPT_BYTES, runtime/rt_core.c). Blocks move between threads, so these
stores rise and fall, and the process keeps the memory of their highest points. A leak would grow at a
steady rate, as what is kept of each crash does (D0107).
"""

import argparse, csv, http.client, os, signal, subprocess, sys, threading, time, traceback

FIELDS = ["seconds", "server", "right", "wrong", "crashes", "p50_ms", "p99_ms", "max_ms", "rss_kb", "threads", "fds"]


class Soaked:
    """One server, and what its clients saw since the last sample."""

    def __init__(self, name, port, crashes, args):
        self.name, self.port, self.crashes, self.args = name, port, crashes, args
        self.lock = threading.Lock()
        self.reset()
        self.err = open(os.path.join(args.out, name + ".err"), "ab")
        self.process = subprocess.Popen([args.server, str(port)], stderr=self.err, stdout=self.err)

    def reset(self):
        self.times, self.right, self.wrong, self.crashed = [], 0, 0, 0

    def ask(self, method, path, body=None, token=None, want=200, says=None):
        """Sends a request, checks its answer and gives the answer's text."""
        start, status, text = time.monotonic(), None, ""
        try:
            c = http.client.HTTPConnection("127.0.0.1", self.port, timeout=15)
            c.request(method, path, body, {"Authorization": token} if token else {})
            answer = c.getresponse()
            status, text = answer.status, answer.read().decode()
            c.close()
        except (OSError, http.client.HTTPException, UnicodeDecodeError) as e:
            text = repr(e)
        took = (time.monotonic() - start) * 1000
        ok = status == want and (says is None or says == text)
        with self.lock:
            self.times.append(took)
            self.right += ok
            self.wrong += not ok
            self.crashed += path in ("/crash", "/broken")
        if not ok:
            with open(os.path.join(self.args.out, "failures.txt"), "a") as f:
                f.write(f"{time.strftime('%F %T')} {self.name} {method} {path}: {status} {text[:200]}, not {want} {says}\n")
        return text

    def sample(self, seconds):
        with self.lock:
            times, right, wrong, crashed = sorted(self.times), self.right, self.wrong, self.crashed
            self.reset()
        proc = f"/proc/{self.process.pid}"
        status = dict(line.split(":", 1) for line in open(proc + "/status"))
        at = lambda q: round(times[min(len(times) - 1, int(len(times) * q))], 2) if times else ""
        return [round(seconds), self.name, right, wrong, crashed, at(0.5), at(0.99), at(1),
                int(status["VmRSS"].split()[0]), int(status["Threads"]), len(os.listdir(proc + "/fd"))]


def client(server, number, stop, args):
    """One person after another signs up, writes and reads. Each request has its moment, so a slow
    answer does not lower the rate for good."""
    interval = args.clients / args.rate
    due = time.monotonic() + interval * number / args.clients
    turn = 0

    def pace():
        nonlocal due
        due = max(due + interval, time.monotonic() - 1)
        stop.wait(max(0, due - time.monotonic()))
        return not stop.is_set()

    while pace():
        name, notes = f"person {number}.{turn}", []
        turn += 1
        token = server.ask("POST", "/people", name, want=201)
        for step in range(30):
            if not pace():
                return
            if step % 3 == 0:
                notes = (notes + [f"note {step} 森 " + "x" * (step * 7)])[-20:]
                server.ask("POST", "/notes", notes[-1].encode(), token, 201, str(len(notes)))
            elif step % 3 == 1:
                server.ask("GET", "/notes", None, token, 200, f"{name}: {'; '.join(notes)}")
            else:
                server.ask("POST", "/count", "one two three", None, 200, "3")
        # About one crash a second at the usual rate.
        if not server.crashes or turn % 12 != 0:
            continue
        if pace():
            server.ask("GET", "/crash", None, token, 500)
        if pace():
            server.ask("GET", "/broken", None, token, 200, "broke")


def watched(server, number, stop, args, ended):
    """Runs a client. One that ends before it is told to ends the run, and says why in `ended`."""
    try:
        client(server, number, stop, args)
        why = "returned"
    except Exception as e:
        traceback.print_exc()
        why = repr(e)
    if not stop.is_set():
        ended.append(f"client {number} of the {server.name} server ended: {why}")
        stop.set()


def summarize(args, seconds, problem):
    rows = list(csv.DictReader(open(os.path.join(args.out, "samples.csv"))))
    lines = [f"ran {seconds / 3600:.2f} hours" + (f"; {problem}" if problem else "")]
    # A hundredth of the run is short enough to be a moment, and long enough for a mean.
    near = max(args.sample, seconds / 100)
    moments = [h * 3600 for h in (1, 6, 12, 24, 48) if h * 3600 < seconds * 0.9] or [seconds / 4, seconds / 2]
    moments.append(float(rows[-1]["seconds"]) if rows else 0)
    for name in dict.fromkeys(r["server"] for r in rows):
        mine = [r for r in rows if r["server"] == name]

        def memory(at):
            close = [int(r["rss_kb"]) for r in mine if abs(float(r["seconds"]) - at) <= near]
            return sum(close) / len(close)

        total = lambda k: sum(int(r[k]) for r in mine)
        worst = lambda k: max(float(r[k] or 0) for r in mine)
        lines.append(f"{name}: {total('right')} right, {total('wrong')} wrong, {total('crashes')} crashes")
        lines.append("  memory: " + ", ".join(f"{memory(at):.0f} KB at {at / 3600:.2f} h" for at in moments))
        lines.append(f"  worst minute: median {worst('p50_ms')} ms, p99 {worst('p99_ms')} ms; slowest {worst('max_ms')} ms")
    text = "\n".join(lines) + "\n"
    open(os.path.join(args.out, "summary.txt"), "w").write(text)
    print(text, end="", flush=True)


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--server", required=True, help="notes-soak, built by `mori build --release`")
    p.add_argument("--out", required=True, help="a new directory for the results")
    p.add_argument("--hours", type=float, default=72)
    p.add_argument("--rate", type=float, default=200, help="requests a second for each server")
    p.add_argument("--clients", type=int, default=4, help="for each server")
    p.add_argument("--sample", type=float, default=60, help="seconds between samples")
    p.add_argument("--port", type=int, default=8801, help="the first of the two ports the servers take")
    args = p.parse_args()
    os.makedirs(args.out)
    stop = threading.Event()
    for s in (signal.SIGTERM, signal.SIGINT):
        signal.signal(s, lambda *_: stop.set())
    servers = [Soaked("steady", args.port, False, args), Soaked("crashing", args.port + 1, True, args)]
    time.sleep(1)
    start, problem, ended = time.monotonic(), None, []
    answered = dict.fromkeys(servers, 0)
    threads = [threading.Thread(target=watched, args=(s, n, stop, args, ended)) for s in servers for n in range(args.clients)]
    for t in threads:
        t.start()
    with open(os.path.join(args.out, "samples.csv"), "w", newline="") as f:
        out = csv.writer(f)
        out.writerow(FIELDS)
        n = 0
        while not stop.is_set() and problem is None and time.monotonic() - start < args.hours * 3600:
            n += 1
            stop.wait(max(0, start + n * args.sample - time.monotonic()))
            for s in servers:
                if s.process.poll() is not None:
                    problem = f"the {s.name} server ended with {s.process.returncode}"
                else:
                    row = s.sample(time.monotonic() - start)
                    answered[s] += row[FIELDS.index("right")]
                    out.writerow(row)
            f.flush()
    if stop.is_set():
        problem = problem or (ended[0] if ended else "stopped early")
    for s in servers:
        if not answered[s]:
            problem = problem or f"the {s.name} server gave no right answer"
    stop.set()
    for t in threads:
        t.join()
    for s in servers:
        s.process.kill()
        s.process.wait()
    summarize(args, time.monotonic() - start, problem)
    failed = os.path.join(args.out, "failures.txt")
    sys.exit(1 if problem or os.path.exists(failed) else 0)


if __name__ == "__main__":
    main()
