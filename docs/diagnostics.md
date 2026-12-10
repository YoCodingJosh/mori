# Diagnostics as JSON

`mori parse --json` (and, from M6, `mori check --json`) prints diagnostics as one JSON
array on standard output, for agents and editors. This schema is stable: later versions may
add fields, but never rename or remove one or change what it means.

```json
[
  {
    "code": "E0016",
    "title": "invalid regex flag",
    "severity": "error",
    "message": "`g` is not a regex flag",
    "file": "bad.mori",
    "span": {
      "start": { "offset": 19, "line": 2, "column": 20 },
      "end": { "offset": 20, "line": 2, "column": 21 }
    },
    "label": null,
    "labels": [],
    "notes": [ "the flags are `i` (ignore case), `m` (multiline) and `s` (dot matches newline)" ],
    "fixes": [
      {
        "title": "remove the flag",
        "edits": [
          {
            "file": "bad.mori",
            "span": { "start": { ... }, "end": { ... } },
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
| `severity` | `"error"` or `"warning"`. Any error makes the command exit with status 1. |
| `message` | What is wrong here, in one sentence. |
| `file` | The path as given on the command line. |
| `span` | Where the problem is. `offset` counts bytes from 0; `line` and `column` count from 1, and a column counts Unicode scalar values. `end` is exclusive, and equals `start` for a point between characters. |
| `label` | A short message for the primary span, or `null`. |
| `labels` | Other spans that explain the problem, each with `file`, `span` and `message`. |
| `notes` | Further facts, in order. |
| `fixes` | Edits that would resolve the problem. Each has a `title` and `edits`; apply every edit of one fix, together, to the original text. Edits of one fix never overlap. |

Diagnostics come in file order. A tool that applies a fix should check that the text under
each edit's span is unchanged since the run.
