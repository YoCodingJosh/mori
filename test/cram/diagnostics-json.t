`--json` prints only the diagnostics, as one JSON array on standard output, in the
schema of docs/diagnostics.md.

  $ echo 'let word = /forest/gi' > bad.mori
  $ mori parse --json bad.mori
  [
    {
      "code": "E0016",
      "title": "invalid regex flag",
      "page": "https://github.com/YoCodingJosh/mori/blob/main/docs/errors/E0016.md",
      "severity": "error",
      "message": "`g` is not a regex flag",
      "file": "bad.mori",
      "span": {
        "start": { "offset": 19, "line": 1, "column": 20 },
        "end": { "offset": 20, "line": 1, "column": 21 }
      },
      "label": null,
      "labels": [],
      "details": [],
      "notes": [
        "the flags are `i` (ignore case), `m` (multiline) and `s` (dot matches newline)"
      ],
      "fixes": [
        {
          "title": "remove the flag",
          "edits": [
            {
              "file": "bad.mori",
              "span": {
                "start": { "offset": 19, "line": 1, "column": 20 },
                "end": { "offset": 20, "line": 1, "column": 21 }
              },
              "replacement": ""
            }
          ]
        }
      ]
    }
  ]
  [1]

A file without problems gives an empty array.

  $ echo 'let word = /forest/i' > good.mori
  $ mori parse --json good.mori
  []
