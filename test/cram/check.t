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
  stdlib/json.mori:22:8: function `parse(_:)`
  $ mori query def query.mori:8:3
  query.mori:1:8: module `json`
  $ mori query def query.mori:6:22
  stdlib/prelude.mori:85:10: type `String`
  $ mori query def query.mori:6:37
  stdlib/json.mori:7:10: type `Value`
  $ mori query def query.mori:2:1
  mori query def: no name at query.mori:2:1
  [1]
  $ mori query def query.mori:99:1
  mori query def: query.mori has no line 99, column 1
  [1]
  $ mori query def query.mori
  mori query def: expected FILE:LINE:COL, got query.mori
  [1]
