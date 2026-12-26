Every public declaration of the standard library has docs, and what their examples say is so
(D0159).

An `impl` needs none, since the protocol's docs say what it does.

  $ mori doc --std --json > std.json
  $ cat > check.py <<'PY'
  > import json
  > def walk(entries):
  >     for e in entries:
  >         yield e
  >         yield from walk(e["members"])
  > modules = json.load(open("std.json"))["modules"]
  > tests = []
  > for m in modules:
  >     if not m["docs"]:
  >         print(m["path"], "has no docs")
  >     for e in walk(m["entries"]):
  >         where = m["path"] + " " + e["anchor"]
  >         if not e["docs"] and e["kind"] != "implementation":
  >             print(where, "has no docs")
  >         if "(D0" in e["docs"]:
  >             print(where, "mentions a decision record, which its readers do not have")
  >         for i, example in enumerate(e["examples"], 1):
  >             tests.append((f"{where} {i}", example))
  > with open("examples.mori", "w") as f:
  >     f.write("module Examples\n\n")
  >     for m in modules:
  >         if m["path"] not in ("std/prelude", "std/script"):
  >             f.write(f"import {m['path']}\n")
  >     for name, e in tests:
  >         f.write(f"\ntest \"{name}\" {{\n  assert ({e['code']}) == ({e['value']})\n}}\n")
  > PY
  $ python3 check.py

The examples are written as a module that imports the library would write them.

  $ mori test examples.mori > report.txt
  $ grep -v ' \.\.\. ok$' report.txt | sed 's/^[0-9]* passed/all passed/'
  all passed, 0 failed
