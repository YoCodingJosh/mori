`mori check` resolves names until M6 adds types. Every corpus program checks cleanly,
including the one that imports a module of its own (D0037).

  $ mori check ../../examples/*.mori ../../examples/lib/*.mori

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
