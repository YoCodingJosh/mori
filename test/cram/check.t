`mori check` resolves names until M6 adds types. Every corpus program checks cleanly,
including the one that imports a module of its own (D0037).

  $ mori check ../../examples/*.mori ../../examples/lib/*.mori
  hole[H0001]: `todo` needs a value of type `Light`
    --> ../../examples/traffic-light.mori:86:5
     |
  86 |     todo
     |     ^^^^ expected Light
     = in scope: light: Light
     = candidates: light.next(), Red, Green, Yellow, FlashingRed
  

With --json the diagnostics are one JSON array on standard output, as for `mori parse`.

  $ cat > typo.mori <<'MORI'
  > fn double(count: Int) -> Int { cuont * 2 }
  > MORI
  $ mori check --json typo.mori
  [
    {
      "code": "E0041",
      "title": "unknown name",
      "page": "https://github.com/YoCodingJosh/mori/blob/main/docs/errors/E0041.md",
      "severity": "error",
      "message": "unknown name `cuont`",
      "file": "typo.mori",
      "span": {
        "start": { "offset": 31, "line": 1, "column": 32 },
        "end": { "offset": 36, "line": 1, "column": 37 }
      },
      "label": "did you mean `count`?",
      "labels": [],
      "details": [],
      "notes": [],
      "fixes": [
        {
          "title": "use `count`",
          "edits": [
            {
              "file": "typo.mori",
              "span": {
                "start": { "offset": 31, "line": 1, "column": 32 },
                "end": { "offset": 36, "line": 1, "column": 37 }
              },
              "replacement": "count"
            }
          ]
        }
      ]
    }
  ]
  [1]
  $ mori check missing.mori
  mori check: cannot read missing.mori: No such file or directory
  [1]

`mori query def FILE:LINE:COL` prints where the name at a position is defined: in the
file itself, in an imported module or in the standard library.

  $ cat > query.mori <<'MORI'
  > import std/json
  > 
  > fn parse(_ text: String) -> Int { 0 }
  > fn parse(_ text: String, base: Int) -> Int { 1 }
  > 
  > fn main_value(text: String) -> json.Value {
  >   let n = parse(text, base: 16)
  >   json.parse(text) ?? json.Null
  > }
  > MORI
  $ mori query def query.mori:7:11
  query.mori:4:4: function `parse(_:base:)`
  $ mori query def query.mori:7:17
  query.mori:6:15: binding `text`
  $ mori query def query.mori:8:8
  stdlib/json.mori:33:8: function `parse(_:)`
  $ mori query def query.mori:8:3
  query.mori:1:8: module `json`
  $ mori query def query.mori:6:22
  stdlib/prelude.mori:612:10: type `String`
  $ mori query def query.mori:6:37
  stdlib/json.mori:8:10: type `Value`
  $ mori query def query.mori:2:1
  mori query def: no name at query.mori:2:1
  [1]
  $ mori query def query.mori:99:1
  mori query def: query.mori has no line 99, column 1
  [1]
  $ mori query def query.mori
  mori query def: expected FILE:LINE:COL, got query.mori
  [1]

A method, a field or a message names what the receiver's type chose, which only the checker
knows: the method's own definition, the field in its type, a protocol's method, an actor's handler, or the message a
protocol declares. A position anywhere in the name finds it.

  $ cat > chosen.mori <<'MORI'
  > type Tree = { name: String } derive(Show)
  > fn Tree.label(self) -> String {
  >   self.name
  > }
  > 
  > protocol Greeter {
  >   on greet(_ name: String) -> String
  > }
  > 
  > actor Host: Greeter {
  >   on greet(_ name: String) -> String {
  >     "hello, #{name}"
  >   }
  >   on join(_ tree: Tree, as name: String) -> Bool {
  >     true
  >   }
  > }
  > 
  > let tree = Tree { name: "oak" }
  > let host = spawn Host()
  > let greeter: Ref[Greeter] = host
  > print("#{tree.label()} #{tree.show()} #{"oak".length()}")
  > print("#{host.join(tree, as: "ash")} #{host.greet("elm")} #{greeter.greet("fir")}")
  > MORI
  $ mori query def chosen.mori:22:15
  chosen.mori:2:9: method `Tree.label()`
  $ mori query def chosen.mori:22:31
  stdlib/prelude.mori:1355:14: method `Show.show`
  $ mori query def chosen.mori:22:47
  stdlib/prelude.mori:650:15: method `String.length()`
  $ mori query def chosen.mori:3:8
  chosen.mori:1:15: field `name`
  $ mori query def chosen.mori:23:15
  chosen.mori:14:6: handler `Host.join(_:as:)`
  $ mori query def chosen.mori:23:47
  chosen.mori:11:6: handler `Host.greet(_:)`
  $ mori query def chosen.mori:23:72
  chosen.mori:7:6: message `Greeter.greet(_:)`
