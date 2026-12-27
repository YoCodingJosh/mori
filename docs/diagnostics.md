# Diagnostics as JSON

`mori parse --json` and `mori check --json` print diagnostics as one JSON array on
standard output, for agents and editors. Later versions may add fields, but never
rename or remove one or change what it means.

For a file `bad.mori` containing `let word = /forest/gi`, `mori parse --json bad.mori`
reports the unsupported flag and gives an edit to remove it.

```json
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
```

| Field | Meaning |
| --- | --- |
| `code` | The diagnostic's code. `mori explain CODE` prints its page, `docs/errors/CODE.md`. |
| `title` | The code's title, the same for every diagnostic with that code. |
| `page` | The address of the code's page on the web. |
| `severity` | `"error"`, `"warning"` or `"hole"`. Any error makes the command exit with status 1. Warnings and [typed holes](errors/H0001.md) alone let the check pass. |
| `message` | What is wrong here, in one sentence. |
| `file` | The path of the source containing the primary span. This can be an imported module. |
| `span` | Where the problem is. `offset` counts bytes from 0. Both `line` and `column` count from 1, and a column counts Unicode scalar values. `end` is exclusive, and equals `start` for a point between characters. |
| `label` | A short message for the primary span, or `null`. |
| `labels` | Other spans that explain the problem, each with `file`, `span` and `message`. |
| `details` | An array of objects with `heading` and `text` strings. A hole can list matching values under `in scope` and suggested expressions under `candidates`. |
| `notes` | Further facts, in order. |
| `fixes` | Alternative fixes, each with a `title` and an array of `edits`. Each edit replaces a `span` in a `file` with its `replacement` string. Apply every edit of one fix together to the original text. Edits of one fix never overlap. |

Diagnostics come in file order. A tool that applies a fix should check that the text under
each edit's span is unchanged since the run.
