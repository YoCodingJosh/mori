# A reference as JSON

`mori doc --json` prints what a project offers those who import it as one JSON object on
standard output, and `mori doc --std --json` does so for the standard library. Later versions
may add fields, but never rename or remove one or change what it means.

The object has the package's `name` and `version`, and its `modules`, by path.

| Of a module | |
| --- | --- |
| `path` | As an import writes it, such as `lib/shapes` |
| `docs`, `html`, `examples` | What the comment before its `module` header says |
| `entries` | Its `pub` declarations, in the order of the source |

| Of an entry | |
| --- | --- |
| `kind` | `type`, `protocol`, `actor`, `function`, `method`, `message`, `constant`, `sigil` or `implementation` |
| `name` | As a program writes it, such as `Money.parse`; overloads share one |
| `anchor` | Unique in the module; the `html` links to `#` and an anchor |
| `signature` | The declaration in parts, whose `text`s make it when joined |
| `docs`, `html`, `examples` | Its doc comment, as below |
| `variants` | A type's constructors, unless it is opaque |
| `extends` | The type an `extend` block adds the method to, such as `List[String]`, or `null` |
| `provided` | Whether an `impl` may leave out this function of a protocol, which has a default |
| `members` | The entries that belong to this one: a type's functions, constants and impls, a protocol's functions, or the messages an actor handles |

A part of a signature has a `role`: `keyword`, `type`, `name` for the name being declared, or
`plain`. One that names a type, protocol or actor also has a `target`, with its `module` and
`name`, which may be in the standard library or another package.

`docs` is the comment's Markdown, and `html` is the same as the pages of `mori doc` show it,
with everything else escaped. Each of the `examples` has the `code` of one and the `value` it
gives.
