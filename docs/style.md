# Mori's canonical style

`mori fmt` has no settings (design principle 2). This page lists the choices it makes, so
that code written by hand or by an agent comes out the same. `examples/` is formatted
this way, and CI checks that it stays so.

## Width and indentation

- Lines are at most 100 columns, counted in display width, so 森 takes two.
- Indentation is two spaces per level. A continued expression is indented two more.
- A layout that fits on one line is used, and otherwise the outermost group breaks first.
  The formatter does not consult the source's line breaks, except where the next sections
  say so.

## What comes from the source

The layout comes from the tree, with these exceptions:

- One blank line is kept wherever the source had one or more, between statements, items,
  members, match arms and list elements. A blank line inside a list keeps the list broken,
  which is how http-retry groups its plan's steps.
- Literals keep their source text: `1_000`, `0xFF`, `\u{1F332}` and `19.99d` stay as
  written. A triple-quoted string moves with its closing quotes, so its value does not
  change.
- Comments stay where they were, relative to the code. A comment on a line of its own stays
  on its own line, above the code it preceded. A comment after code stays at the end of a
  line: the line where that code ends up, once lines are joined or broken.

Imports are not sorted, and neither are the names in `.{A, B}`.

## Bodies

- A function, handler, `for` or `match` body always takes lines of its own. An `fn` with
  no statements prints as `fn f() {}`.
- An `if`, a block argument, `unsafe` and a `let ... else` body stay on one line when they
  hold one statement that fits: `if better { winner = Some(item) }`.
- An `else if` chain breaks as a whole: either every branch is on one line, or every
  branch is broken.

## Lists, calls and signatures

- A list, call, record, map, parameter list or any other bracketed list that does not fit
  puts each element on its own line, with a trailing comma. `panic(...)` is the exception:
  it holds one expression, not a list, and takes no comma.
- A call whose last argument is a list, map, tuple, record or block hugs it:
  `Some(Hit {` stays on one line and only the record breaks.
- A signature too long for one line breaks its parameters, so `) -> Result[...] {` stays
  together (grammar.md, Items).
- Record literals and patterns are padded: `Point { x: 1 }`, `{ ..r, x: 3 }`, `%{ "a" => 1 }`.
  Lists, tuples and calls are not.

## Operators and chains

- A chain of binary operators that does not fit breaks after each operator, except `|>`
  and `??`, which start the next line, as the grammar requires (D0001).
- A call with a limit gets parentheses before a `+` or `-`, which adds to the call's result
  and not to its limit: `w.estimate() within 1s + 500ms` becomes
  `(w.estimate() within 1s) + 500ms`. The meaning stays the same.
- A method chain keeps its calls on the line while they fit. A call whose block does not
  fit breaks inside the block, and a call that cannot stay starts a new line with its `.`.

## Match arms

Arms in a run line up their `->`, as gofmt lines up struct fields. A blank line or a
comment line starts a new run, and an arm whose result spans lines ends its run, so the
arms after it line up separately:

```mori
match t {
  Plus      -> "+"
  Number(n) -> "#{n}"
  Open      -> {
    depth += 1
    "("
  }
  Close -> ")"
  _     -> "?"
}
```

## Types

- A variant type puts each variant on its own line, with `derive` on the line after the
  last. A variant with no fields loses empty parentheses: `| A()` prints as `| A`.
- A record type stays on one line when it fits, `derive` included.
