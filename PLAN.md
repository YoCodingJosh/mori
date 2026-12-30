# Mori — Foundation Plan

The foundation covers Phases 0 and 1 of the design: a corpus of 26 real programs, then an OCaml front end and interpreter that runs them. Claude Code works through nine milestones, M0 to M8, and each one ends at a gate the test suite can check. Phase 2 follows in milestones M9 to M12, after M8 below, and Phase 3 in M13 onward.

Read `docs/design.md` for the language itself and `CLAUDE.md` for the working rules.

## Scope and locked decisions

The foundation is done when every corpus program parses, formats and type-checks, and every program that needs only the interpreter runs. Supervisors, the multicore scheduler, the C backend, packages and networking wait for later phases.

### In scope

- **Phase 0:** the corpus, the grammar and the decisions log.
- **Phase 1:** lexer, parser, diagnostics, formatter, name resolution, type checker, core IR and a tree-walking interpreter.
- **A minimal single-threaded actor runtime (M8).** "Objects are actors" is the design's riskiest bet, so it should meet real code early.

### Out of scope

- Supervisors, links, monitors, simulation testing and the M:N scheduler (Phase 2; at the M9 gate Josh moved the M:N scheduler to Phase 3).
- Perceus reference counting and C code generation (Phase 3). The interpreter relies on OCaml's garbage collector for now.
- Package manager, registry, language server, tree-sitter grammar, WASM, a networking stdlib and the [web playground](#web-playground) (Phase 4).

### Locked decisions

Locked decisions change only with Josh's approval.

| Decision | Choice | Source |
| --- | --- | --- |
| Name | Mori (森); CLI `mori`; files end in `.mori` | Open-question answer |
| Block syntax | Braces | Open-question answer |
| Clause-head functions | None; `match` only until a real need appears | Open-question answer |
| Cast versus call | A plain send is always a call; `send` casts | D0148, which Josh approved on 2026-12-24. It was implicit by return type. |
| Metaprogramming | `comptime` and `derive` only | Open-question answer |
| Records | Nominal only | Open-question answer |
| Capabilities | Passed explicitly; no implicit context parameters | Open-question answer |
| Distribution | Local actors in version 1; network distribution, including Durable Objects, afterwards | Open-question answer |
| Hot upgrades | Dev only in version 1 | Open-question answer |
| Predicate names | `is_empty`-style helpers; no `?` or `!` suffixes | Open-question answer |
| Bootstrap language | OCaml 5, with native modules in C, C++ or Rust where needed (stdlib, FFI) | Open-question answer |
| Parser | Hand-written recursive descent, with Pratt parsing for expressions | Plan default |
| Build and tests | dune, opam lockfile, cram tests, ppx_expect, QCheck | Plan default |
| CLI and JSON | cmdliner; yojson for JSON output | Plan default |
| Interpreter concurrency | OCaml 5 effect handlers for yield, receive and call | Plan default |

The parser is hand-written because error recovery and message quality drive the agent-first goal, and a generator makes both harder.

## Architecture

Source runs through seven stages, and an eighth from Phase 3. Each stage is its own dune library with dependencies flowing one way. Every stage returns diagnostics instead of raising for user errors, so one run can report many problems.

1. **Lexer** (`lib/syntax`) turns bytes into tokens with spans, keeping comments and doc comments as trivia. It lexes on demand, so the parser can ask for a regex token wherever an expression can start.
2. **Parser** (`lib/syntax`) turns tokens into an AST with spans. It recovers from errors and keeps going.
3. **Formatter** (`lib/fmt`) turns the AST and its trivia into canonical text. It branches off here and never needs types.
4. **Resolver** (`lib/resolve`) binds every name to a definition, builds module and scope tables, and checks visibility and argument labels.
5. **Type checker** (`lib/types`) infers types using levels, resolves protocols, checks exhaustiveness, types regex captures and reports holes. It outputs a typed AST.
6. **Lowering** (`lib/core`) turns the typed AST into Core IR: desugared, with explicit protocol dictionaries and patterns compiled to decision trees. Phase 3's C backend starts from Core, so Core must stay backend-neutral.
7. **Interpreter** (`lib/interp`) evaluates Core. Actor operations are OCaml 5 effects, which the M8 scheduler handles.
8. **Native backend** (`lib/native`), from Phase 3, sits beside the interpreter and never imports it. It lowers Core to Nir, a first-order IR, adds reference counting and emits C, which links against the runtime in `runtime/` (D0093, D0094).

`lib/query` answers questions about a checked program, and `lib/lsp` gives the answers to editors (D0144). Like `lib/driver`, both sit above the stages, and no stage imports them.

`lib/diag` serves every stage: the diagnostic type, the error-code registry, and the human and JSON renderers.

### Repo layout

```
mori/
├── CLAUDE.md                 # working rules for Claude Code
├── PLAN.md                   # this file
├── README.md
├── dune-project              # generates mori.opam
├── mori.opam.locked          # pinned dependencies (opam lock)
├── bin/main.ml               # the mori CLI (cmdliner)
├── lib/
│   ├── syntax/               # token, lexer, ast, parser
│   ├── diag/                 # spans, sources, diagnostics, codes, renderers
│   ├── fmt/                  # formatter
│   ├── resolve/              # names, modules, scopes
│   ├── types/                # types, unify, infer, protocols, exhaustiveness
│   ├── core/                 # Core IR and lowering
│   ├── interp/               # values, evaluator, prelude, scheduler
│   ├── driver/               # what the CLI and the playground share (D0142)
│   ├── query/                # what `mori query` and editors ask of a program (D0144)
│   ├── doc/                  # what `mori doc` writes: a reference, as pages or JSON (D0158)
│   ├── lsp/                  # the language server (D0144)
│   └── native/               # Nir, reference counting, C emission (Phase 3)
├── stdlib/prelude.mori       # stdlib written in Mori where possible
├── runtime/                  # the C runtime that native binaries link (D0093)
├── native/                   # C, C++ or Rust stubs; empty until needed
├── editors/vscode/           # the VS Code extension (D0144)
├── editors/tree-sitter-mori/ # colors and folds for Neovim and others (D0157)
├── playground/               # Mori as WebAssembly (D0142), and mori-lang.org (D0143)
├── examples/                 # the corpus, each with expected output
├── docs/
│   ├── design.md             # the language design
│   ├── grammar.md            # EBNF; the source of truth for syntax
│   ├── decisions.md          # numbered decision records
│   └── errors/               # one page per error code, E0001.md onward
└── test/
    ├── cram/                 # CLI golden tests (*.t)
    ├── doc/                  # the pages of `mori doc`, in Chrome
    └── unit/                 # ppx_expect and QCheck tests
```

## Grammar rules to settle in M1

The design's examples hide several parsing ambiguities, and each needs a written rule in `docs/grammar.md` before the parser exists. The defaults below follow Swift, Go and Rust, which hit the same problems.

| Ambiguity | Example | Default rule |
| --- | --- | --- |
| Where a statement ends | `let total = orders` with `.sum()` on the next line | A newline ends a statement, except inside brackets, after a binary operator or comma, or before a line that starts with `.`, `?.`, `??` or the pipe operator. Indentation never matters. |
| Regex or division | `a / b` versus `/^GET/ -> serve()` in a match arm | `/` starts a regex only where an expression can begin; elsewhere it divides. The parser tells the lexer which. |
| Blocks in control-flow heads | `for x in xs.filter { it > 1 } { ... }` | No trailing blocks or record literals in `if`, `for` or `match` heads, so the first `{` always opens the body. Parentheses lift the restriction. |
| What a brace starts | `Frame { version, body }`, `{ ..user, name: "Ada" }`, `xs.map { u -> u.name }` | After a call on the same line, `{` starts a trailing block. `Name {` constructs a record, `{ ..` updates one, `{ field:` builds one typed from context, and any other `{` is a block expression. |
| Generics or indexing | `json.decode[NewLink](body)` versus `handlers[0](req)` | Parse `e[...]` as one index-or-apply node; the resolver decides from what `e` names, as Go does. |
| `<<` and `>>` | `<<0xCA, len: u16be>>` | Binary literals and patterns only. There are no shift operators; shifts are methods such as `x.shl(3)`. |
| Labels | `transfer(50.00d, from: a, to: b)`, `Response.created(json: body)` | The first parameter is unlabeled unless declared with a label, and the rest are labeled by default. A function's identity includes its labels: `transfer(_:from:to:)`. |
| Postfix guards | `return false if tokens == 0` | `if` after a complete expression on the same line is a guard, allowed only after `return`, `break`, `continue` and `panic`. |
| Implicit `it` | `xs.map { it * 2 }` | `it` exists only in a block with no declared parameters, and never inside another block that already uses `it`. |
| `send` | `send limiter.reset()` | `send` before a message makes it a cast whatever the handler returns, and any reply is discarded. |

The script-mode example in `docs/design.md` follows the control-flow-heads rule by wrapping its block in parentheses.

## M0–M1: harness and paper language

### M0 · Repo harness

This milestone produces an empty compiler that builds, tests and runs in CI.

- Create an opam switch on the latest OCaml 5 release and a dune project named `mori`, and commit `mori.opam.locked`.
- Add `bin/main.ml` with cmdliner subcommands `parse`, `check`, `fmt`, `run`, `test`, `explain` and `version`. Each prints "not implemented" and exits with code 2 until its milestone lands.
- Add the `lib/` libraries as empty modules, in the dependency order from Architecture.
- Add GitHub Actions with `ocaml/setup-ocaml`: build, `dune runtest`, and a `dune fmt` check (ocamlformat).
- Commit the provided `CLAUDE.md`, `PLAN.md` and `docs/design.md`, plus empty `docs/grammar.md` and `docs/decisions.md`.

**Gate:** CI is green on a clean clone, `mori --help` lists every subcommand, and a cram test covers `mori version`.

**Done 2026-12-06.** Deviations and notes:

- `lib/diag` depends on no Mori library, and `lib/syntax` depends on it, because the lexer and parser emit diagnostics. A diagnostic carries spans, so `Span` and the line table must live in `lib/diag` (or a smaller library beneath it), not in `lib/syntax` as the repo layout says. M2 settles where.
- ppx_expect and QCheck are not dependencies yet; each arrives with its first test in M2. Both support OCaml 5.5.
- Stub subcommands accept any arguments, so a call that will be valid later reaches the "not implemented" message instead of a usage error.
- The GitHub repo uses SHA-256 object IDs. opam cannot pin a SHA-256 checkout, so CI sets `opam-pin: false` on setup-ocaml; the locked install needs no pin.
- Mori is licensed under Apache 2.0 (`LICENSE`), at Josh's request.

### M1 · Paper language (design Phase 0)

This milestone produces 26 programs that show what Mori feels like, plus a grammar precise enough to build a parser from. Claude Code drafts the programs, and Josh reviews and rewrites them.

- Each program lives in `examples/NAME.mori`, opens with a comment stating its purpose, and has its expected output in `examples/NAME.out`.
- A program that needs a later phase starts with `// requires: phase2`, `// requires: phase3` or `// requires: phase4`, and the test runner skips it.
- `docs/grammar.md` gives EBNF for every construct the corpus uses, including the rules in the grammar table above. `docs/decisions.md` records each rule.
- `docs/coverage.md` maps every design feature to the programs that use it.

| # | Program | Exercises | Runs from |
| --- | --- | --- | --- |
| 1 | hello | Script mode, `print`, interpolation | M7 |
| 2 | grep-lite | Script mode, regex literals, `stdin` | M7 |
| 3 | word-count | `var` maps, mutable value semantics, `for` | M7 |
| 4 | calc | ADTs, a recursive-descent parser written in Mori, `Result` and `?` | M7 |
| 5 | json-pretty | ADTs, recursion, string building | M7 |
| 6 | shapes | Protocols, generics, exhaustive `match` | M7 |
| 7 | bank-transfer | Labeled arguments, `Decimal`, opaque `Money`, `Result` | M7 |
| 8 | config-loader | Opaque types, sigils, `let ... else` | M7 |
| 9 | csv-to-json | `derive(Json)`, collections, pipes | M7 |
| 10 | log-analyzer | Regex captures, pipes, insertion-ordered maps | M7 |
| 11 | markdown-lite | String processing, triple-quoted strings | M7 |
| 12 | frame-parser | Binary patterns, sized integers, `Bytes` | M7 |
| 13 | game-of-life | Lists, nested loops, `it` blocks | M7 |
| 14 | todo-cli | The `fs` capability, attenuation, error handling | M7 |
| 15 | inventory | Records, record update, `comptime`, `derive` | M7 |
| 16 | string-ext | `extend` blocks, scoped imports | M7 |
| 17 | list-props | `test` blocks, `forall`, doc examples | M7 |
| 18 | rate-limiter | An actor, call, cast, `send`, the `clock` capability | M8 |
| 19 | kv-store | Actor state, `try` calls, crashing on bad input | M8 |
| 20 | job-queue | `async` fan-out, `Task.await_all` | M8 |
| 21 | traffic-light | An actor as a state machine, durations | M8 |
| 22 | chat-room | Many actors, broadcast, a supervisor | Phase 2 |
| 23 | plugin-sandbox | `Mori.eval` with granted capabilities | Phase 2 |
| 24 | url-shortener | The design's example, end to end | Phase 4 |
| 25 | http-retry | The `net` capability, timeouts | Phase 4 |
| 26 | zlib-crc | `extern "C"`, `unsafe`, raw pointers | Phase 3 |

**Gate (Josh signs off):** every design feature appears in at least one program, and no program needs a feature the design lacks. Any feature no program needs is cut from the design.

**Done 2026-12-09.** Josh signed off at the gate. Deviations and notes:

- The corpus has 26 programs: Josh added zlib-crc at the gate so `extern "C"` and `unsafe` have one.
- No Mori implementation exists yet, so each expected output came from a Python port of its program. M7 is the first check against Mori itself.
- D0011 to D0054 each came from a corpus program. D0045 superseded D0028.
- The gate cut `env.os` (D0051) and record patterns (D0016). Type aliases were never in the design and wait for a program, as `docs/grammar.md` §9 says.

## M2–M4: syntax

### M2 · Lexer

This milestone turns every corpus file into tokens, with exact spans and no crashes on bad input.

- A span is a file id plus a byte range. Line and column come from a per-file line table, computed on demand.
- Tokens cover identifiers (lowercase and capitalized are different kinds), keywords, numbers with underscores, decimals (`19.99d`), durations (`250ms`, `5s`, `2h`), strings with nested `#{}` interpolation, triple-quoted and raw strings, sigils, regex literals (on the parser's request), `<<` and `>>`, and operators.
- Each token records whether a newline came before it, which the parser uses to end statements. Comments and doc comments are kept as trivia for the formatter.
- Lexical errors (unterminated string, bad escape, unknown suffix) become diagnostics, and lexing continues.
- `mori parse --tokens FILE` dumps tokens for tests.

**Gate:** every corpus file lexes without errors, five token dumps are cram tests, and a QCheck property shows the lexer never raises on random bytes.

**Done 2026-12-09.** Deviations and notes:

- `Span`, `Source` (with its line table) and `Ice` live in `lib/diag`, beneath `lib/syntax`, which settles the M0 note. Columns count Unicode scalar values.
- `Lexer.next` lexes one token from an immutable state, so the parser can lex again from an old state when it wants a regex. Until the M3 parser drives it, `Tokens.all` guesses where an operand may start; on the corpus it finds every regex and no false one.
- Codes E0001 to E0016 are lexical, each with a page and a cram test. A unit test fails if a code lacks either, and another checks the lexer's keyword and operator tables against `docs/grammar.md`.
- The renderer prints one line per diagnostic, with notes and fix titles, in file order. M3 replaces it.
- A file that cannot be read gets a plain message and exit code 1 rather than a coded diagnostic, since it has no source for a span to point into.
- The corpus check is an expect test in `test/unit` that lexes every file in `examples/` and `examples/lib/`; M7's runner can move it next to the corpus.
- Six cram files hold token dumps: numbers, strings, triple-quoted strings, regexes, stray characters and `hello.mori`. QCheck runs 8,000 inputs, half random bytes and half Mori punctuation.
- D0055 records what the grammar left open: one-line interpolations in double-quoted strings, whitespace after an opening `"""`, CRLF in strings and repeated regex flags.

### M3 · Parser and diagnostics engine

This milestone parses the whole corpus and builds the diagnostics system every later stage uses.

- `Diagnostic.t` holds a code, severity, message, primary span, labeled secondary spans, notes and fixes. A fix is a title plus a list of text edits.
- `lib/diag/codes.ml` registers every code with a title, and a test fails if a code has no `docs/errors/E####.md` page. `mori explain CODE` prints that page.
- The human renderer is Rust-style, with source snippets, carets and color on a TTY. The JSON renderer emits an array whose schema is written down in `docs/diagnostics.md` and kept stable.
- The parser uses recursive descent for items and statements and Pratt parsing for expressions, with the precedence table in `docs/grammar.md`.
- On an error it records an error node, skips to the next statement boundary or closing brace, and continues.
- Every AST node carries a span and a stable id, and doc comments attach to the item that follows them.
- Syntax from other languages gets a targeted hint with a fix, such as `<T>` generics (suggest `[T]`), `null` or `nil` (suggest `None`), and a missing `#` in interpolation.
- `mori parse FILE` prints the AST as an S-expression for golden tests.

**Gate:** every corpus file parses with zero errors, at least 30 cram tests show recovery and error codes on malformed input, and a QCheck property shows the parser never raises.

**Done 2026-12-09.** Deviations and notes:

- A diagnostic has a label for its primary span as well as labeled secondary spans. The human renderer lines carets up past tabs and wide characters such as 森, and shows invalid bytes as U+FFFD. Color follows the terminal and `NO_COLOR`. The JSON schema is in `docs/diagnostics.md`, and `mori parse --json` prints it.
- `mori explain` prints pages embedded in the binary at build time, so it works wherever `mori` is installed. yojson joined the dependencies for the JSON renderer, as the locked defaults planned.
- The parser drives `Lexer.next` itself and relexes a `/` where an operand may start. `Tokens.all` and its guess are gone; `mori parse --tokens` prints the tokens the parser read, with only the lexer's diagnostics.
- Binary operators use precedence climbing over the grammar's table, which is Pratt parsing without prefix tables. Prefix operators, `**` and postfix forms have their own functions. `**`'s right side may be negated, as in Python: `2 ** -1`.
- A block's parameters are found by trying to read the first line as patterns before `->`, and backing out if that fails. Error suppression keeps one mistake from echoing: after a syntax error, others are held back until the parser reaches the end of a statement or a list separator. An unclosed bracket is always reported.
- Codes E0017 to E0038 are syntax errors, each with a page and a cram test. Hints with fixes cover `<T>` and `Map<K, List<V>>`, `=>` in arms and blocks, `a >> b`, bare `..`, chained comparisons, `try x()?`, `=` in a condition, `else` on a new line, a first variant without `|`, `:` in a map literal, lowercase type names such as `int`, and unclosed brackets. Notes point `while` users to `for` and `a ? b : c` users to `if`.
- `null` and `nil` (suggest `None`) and a missing `#` in interpolation wait for the resolver in M5. Both are legal syntax, `null` as a name and `"{name}"` as text, so only the resolver knows when a name is unbound and when `{name}` names a binding. A parser hint would mean reserving words or warning on valid strings.
- D0056 lets any keyword but `let` and `var` serve as a label: kv-store writes `on store: Ref[Store]` and http-retry `clock.sleep(for: wait)`.
- Items need not be on separate lines, because the grammar does not separate them; statements and match arms must be.
- A unit test applies the first fix of every diagnostic in a dozen snippets and checks that the result parses cleanly. The parser property runs 7,000 inputs: random bytes, token soup and corpus files with a few random edits. A cursor that stops advancing raises `Ice`, so a hang fails the property too.
- 33 `mori parse` cram cases show errors and recovery on malformed input, in five files, beside the lexer's; a sixth prints trees.

### M4 · Formatter

This milestone gives Mori one canonical layout, with no options.

- Use a Wadler-style document printer (the `pprint` library or a small one written in-house) with a 100-column limit.
- Attach each comment to its nearest node as leading or trailing trivia, so nothing is lost.
- `mori fmt` rewrites files, and `mori fmt --check` exits with code 1 if anything would change.

**Gate:** formatting is idempotent on the corpus, a formatted file parses to the same AST as the original (ignoring spans), every corpus file is committed formatted, and CI runs `mori fmt --check examples/`.

**Done 2026-12-10.** Deviations and notes:

- The printer is written in-house, in the style of Prettier's. Besides groups it has alternatives, which take the first layout whose first line fits, a fill for method chains, comments held until the end of a line, and verbatim lines for triple-quoted strings. pprint has none of the first three.
- Comments are not attached to nodes in a pass of their own. A cursor hands each comment to the node being printed, by position, as leading or trailing trivia, and a comment left over at the end raises `Ice`. Printing must follow source order, which the cursor checks.
- Literals print their source text, so `1_000`, `0xFF` and escapes stay as written. A triple-quoted string moves with its closing quotes, which leaves its value unchanged.
- `mori fmt` also takes directories, meaning every `.mori` file under them. `--check` lists the files that would change. A file with syntax errors is reported and left as it is, and the exit code is 1.
- The layout rules are in `docs/style.md`. The ones a reader might not guess: match arms line up `->` in runs, as gofmt aligns fields; a list that breaks puts one element per line, never several; `if`, block and `unsafe` bodies of one short statement stay on one line; a blank line in the source is kept, one at most, even inside a list.
- Formatting changed 12 of the 27 corpus files, and every tree stayed the same. Five statement `if`s, a `let ... else`, an `unsafe` body, two record types, a list and a pipeline joined onto one line. Two hand-packed lists went one element per line; http-retry keeps its three groups apart with blank lines. calc's arms line up, url-shortener's nested `match` starts on its arm's line, and bank-transfer's `|> Map.from_list` moved to a line of its own.
- The testing table's "generated ASTs" became generated programs. The formatter prints literals from source text, so it needs source, not a bare tree. Three QCheck properties format corpus files with random edits that still parse, with comments added, and with spaces and newlines added; they check the tree, every comment, idempotence, and that the layout depends only on the tree. A unit test checks the corpus is formatted; it stands in for the table's dune rule.

## M5–M6: meaning

### M5 · Names and modules

This milestone binds every name in the corpus to exactly one definition.

- One file is one module, named by its `module` header. A file without a header is a script.
- `import std/json` gives qualified access (`json.decode`), and `import std/http.{Request, Response}` brings names into scope. Imports resolve against `stdlib/` and the project's source directories.
- Scopes cover `let` and `var` bindings, pattern bindings, block parameters, `it`, and regex captures bound in match arms.
- `lib/syntax/regex.ml` parses regex syntax, rejects invalid patterns at compile time and extracts named captures. Matching itself waits for M7.
- Functions are keyed by name plus labels, and a call resolves to one labeled identity.
- `pub` controls visibility, opaque types can be constructed only inside their module, and `extend` blocks are visible only where imported.
- Shadowing is allowed in a nested block, but redefining a name in the same block is an error. This is a plan default; record it in `docs/decisions.md`.
- Unknown names, labels, fields and capture groups get did-you-mean suggestions with fixes.
- Two hints moved here from M3. An unbound `null` or `nil` suggests `None`, and a plain string such as `"{name}"` whose braces hold a binding in scope suggests `#{name}`.
- `mori query def FILE:LINE:COL` prints a name's definition site. It is the first query command.

**Gate:** the corpus resolves cleanly, and every resolution error code has a cram test showing its fix.

**Done 2026-12-11.** Deviations and notes:

- The standard library is Mori source in `stdlib/`, embedded in the binary (D0057). Built-ins have no bodies there, and only there. It declares what resolution reaches: types, constructors, constants, free functions and `fn T.name` functions. Methods, and the bodies of `Eq`, `Ord`, `Json`, `IntoResponse` and `Actor`, arrive with M6. The http `Method` variants and `Response.created`'s signature are guesses until a program needs more. At the M6 gate Josh kept them as stand-ins until Phase 4, with `Other(String)` added to `Method` (D0050).
- Writing the prelude surfaced three clashes, settled as decision records: D0058 builds `CallError` and `EvalError` on `ExitReason`, D0059 renames `PI` to the constant `pi`, and D0060 keeps `env`, `print` and `stdin` out of a script's functions. D0061 records the shadowing default. shapes, plugin-sandbox, the design and the README changed to match; no other corpus file did.
- `mori check` ships here, running the parser and the resolver, with `--json`; M6 adds types to it. `mori query` is a command group, with `def` its first subcommand.
- The regex parser runs in the lexer, as string escapes do, so `mori parse` reports bad patterns too (E0039, E0040). A plain `(...)` group is an error, since it would capture text no name can reach.
- Uses are keyed by file and the name's start offset rather than by node id, which also covers record puns, which have no node of their own. M6 reads bindings from `Program.uses`, type applications from `Program.type_apps`, and each module's visible extensions from `Program.visible_extensions`.
- What only types can decide waits for M6: methods and fields on values (so the design's `m.usr` capture error is M6's), two visible extensions adding one method, assignment to a `let` or to a captured `var` (D0043), a pattern's arity, and how many type arguments a generic takes. Capture names do get did-you-mean, as unknown names in a match arm.
- An `it` inside a block that declares parameters is the enclosing block's `it`, which D0009 allows: only nested blocks that both bind `it` conflict.
- D0037's header rule was first checked for imported modules only (E0056). At the M6 gate Josh chose to hold every file with a header to it, so bank-transfer, todo-cli and url-shortener renamed theirs.
- Warnings have their own numbering: W0001 is the `"{name}"` hint.
- Four codes have no fix, because no single edit is right: a private name (E0045; making it `pub` is the other module's decision), an import cycle (E0046), a name defined twice (E0047) and an opaque constructor outside its module (E0051). Their cram tests show the error and its notes. Josh agreed at the M6 gate that the error alone is enough. Every other resolution code's fix is applied by a unit test, which resolves the result again.
- A QCheck property deletes random spans of corpus files and checks the resolver never raises.

### M6 · Type checker

This is the largest milestone, so run it as eight steps with a commit and green tests after each.

1. **Core inference.** Base types, functions and let-polymorphism, using levels as OCaml's own checker does. Annotations are checked bidirectionally, and a public function without a full signature is an error.
2. **Data.** Nominal ADTs and records, constructors, field access, record update, `T?`, `Result`, and the `?`, `?.` and `??` operators.
3. **Patterns.** Exhaustiveness and redundancy using Maranget's algorithm from "Warnings for pattern matching". A catch-all arm over your own types draws a lint warning.
4. **Protocols.** Constraints such as `T: Ord`, impl resolution, the coherence rule and default methods. Record the chosen dictionaries for lowering.
5. **Mori features.** Labeled functions, trailing blocks, `it`, methods through `self`, `extend`, opaque types, typed regex captures and binary patterns.
6. **Built-ins that will later be user-extensible.** The checker validates the built-in sigils (`~d`, `~u`, `~v`) and generates the built-in derives (`Eq`, `Ord`, `Hash`, `Show`, `Json`) in OCaml. User-defined sigils and derives need `comptime`, which needs the M7 interpreter.
7. **Actors.** Handler signatures, `Ref[T]`, call versus cast, `send`, `try` returning `Result[T, CallError]`, `async` returning `Task[T]`, and message protocols. This is type checking only; the runtime arrives in M8.
8. **Holes.** `todo` reports its expected type and the in-scope values that fit, matching the example in `docs/design.md`.

`mori check FILE` and `mori check --json` ship here, along with `mori query type FILE:LINE:COL`.

**Gate:** every corpus program type-checks, every type error code has a negative cram test, and the hole report matches the design's example.

**Done 2026-12-12.** Deviations and notes:

- Eight commits, one per step. The checker runs in passes over every loaded module, the standard library's included: arities, declarations, signatures, protocols and impls, derives, actors, bodies, then holes. Its output is side tables keyed by definition id or by file and node id: each definition's scheme, each node's type, each declaration, and the evidence chosen for each protocol need, for lowering.
- Decision records D0062–D0069 settle what the design left open. D0062: a body without `->` returns `()`, so every function's signature is complete, which retires the plan's "public function without a full signature" error. D0063: directory handles. D0064: the protocols of the built-in types. D0065: a protocol need keeps a `let` from being generic. D0067: regex captures are typed fields. D0068: what `send`, `try` and `async` apply to. D0069: what a hole reports.
- D0066: methods of a generic type and of one instantiation (`extend List[Int]`), the lookup order, an integer literal receiver read as `Int`, and an expected type carried into a call. It changes D0013 and D0057; Josh approved it at the gate.
- The hole report matches the design's example except for one column of indentation that the design's hand-written example has. At first `Money.zero` was written `Money.zero()`, since the grammar had no namespace constants; at the gate Josh accepted `const T.name` (D0070), and the report now writes `Money.zero` as the design does. A hole is its own severity, `hole[H0001]`, and no error, so `mori check` passes. Diagnostics gained details, shown as `= heading: text` and under `details` in JSON.
- Step 6 names a `Hash` derive, but the design has no `Hash` protocol, so there is none. The built-in derives are `Eq`, `Ord`, `Show`, `Json` and `IntoResponse`.
- User-defined derives and sigils need `comptime`, so inventory's `comptime for field in T.fields` stays unchecked (typed as an error, which reports nothing) until M7.
- A `Regex` in a record field has unknown captures, and reading one through it is not checked (D0067).
- An actor's `State` is the record of its fields, and `on upgrade` takes no messages from a `Ref` (D0053). A `Ref[A]` converts to a `Ref[P]` for each protocol `A` declares, and to `Ref[Actor]`.
- The resolver gained what the checker reads: each protocol's `Self`, each generic type's parameters, the type each extension extends, each actor's `State`, and the locals visible at each `todo`. An `extend` member may omit its body at parse level; outside the standard library the resolver rejects that (E0052).
- The standard library gained the methods the corpus calls, on numbers, strings, bytes, lists, maps, ranges, options, results, regexes, tasks and the capabilities, and `extend List[Int]`-style methods such as `sum` and `join`.
- New codes: E0057–E0092, W0002 and W0003 (unreachable and catch-all arms), and H0001. Each has a page and a cram test, and each fix has a unit test that applies it and checks again.
- Every corpus program type-checks. The only report left is traffic-light's hole, which its comment promises.

## M7–M8: running code

### M7 · Core IR and interpreter

This milestone runs the first 17 corpus programs and prints their expected output.

- Core IR is a small typed language: `let`, lambdas, application with labels resolved to positions, constructors, records, literals, primitives, decision-tree `match` and actor operations.
- Lowering desugars pipes, methods, `?`, `?.`, `??`, `let ... else`, postfix guards, `for` loops, interpolation, record update, trailing blocks and `var` updates such as `xs[i] = v`.
- Patterns compile to decision trees, following Maranget's "Compiling pattern matching to good decision trees".
- `mori dump core FILE` prints Core for golden tests.
- The interpreter walks Core with an environment. Mori's `Int` is 64-bit but OCaml's native `int` is 63-bit, so use `Int64` with checked arithmetic.
- The prelude is written in Mori where possible, in `stdlib/prelude.mori`, with OCaml primitives underneath. It provides `Option`, `Result`, `List`, an insertion-ordered persistent `Map`, and string helpers such as `is_empty`.
- Use `zarith` for `BigInt` and `Decimal`. For regex matching, use the `re` library if it covers named groups and the grammar's regex syntax; otherwise bind PCRE2 in `native/`.
- `env` provides `fs`, `stdio`, `clock`, `random` and `vars`, with attenuation such as `dir(...)` and `read_only()`. `net` waits for Phase 4.
- `comptime` functions run on the interpreter during checking, which enables user-defined sigils.
- A panic, overflow or out-of-bounds index crashes with a Mori stack trace that points at source spans.
- `mori run FILE` runs programs and scripts. `mori test` runs `test` blocks, `forall` over built-in types, and the examples in doc comments.
- Consider doing some benchmarks to test and compare interpreter performance: https://github.com/bddicken/languages

**Gate:** every program marked M7 matches its `.out` file, `mori test` passes on list-props, and crash traces point at the right spans.

**Done 2026-12-13.** Deviations and notes:
- Lowering starts from a script's statements or a module's `main` and lowers each definition and dictionary the first time something uses it. Patterns compile to Maranget decision trees whose shared arms become join points, so no arm is copied. The interpreter compiles Core to OCaml closures over frame slots. D0071 records what a dictionary holds: `Eq` and `Ord` compare structurally and their dictionaries are empty, and `Show`'s carries a hidden `debug` that quotes strings inside other values.
- At the gate every prelude function was an OCaml primitive. After it, as Josh asked, the ones that are a match or two moved into Mori: `Option.map` and `ok_or`, `Result.map`, `map_err` and `all`, the `is_empty` methods, `Map.get(_:default:)` and `contains_key`, `String.strip_suffix` and `pad_right`. What loops over a collection, and `min` and `max`, which inner loops call, stay primitives. A unit test lists each standard-library built-in with no primitive. What remains belongs to M8 (tasks, links, monitors), Phase 2 (supervisors, simulation, `Mori.eval`), Phase 3 (the C types) and Phase 4 (`Net`, std/http). `Random.string`, `Clock.now`, `Clock.sleep` and `String.to_duration` were missing until the benchmarks and that test found them.
- The comptime phase runs after a clean type check, in `mori check`, `run` and `test`: comptime calls (D0033), user sigils (D0024) and constants (D0052) run on the interpreter, and their values become Core data in the program. New codes: E0094 (a comptime argument that is not a constant) and E0095 (code that fails while compiling). The prelude's sigils (`~u`, `~v`, `~d`) make their values at run time from text the checker already accepted.
- User derives (D0034) expand in the resolver into ordinary impls, one copy per type and one per field of each `comptime for`, each in a file of its own over the derive's text, so their diagnostics move to the `derive(P)` that asked. New codes: E0096 (a derive over the fields of a type that is not a record), E0097 (`derive(P)` when nothing derives `P`) and E0098 (`comptime for` anywhere else).
- `Decimal` and `BigInt` run on zarith, which adds GMP as a system dependency through conf-gmp. D0072 sets a `Decimal` result's places, ends division at 20 places, and rounds half to even. The clock uses OCaml's unix library, and an `Instant` counts wall-clock time from the start of the run.
- std/fs's `FsError` has a written `Show` rather than a derived one, since todo-cli's output shows it as a sentence.
- A variant type had no JSON form, though the prelude's `Result` derives `Json`. D0074 gives it serde's externally tagged form, and an opaque type its value's form; Josh accepted it at the gate.
- Crash traces list each call the crash was inside, innermost first, with the function each line is in. A block that a built-in calls back is traced to the built-in's call, and recursion collapses to one line with a count. D0073 caps a process at a million open calls, since OCaml scans the whole stack at each minor collection and endless recursion took minutes to fail.
- `mori test` prints D0039's report. `forall` draws 100 cases from a SplitMix64 seed taken from the test's name and shrinks a failure. E0093 refuses a `forall` over a type with no generator.
- bench/ ports bddicken/languages' fibonacci, loops and levenshtein (bench/README.md). At the gate calls and arithmetic ran about 3 times slower than CPython 3.14; after it, at Josh's request, the evaluator was tuned until they ran as fast (an `Int` that fits in 63 bits became an unboxed OCaml `int`, with 64-bit overflow unchanged). At the gate a list update, an append or `Map.set` copied the whole collection and a `Map` found a key by a linear scan; after the gate, with Josh's agreement, lists became persistent vectors (32-way radix tries with a tail) and maps an insertion-ordered vector of entries indexed by a balanced tree, so each update or lookup is O(log n), as the plan's "persistent Map" intended.

### M8 · Minimal actors

This milestone runs the four actor programs on a single-threaded scheduler, which tests the "objects are actors" bet on real code.

- `spawn` creates a fiber using OCaml 5 effect handlers. A round-robin scheduler gives each actor a FIFO mailbox.
- Effects cover send, call (suspend until the reply or a timeout), receive and yield. The interpreter yields every N reductions so a busy actor cannot starve the rest.
- Cast, call (default timeout 5 s), `send`, `try`, `async` and `Task.await_all` behave as the message table in `docs/design.md` says.
- A panic kills only its actor. A call to a dead actor crashes the caller, or returns `Err` under `try`. There are no supervisors yet, and a crash in `main` ends the program with a report naming the actor, message and span.
- Every scheduling choice goes through one function, so Phase 2 can feed it a seed for simulation testing.

**Gate:** the four M8 programs match their `.out` files, two runs of the same program produce identical output, and a test shows a crashed actor failing its caller's call while other actors keep running.

**Done 2026-12-14.** CI passed on the gate's commits. Deviations and notes:
- An actor lowers to its state's initializer and one function per handler, named by its message (`set(_:to:)`), so a `Ref` to a protocol reaches whichever actor it refers to. The state is the `State` record (D0053), and a handler is a `var self` method of it (D0029) that also takes the header's values. A private function is one too, so traffic-light's `catch_up()` calling itself stays a tail call (D0020). Core gains `Spawn` and `Send`, and a program lists its actors.
- The scheduler uses one effect, `Suspend`, which parks a process until something wakes it: a reply, a message, a timer or a manual clock. Each process keeps its own record of calls, so a crash in an actor traces that actor's calls. A process yields after 2,000 calls and loop steps, which cost within 2% on the benchmarks. `pick` is the one place a scheduling choice is made.
- D0081, which Josh approved at the gate, settles what D0041 left open: calls still in a crashed actor's mailbox fail with its crash's reason, calls sent after it ended fail with `stopped`, and casts to it are dropped. A call's 5 s run from when it is sent. An actor makes its state in its own process, after `spawn` returns. It also fixes the crash report's wording, shows a `Ref` as `Store#2`, and says how std/time's `ManualClock` and `Clock.sleep` behave.
- The prelude derived `Show` for `CallError` and `ExitReason`, which would print `Ended(Crashed("..."))`; D0041 and D0058 say `crashed: REASON`, which kv-store's output needs, so both now have a written `Show`.
- `Clock.sleep` now waits only its own process. On a manual clock it waits until another process advances the clock, and a sleep nothing can end crashes rather than hangs.
- Timeouts are real time, so the 5 s case is tested by a unit test that gives calls a shorter deadline (`Rt.create ~call_timeout`).
- Not done: `link`, `monitor` and `demonitor`. M7's notes said they belonged to M8, but this plan's scope puts links and monitors in Phase 2 with supervisors, and only chat-room uses them; Josh agreed at the gate. D0077's idea of letting a block that stays inside a handler call a private function is not done either.
- Found after the gate: showing an `Instant` or `Bytes` was an internal error, since D0064 gave both a `Show` the interpreter lacked. D0082, which Josh chose, takes `Show` from `Instant` and shows `Bytes` as their literal, and the built-ins test now checks every built-in impl has its primitives.

## Phase 2: actors and capabilities

The design's Phase 2 is "scheduler, typed protocols, links, monitors and supervisors; capability checking, script mode and seeded simulation tests", with the gate "the URL shortener runs, and a planted race reproduces from its seed". The foundation already built part of it: typed protocols (M6), the single-threaded scheduler (M8), script mode (D0060), and capability checking, which holds by construction because a function reaches IO only through capability values it was handed and only a script's top-level statements see `env`. Phase 2 builds the rest, plus the two places authority is narrowed at run time: `Mori.eval`'s grants and `Net.only`.

The work stays in the interpreter. Core gains only what a feature needs, and stays backend-neutral for Phase 3.

### Scope Josh settled at the M9 gate

Two questions conflicted with what the foundation recorded. Josh answered both at the M9 gate.

| Question | The conflict | Josh's answer |
| --- | --- | --- |
| Does the URL shortener run in Phase 2? | The design's Phase 2 gate says so. The corpus marks url-shortener `requires: phase4`, and this plan's foundation scope puts the networking stdlib in Phase 4. | Yes, as M12: exactly D0050's surface over local sockets, which also runs http-retry. It is the first test of blocking IO inside cheap processes, the design's answer to function coloring. The full std/http design stays in Phase 4. |
| Does the interpreter get the M:N scheduler? | The foundation scope names "the M:N scheduler (Phase 2)". The design's Phase 2 bullet says only "scheduler". | No. It moves to Phase 3's native runtime, which must build work stealing in C anyway. A multicore interpreter would mean making every mutable runtime record domain-safe in code Phase 3 replaces, and simulation needs one thread regardless. `pick` stays the seam. |

### M9 · Seeded scheduler and simulation tests

This milestone makes every interleaving of a test reproducible from a seed.

- Every scheduling choice goes through `pick` already. A plain `mori run` keeps M8's order, the process that became ready first. A simulated run draws each choice from SplitMix64: which ready process runs next, and how many calls and loop steps its slice lasts, so preemption lands at different points.
- `simulate(runs:)` runs its body that many times, each in a fresh scheduler seeded from the test's name and the run's number (D0048). The actors a run spawns stop when its body returns, and the next run numbers refs from 1 again.
- A simulated run never reads the real clock. `sim.clock`, call deadlines and sleeps use simulated time, which jumps to the next deadline when every process waits, so a timeout repeats too.
- `sim.settle()` returns once every other process in the run is idle with an empty mailbox.
- A failed assertion fails the test, and the report names the run's seed. `mori test --seed S` replays that run alone, with the same choices, so its output is byte for byte the same.
- Crash reports from simulated runs are held back and printed under a failing run's report, so 200 runs that crash on purpose do not flood standard error.

**Gate:** a planted race (clients doing a read, then a write, through a counter actor) fails under some seed within 100 runs; its report names the seed; `mori test --seed S` replays it with identical output; the race-free version passes 1,000 runs; two runs of `mori test` print the same report; and the M8 programs' output is unchanged.

**Done 2026-12-14.** CI passed on the gate's commits. Deviations and notes:
- D0083, which Josh approved at the gate, settles what D0048 left open. The seed chooses which ready process runs next and how long its slice lasts, half the time 1 to 8 steps. A message still reaches its mailbox when sent, so simulation varies the order processes run in and where they are preempted, not how long messages travel. Every clock but a manual one reads the run's clock, which starts at zero and jumps to the next timer when no process is ready; call deadlines use it too, so timeouts repeat. `settle()` returns once no other process is ready and no timer is pending.
- `Sim` became the record `{ clock: Clock }`, since the prelude declared it with no fields and the design's `sim.clock` did not check.
- `mori test --seed S` makes every `simulate` in the files run once with `S`; other tests run as usual. A failing run adds `in run 26 of 100 (seed …); mori test --seed … replays it` to the crash's message, and its actors' crash reports, held while it ran, go to standard error. A passing run's reports are dropped, so tests that crash actors on purpose stay quiet.
- A `Ref` carries its run's number. Sending to an actor spawned outside a simulated run crashes the sender rather than hanging, and refs of different runs never compare equal.
- The planted race is in `test/cram/simulate.t`. The plain scheduler's order hides it; under simulation about one seed in eleven exposes it, first at run 26 of 100.
- SplitMix64 and the FNV-1a seed moved out of `Forall` into `Splitmix`, which both use.
- CI's first run failed: it runs cram tests under dash, which has no `<(...)`, and its cmdliner words a usage error differently. The test now compares through files and checks only the seed error's own message.

### M10 · Links, monitors and supervisors

This milestone carries crashes to whoever needs to know, as D0047 says, and runs chat-room.

- `link`, `monitor` and `demonitor` are primitives. A monitored actor's end arrives as a `down(watch:reason:)` message, and a link crashes the other end with the same reason. Links and monitors belong to one life of an actor.
- std/supervisor's `Supervisor` is a built-in actor whose handlers are OCaml. It links to its children and restarts a crashed one in place: the same `Ref` and mailbox, the same header arguments, every `state` initializer run again. Calls queued for the crashed life reach the new one, which amends D0081.
- `OneForOne`, `OneForAll` and `RestForOne` behave as in Erlang. More than 3 restarts within 5 seconds crash the supervisor, and so its children; under simulation the 5 seconds are simulated time.

**Gate:** chat-room's `mori test` output matches its `.out` with `requires: phase2` removed; cram tests show a link crashing each end, a link to an ended actor, `down` with each reason, `demonitor`, each strategy, the restart limit, a queued call reaching the restarted actor, and a signal from an old life's link being dropped.

**Done 2026-12-14.** CI passed on the gate's commits. Deviations and notes:
- D0084, which Josh approved at the gate, settles what D0047 left open. Links, monitors and supervisors act when the crash happens, in the process that crashed, so a supervised actor is never seen ended and a message sent to it after a crash waits for its next life. A link carries `Stopped` as well as crashes, so a sibling that `OneForAll` restarts takes its linked helpers with it. The siblings a strategy restarts end with `Stopped`, and each crash a supervisor acts on counts one restart.
- `Supervisor.start` takes its children before it returns, and a supervisor restarted by its own does the same in the process whose crash restarted it. The first version took them in the supervisor's own process, as D0081 has every actor make its state, and the cram tests caught the gap that left: a crash right after `Supervisor.start` failed the calls queued for the child, and a supervisor tree refused calls to a child until the restarted supervisor next ran.
- A process carries the number of its life. Each task, timer and link records the life it belongs to, and the scheduler drops what an ended life left waiting rather than resuming it. Actors' lives moved out of `Sched` into `Life`, which `Sched` knows nothing of.
- `Monitor` is a runtime value of its own, shown as `Monitor#1`, and `monitor` crashes a caller that cannot take `down`, such as the main program.
- chat-room's four tests pass 200 runs each, as its `.out` says, and 5,000 each in a scratch copy, in a third of a second. `test/cram/run-links.t` shows the gate's cases on the plain scheduler.

### M11 · Sandboxed evaluation

This milestone runs untrusted scripts with only the capabilities granted to them, as D0049 says.

- `Mori.eval[T]` checks its code as a script in which `env` holds only the granted capabilities, and `print` and `stdin` exist only when `Stdio` is granted. Problems come back as `Rejected`, with lines counted from the start of the code. An ungranted capability and a last statement of the wrong type get messages of their own, as plugin-sandbox's output shows.
- Lowering passes `T` to the runtime, so the check can compare the script's type with it.
- The script runs in a process of its own, and `eval` waits for it. A crash comes back as `Failed(reason)`. The actors it spawned stop when it ends.
- Reductions are the calls and loop steps the slice already counts. How bytes are counted needs a decision record: OCaml's heap is shared, so live memory per process is out of reach until Phase 3's per-actor heaps. The likely answer is the words the plugin's process allocates, read from the GC's counters around each of its slices.

**Gate:** plugin-sandbox's output matches its `.out` with `requires: phase2` removed, and cram tests cover each `EvalError`, each grant, both budgets, and a plugin whose actors stop with it.

**Done 2026-12-15.** CI passed on the gate's commits. Deviations and notes:
- D0085, which Josh approved at the gate, settles what D0049 left open. A plugin imports only `std/` modules, and a `Dir` grant is `env.dir`, since `Env` has no field for one directory. A type in `T` that the plugin cannot name fits only a value of every type, such as `None`. The plugin's check runs in its own process, so compile-time code spends its budget, and everything it spawns stops when it ends or when its caller's life does.
- Bytes are sampled with `Gc.Memprof` rather than counted as the words a plugin allocates, as this section first suggested. plugin-sandbox's `spin` allocates about 64 bytes a step, so counting allocation would stop it after about 250,000 of the million reductions its `.out` shows. A sample counts while the plugin keeps its block, so young garbage is free.
- Checking and lowering moved from `bin/` into `Pipeline`, which `mori check` and `Mori.eval` share. `Comptime.run` takes the evaluator's `load` as an argument, so `Eval` can reach the checker without a cycle.
- `mori check --plugin`, with `--grant` and `--returns TYPE`, checks a file as `Mori.eval` would, so E0103 and E0104 have cram tests without a host. `Range.fold` joined the prelude, as `docs/coverage.md` already promised, for plugin-sandbox's factorial plugin.
- `test/cram/run-eval.t` shows the gate's cases, and `test/cram/check-plugin.t` the two new errors.
- Left open: `Grant`'s `Dir(fs.Dir)` takes a `Dir[ReadWrite]`, so a host cannot grant a read-only directory. Josh suggests explicit read and write directories, as separate grants and perhaps lists of each; that change to D0049 needs a decision record.
- After the gate, D0086 closed three of the budget's gaps that D0085 names. Primitives whose size an argument gives charge it before building, a memory sample over budget ends the slice at once, compile-time code's memory counts, and `Mori.eval`'s `T` cannot hold a function (E0105).
- After the M11 review, D0087, which Josh approved, settles a call's reply against its deadline when it comes. A reply after the deadline is dropped even if the caller has not awaited yet, so a call's outcome no longer depends on when its task is awaited.
- The review's other findings, and its usability suggestions, are fixed. The review was removed once they landed; it stays in the history at [`69fa27f`](https://github.com/YoCodingJosh/mori/tree/69fa27f90d88667a33d728b306d25020e05e78396f7c15972a2a10ece8a1c7da/docs/reviews/m11), with the commits for each finding. D0091 makes a script that ends on a cast warning W0005. Josh approved the three records they needed: D0088 makes `return` outside a function or block an error (E0106), D0089 keeps tasks and monitors to their own run as D0083 keeps refs, and D0090 refuses a JSON key spelled twice and reads a `Decimal`'s exponent exactly.

### M12 · The HTTP surface and the URL shortener

- `Net`, `Net.only(hosts:)`, and std/http's `Server` and `Client` as D0050 declares them, over Unix sockets in OCaml, with no TLS. The scheduler's idle wait becomes a `select` over the sockets processes wait on.
- Each request runs its handler in a process of its own. `Url.parse`, `json.decode[T]` and the `IntoResponse` derive get the runtime they still lack.

**Gate:** url-shortener and http-retry match their `.out` files with `requires: phase4` removed.

**Done 2026-12-16.** CI passed on the gate's commits. Deviations and notes:
- D0092, which Josh approved at the gate, settles what D0050 left open. A server listens on the loopback address only, so its `Net` must reach `localhost`, and each connection gets a process of its own that answers one request over HTTP/1.1 without TLS. A handler that crashes ends only its request, and the client gets 500. `Response` gains its headers, `http.Error` gains `Failed(String)`, and `Status` and `Error` show through written impls. A request without a timeout waits as long as the server takes.
- The scheduler's idle wait is a `select` over the sockets processes wait on, bounded by the next timer, and while any process waits on one it polls before each choice. A socket belongs to a process and closes when its life or its run ends, so a plugin's server stops with the plugin. Looking up a host blocks every process.
- A simulated run cannot use the network, since real timing would break its replay: starting a server or sending a request there crashes.
- `Url.parse` and `json.decode[T]` already ran, so only the `IntoResponse` derive needed lowering. A derived `IntoResponse`'s type parameters now need `Show`, which its answer uses, rather than `IntoResponse`, which reached an internal error.
- The formatting property test found that a comment inside a chain broken one call per line moved a line down on every format, once removing the `requires` lines shifted its random cases. That fix is its own commit.
- `test/cram/run-http.t` shows the runtime's cases, and `test/unit/http_wire_test.ml` the wire format.
- Left open: Josh suggests a simulated network, so that `simulate` can run servers and clients from a seed rather than refusing them. It needs a decision record of its own.

### Phase 2 gate

Every corpus program but zlib-crc runs and matches its `.out`, a planted race reproduces from its seed, and CI is green.

**Passed 2026-12-16.** zlib-crc is the only program still marked `requires:`, and `test/cram/run-corpus.t` runs the other 25. M9's planted race in `test/cram/simulate.t` replays from its seed, and CI passed on `c8bb37a`. The design's own gate, "the URL shortener runs, and a planted race reproduces from its seed", is part of this one.

## Phase 3: native backend

The design's Phase 3 is "Mori IR with Perceus reference counting, then C code generation and the M:N scheduler. C FFI, bindgen, unsafe blocks and release builds", with the gate "a benchmark set runs within 3x of equivalent C". `mori build` lowers a program to C and compiles it with the system's C compiler, and the binary runs without OCaml.

The interpreter stays. It is the design's dev tier without the bytecode, and it still runs `mori run`, `mori test` and every simulation. Both tiers start from Core, so a built binary must print what `mori run` prints, and a differential test checks that over the corpus and the benchmarks. Core stays backend-neutral: what only the C backend needs happens below it.

A new stage, `lib/native`, sits beside `lib/interp` after `lib/core` and imports neither. It lifts closures to top-level functions, inserts reference counting and emits C. The runtime that the C links against is C11 in `runtime/`, and `mori` carries its sources inside the binary, as it carries the error pages for `mori explain`, so the toolchain stays one file.

### Scope Josh settled at the M13 gate

Five questions changed what Phase 3 promises. Josh took each recommendation at the M13 gate.

| Question | The conflict | Josh's answer |
| --- | --- | --- |
| How much of the corpus must run natively? | The design's gate names only benchmarks, but it also promises both tiers behave the same. 13 of the 26 programs use regex, and others need JSON, `Decimal`, `BigInt` or HTTP, which the interpreter takes from OCaml libraries. The design puts "standard library for http, json, regex and time" in Phase 4. | Every program but plugin-sandbox, as M15 to M18's gates. The corpus is the only broad check that the tiers agree, and porting what it uses is much less than Phase 4's standard library. Regexes are literals the checker already parses, so the backend compiles each to C and needs no regex library. |
| Can a native binary call `Mori.eval`? | D0049 says the C backend must embed the checker and interpreter, and both are OCaml. | Not in Phase 3. `mori build` rejects a program that calls it and suggests `mori run`. Linking the front end in through OCaml's `-output-obj` would work, but it would put a tracing GC into binaries the design promises have none. |
| Does the dev tier get a bytecode VM? | The design's dev tier is a bytecode VM with a REPL and hot reload. Phase 3's list does not name it. | No. The tree-walking interpreter stays the dev tier until hot reload needs more. |
| Does native code run simulations? | `simulate` replays a seed only on one thread with simulated time. | No. `mori test` keeps running on the interpreter. The native scheduler keeps a `pick` seam, as the interpreter's does, so seeded native runs can come later. |
| May the runtime be C? | CLAUDE.md allows C in `native/` only for standard-library performance or FFI, and only with a decision record. | Yes, as D0093 records. The runtime is the target's, not the compiler's, so it lives in `runtime/` and `native/` stays for the compiler's own stubs. Josh's M9 answer already puts work stealing in C. C++ and Rust may join it when a need arises. |

### M13 · Reference counting and C for the pure core

This milestone builds the backend end to end for programs with one process that need only numbers, strings, lists, ranges and the types they declare.

- `lib/native` lifts each lambda to a top-level function of its captured values, turns join points into labels and self tail calls into jumps (D0020), and emits one C file.
- Reference counting follows Perceus: each value is dropped right after its last use, a branch drops what it leaves unused, and a `var`'s old value is dropped when it is assigned. Reuse and borrowing wait for M14.
- A value is one machine word. An `Int` that fits in 63 bits is tagged, as in the interpreter, and anything else points to a block whose header holds its count and tag. Records, tuples, constructors and closures are blocks of fields; a list is a counted array, which an update changes in place when nothing else holds it.
- The runtime counts live blocks, and a test build checks that none is left when the program ends. CI builds the native tests with AddressSanitizer and UndefinedBehaviorSanitizer.
- Overflow, division by zero and `panic` crash with the interpreter's message on standard error. With one process, a crash ends the program.
- `mori build FILE` writes the C and the runtime to a temporary directory and compiles them with `$CC`, or `cc`. `--emit-c` prints the generated C. A program that uses something the backend lacks gets a diagnostic naming it, never a C compiler error.

**Gate:** fibonacci, loops and levenshtein, and hello, shapes and game-of-life, print the same built as run; their binaries free every block; the sanitizers report nothing; and a program using a missing primitive gets the new diagnostic.

**Done 2026-12-16.** CI passed on `570b3d2`, the sanitizer pass included. Deviations and notes:
- Josh accepted D0093 and D0094 at the gate. D0093 puts the runtime in `runtime/`, C11 with GNU extensions, and CLAUDE.md's rule on native code now says so; `mori` carries its sources and writes them beside the program's C. D0094 records Nir, the value representation, the counting, crashes, the stack, E0108 and the build command's options.
- `test/cram/build.t` builds the six gate programs with `--check-leaks`, so a block left at the end fails it, and CI runs it a second time with AddressSanitizer and UBSan in `$CFLAGS`. Three larger differential programs, covering records, variants, protocols, closures, `var`s in loops, early returns and `?`, matched under the sanitizers too, but are not committed.
- Within a closure's code the closure and its captured values are borrowed, and the prim table says which arguments a primitive consumes. Both were needed to keep `a[i] += x` in place. Inferred borrowing of parameters still waits for M14.
- A crash prints only its innermost place, and stack overflow is the stack's 1 GiB, not D0073's million calls. Both are D0094's.
- E0108 groups primitives by family: regexes, maps, JSON, time, the network, files, actors. A use inside the standard library or a derived method is reported where the program reached it. Of the 26 corpus programs, hello, shapes and game-of-life build, and chat-room and list-props have nothing to run. Twenty get E0108, mostly for regexes, maps, JSON, `Decimal`, time or actors, which M15 and M17 plan. zlib-crc reaches an internal error while lowering, as it does under `mori run`, until M16 gives `extern` functions code.
- fibonacci(37) takes 0.15 s built, against 1.97 s in the tuned interpreter. The benchmark gate is M14's.
- `mori dump native FILE` prints the Nir after counting, for golden tests, and `--emit-c` prints the C. `Run_command.checked` now returns what resolving found, which `mori build` reads to tell the standard library's files apart.

### M14 · Reuse and the benchmark gate

- Perceus reuse: a match that takes apart a value nothing else holds builds its result in the same memory. Drops are specialized by constructor, so freeing a cell does not ask its type.
- Parameters a function only reads are borrowed, so passing a list down a recursion costs no count.
- `bench/c/` holds a C version of each of the three CPU benchmarks, written as plainly as the Mori, and the bench README gains a column for `mori build`.

**Gate:** each CPU benchmark's binary runs within 3× of its C version at `-O2`, on Linux, measured as the README measures; the M13 gate still holds.

**Done 2026-12-17.** CI passed on `c9f1a20`, the sanitizer pass included. Josh accepted D0095 and D0096 at the gate, then D0097. `mori build` now compiles its C at `-O3` (D0095), which settles fibonacci, and D0097 took levenshtein's 60-word row from 3.0 to 3.1× to 2.4 to 2.6×. Deviations and notes:
- Built: Perceus reuse with drops specialized at each reset, and inferred borrowed parameters (D0096); `bench/c/`; and the README's `mori build` section. Not in the bullets but needed for the gate: an `Int` the types know is a plain `int64_t` in the C, with overflow still checked, a pass that drops what nothing uses, and a crash that ends with `_exit` (D0095).
- Against C at `-O2`: fibonacci runs at 1.5×, loops at 1.1×, and levenshtein at 2.2× on all 88 words and 2.4 to 2.6× on the first 60 (15.1 to 16.2 ms against 6.3 to 6.4 ms, the best of thirty runs). A list now records when it holds no block, which took about 5% off levenshtein. At `-O2` fibonacci ran at 3.4×: gcc turns the C version's unchecked `+` into an accumulator loop, which checked arithmetic forbids, and at `-O3` it inlines the checked recursion into itself instead.
- levenshtein's gap was not its bounds checks, which cost about 5%. gcc keeps `curr[j - 1]` in a register for the C, but gives up on a loop with a call in it or with anything that can leave the loop between that read and the write: a bounds check, the check that a result fits in 63 bits, the path for a wide `Int`. D0097 writes such a loop twice, with one test as it starts choosing a copy without those checks, and gcc now keeps the value in a register. Copying and freeing a row each pass is about a tenth of the time.
- The M13 gate still holds: build.t runs the gate programs with `--check-leaks`, and with AddressSanitizer and UBSan.
- Left for later: a `while` loop, a loop over a list's elements and an outer loop get no fast copy (D0097); levenshtein still copies a row each pass where the C swaps two; and a field read in another branch than its reset's is still counted (D0096).

### M15 · The standard library in C

- The prelude's primitives that single-process corpus programs use: strings and bytes, maps, `show` and the derives, `Decimal`, `BigInt`, JSON, files, `env` and standard input.
- Each regex literal compiles to a C matcher at build time.
- A crash prints the calls it was inside, shaped as D0073 shapes the interpreter's.

**Gate:** every corpus program with one process gives its `.out` built as run.

**Done 2026-12-18.** CI passed on `bca0853`, the sanitizer pass included. Josh approved D0098–D0101 at the M15 gate, and D0102 and D0103 after the review. Deviations and notes:
- [build-corpus.t](test/cram/build-corpus.t) compares the 16 single-process executables with `mori run` and their `.out` files, with leak checks on. The two libraries stay on `mori test`. The scope settled at M13 leaves zlib-crc for M16, actors and HTTP for M17 and M18, and plugin-sandbox on the interpreter.
- The C runtime now covers the prelude operations above, the date, URL and version sigils, and binary literals and patterns. A binary layout records a length bound earlier in the pattern by its position in the result tuple. JSON decoding keeps the original number text for exact conversions (D0090).
- D0098 specifies powers of sized integers and Decimals. D0099 settles how maps handle equal keys. They keep the first position and the last key.
- The compiler translates regexes to static instructions for the C runtime (D0100). Both tiers use the same translation of UTF-8 classes. The native runtime keeps source locations on a call stack to print D0073 traces (D0101).
- `dune build @test/cram/native` runs the native suite. CI repeats it with AddressSanitizer and UBSan.
- The review after the gate found that a regex could split a UTF-8 character, since both tiers kept the `re` library's Latin-1 word bytes and case folding and stepped one byte after an empty match. D0102 makes `\w`, `\b` and `i` ASCII-only and keeps every match between scalar values. The interpreter now runs the compiled program on an OCaml port of the runtime's VM, and `re` is only a test's reference.
- The trace stack costs each call a load and three stores. That makes fibonacci about 30% slower built and loop-heavy code barely slower, and the bench README's figures include it.
- levenshtein's 60-word row slowed from 15.1 to 18.2 ms built, the best of thirty, in `71cb6e0`, 2.9× C: after `main`'s loops changed shape, gcc judged the fast copy of its inner loop cold and stopped keeping the last cell written in a register. Marking the copy's test likely brought it back to 16.1 ms, 2.5× C.

### M16 · FFI and release builds

- `extern "C"` and `unsafe` as D0054 settles them: the C types, `Ptr[T]`, `bytes.ptr()`, and linking each `from` library. `mori run` on a program with `extern` says it needs `mori build`.
- `mori bindgen header.h` writes declarations for the functions whose types it can map and lists those it skipped.
- `mori build --release` optimizes and strips `dbg`; overflow checks stay.

**Gate:** zlib-crc's binary gives its `.out` with `requires: phase3` removed, and `mori bindgen` on `zlib.h` writes the declaration zlib-crc shows.

**Done 2026-12-19.** CI passed on `ef041e2`, the sanitizer pass included. Josh approved D0104–D0106 at the gate. Deviations and notes:
- [build-corpus.t](test/cram/build-corpus.t) builds zlib-crc with leak checks on and runs it with an empty environment. [bindgen.t](test/cram/bindgen.t) finds `zlib.h` through `cc -E` and checks the `crc32` line. No corpus program has a `requires:` marker now.
- D0104 makes a C function something you can only call: used as a value it is E0111, even inside `unsafe`, which is stricter than D0054. The interpreter refuses C in `mori run`, `mori test`, comptime code and `Mori.eval` (E0113), so a program that calls C runs only built. `bytes.ptr()` is the `Bytes` value itself, so the bytes live as long as the pointer.
- Built programs call each C function through a wrapper whose declaration is bound to the symbol by an `asm` label, so `strlen` does not clash with the runtime's headers. Each `from` library is linked once, before `-lm`.
- D0105: `--release` keeps each `dbg` call's value and prints nothing, and keeps overflow checks and crash traces. It also has the linker drop unused sections and strip symbols, which takes binaries from 145 KiB to about 25 KiB at the same speed. `-flto` made levenshtein 15 to 23% slower, so it stays off. macOS's `-dead_strip` is untested.
- D0106: `mori bindgen` preprocesses with `$CC -E`, writes only the functions the named header itself declares, and lists the rest with a reason. It skips a function taking a pointer C could write through. glibc's `math.h` gives none, because it declares its functions in a header it includes. Its output passes `mori check` and `mori fmt --check` on each system header tried, with gcc and clang. The new `lib/bindgen` depends only on `syntax`.
- `pub extern "C"` parsed but made nothing public, since C functions were private to their module. D0109 since makes the block's functions public, as Josh decided after M17.

### M17 · Native actors on one thread

- Each process runs on a stack of its own with a guard page, and switching between them is a few instructions of assembly for x86-64 and arm64. A process that waits parks; its thread runs another, so no function is colored.
- The generated code counts reductions at calls and loop back edges, so a busy actor yields.
- Each actor owns its heap, so counts stay non-atomic. A message moves when the sender holds it alone and is copied otherwise.
- Mailboxes, calls and their deadlines, casts, tasks, links, monitors and supervisors behave as D0081, D0084 and D0087 settle them.

**Gate:** rate-limiter, kv-store, job-queue and traffic-light give their `.out` built as run, and so do built versions of the cases in `run-actors.t` and `run-links.t`.

**Done 2026-12-19.** CI passed on `7724047`, the sanitizer pass included. Josh approved D0107 and D0108 at the gate. Deviations and notes:
- [build-corpus.t](test/cram/build-corpus.t) builds the four gate programs with leak checks. [build-actors.t](test/cram/build-actors.t) and [build-links.t](test/cram/build-links.t) build every case of `run-actors.t` and `run-links.t` with leak checks, and compare output, errors and exit status with `mori run`. build-actors.t adds `kept`, which moves and copies records, lists, maps, closures, numbers and a Task between actors.
- D0107: each life of an actor gets a 256 MiB stack, reserved with `MAP_NORESERVE` above a guard page, and the main process stays on the 1 GiB thread stack. A process that waits switches straight to the next ready one. Only a program that spawns actors counts reductions, 2000 to a slice. On x86-64 such a program is compiled with `-fcf-protection=branch`, so the kernel never gives it a shadow stack. The arm64 switch and macOS are untested, since CI runs only on Ubuntu x86-64.
- In both tiers, an actor that never waited kept a sleeping process asleep for good, against design.md's promise that a busy actor cannot starve the rest. A slice's end now wakes the processes whose time has come before it looks for a ready one, and in `mori run` it polls ready sockets too. The `starve` case covers it in both tiers.
- D0108: a message, a reply, a spawn's header or a `down` moves the blocks the sender held alone and copies those it shares. A copy loses the sharing within a value, as Erlang's do. Tasks and capabilities cross as they are, and what a constant computes at run time is made static. A leak-checked build records each block's owner and fails a run whose process counts a block it does not own.
- A crash abandons its handler's frames and leaks what only they held. Leak-checked builds excuse it, and such a run ends without AddressSanitizer's leak check. A supervisor restarting a child that keeps crashing would build up memory; unwinding the frames, or an arena for each life, is left for later.
- Tasks and `ManualClock` are shared between processes, so M18 needs locks or atomic counts for them.

### M18 · The M:N scheduler and sockets

- One scheduler thread per core, each with its own run queue, stealing work when idle. Blocking FFI calls and name lookups run on a separate pool, as BEAM's dirty schedulers do.
- `Bytes` and `String` values large enough to share between actors carry atomic counts.
- Sockets wait in the platform's poller (epoll or kqueue), and std/http's server and client work as D0092 settles them.
- A program can keep an actor on the main thread, with its C calls, for libraries that must be called from one thread, as OpenGL and macOS windowing must. The blocking pool never runs those calls. A decision record settles how a program says so.

**Gate:** url-shortener and http-retry give their `.out` built; the actor programs give the same output on one thread and on all of them; a stress test of 100,000 actors messaging across threads is clean under ThreadSanitizer; and a C library that checks its thread sees every call from an actor kept on the main thread while other actors run on every core.

**Done 2026-12-20.** CI passed on `c427fac`, the sanitizer passes included: AddressSanitizer and UBSan over the native suite, and ThreadSanitizer over [build-stress.t](test/cram/build-stress.t) and [build-threads.t](test/cram/build-threads.t). Josh chose D0114's `blocking fn` and D0115's `MainThread` during the milestone, and approved D0110 to D0115 at the gate. Deviations and notes:
- D0110: sockets wait in epoll or kqueue, and std/http's server and client are C in the runtime. kqueue is woken through a pipe. [build-http.t](test/cram/build-http.t) covers the server and client built.
- D0111: a scheduler thread for each core, or `MORI_THREADS` of them, each with its own ready queue. An idle thread takes the oldest process of the longest queue. A process's runtime state sits at the top of its stack rather than in thread-local storage, so it moves with the process. Every process, the main one included, runs on a 1 GiB stack reserved with `MAP_NORESERVE`, replacing D0107's 256 MiB actor stacks and the main thread's stack. Before a crash spreads through links and supervisors, the other threads stop at a safe point.
- One runtime lock, which generated code never takes, guards the scheduler. It limits scaling: the stress test takes 0.2 s on one thread and 0.7 s on four. Finer locks are left for later.
- [build-actors.t](test/cram/build-actors.t), [build-links.t](test/cram/build-links.t) and build-http.t run each case on one thread and on four and compare the two. Seven cases whose output depends on which of two ready processes runs first, which the language does not promise, run on one thread only: cascade, late, busy, main-link, strategies, unsupervised and limit.
- Two corpus programs raced on several threads: rate-limiter moved its manual clock before the limiter had handled its casts, and traffic-light before its actor had read the clock at start. Each now makes one call first, and its output is unchanged. [build-corpus.t](test/cram/build-corpus.t) runs the actor programs on one thread and on all of them.
- D0112: a String or Bytes of 64 bytes or more that its sender keeps is shared with an atomic count rather than copied.
- D0113 and D0114: name lookups and `blocking fn` calls run on a pool of up to 64 threads. A call's record leaks if its process's life ends after the call returns and before the process resumes.
- D0115: an actor that declares `MainThread` runs only on the main thread, which also runs other processes, so a long slice or plain C call there delays it.
- ThreadSanitizer's own stack overflows near 200,000 frames, so build.t's deep recursion cannot run under it, and it needs the kernel's `vm.mmap_rnd_bits` narrowed to 28. CI runs it over the stress and thread tests only.
- Left for later: a `Server` record is never freed, a long plain C call delays a crash's cascade until it returns, and C cannot call back into Mori from a thread the runtime did not start. The arm64 switch and macOS remain untested, since CI runs only on Ubuntu x86-64.

### M19 · C libraries for games

A small game is the program that D0054 says structs, callbacks and writable buffers wait for. raylib passes its structs by value, event loops write into memory the caller gives them, and audio libraries call back. The design covers none of these, so each needs a decision record that Josh approves before its work starts.

- C structs: an `extern` block declares a C struct's fields, and a C function takes or returns one by value or through a const pointer. `mori bindgen` writes the structs that a header's functions use.
- Buffers C writes into: a call gives C memory to fill and returns the filled value, since Mori values never change.
- Callbacks: C can call a Mori function on the thread that made the call.
- `mori run` and `mori test` call C, revising D0104. The interpreter compiles the wrappers `mori build` writes into a shared library linked to each `from` library, loads it, and calls in through a stub in `native/` with its own decision record. The C compiler handles calling conventions, so the compiler needs no libffi. The libraries must be shared (`.so` or `.dylib`). Comptime code and `Mori.eval` still refuse C (E0113), so a plugin cannot reach C whatever it was granted, and the playground's build leaves the stub out.

**Gate:** a small raylib game in the corpus plays a round scripted by its `.in` in a virtual display, Xvfb in CI, and gives its `.out` built as run. A cram test's C library takes and returns structs, fills a buffer and calls back, in both tiers. zlib-crc gives its `.out` run as well as built.

**Done 2026-12-21.** CI passed on `769897a`, the sanitizer passes included, and played the game under Xvfb. Josh chose `var` parameters, `= "Symbol"`, `CFloat` and callbacks that last for the call, and approved D0118 to D0122 before the work started. Deviations and notes:
- D0118: a record an `extern` block declares is a C struct, passed by value, nested ones included. `s.ptr()` gives C a pointer to a copy, and `p.read()`, inside `unsafe` (E0117), copies one back. `mori bindgen` writes the structs a header's functions use: 396 functions and 21 structs from raylib.h, which gave none before.
- D0119: `= "Symbol"` binds a C name other than the Mori one, and E0115 refuses one that is not a C identifier. `CFloat` is C's `float`, and bindgen writes C's names in snake case. The bytes `bytes.ptr()` points to end with a zero byte in both tiers, so `text.to_utf8().ptr()` is a C string.
- D0120: a C function's `var` parameter is memory C writes: a C value, a struct or a `Bytes` buffer, which `Bytes.zeroed` makes. A built program lets C write a buffer in place when nothing else holds it, where `mori run` gives C a copy. E0118 refuses places that overlap, and E0119 a Mori function that takes `var`. bindgen cannot tell which pointers C writes through, so it skips those functions and says to declare `var` by hand.
- D0121: C calls a Mori function back only during the call that passes it, on its thread. A callback that waits crashes; a crash in one gives C a zeroed result and is raised when C returns; and a callback after C returned, or from a thread C started, ends the program with status 101. A `blocking fn` may not take a function (E0120).
- D0122: `mori run` and `mori test` compile a library of wrappers for a program's C calls with `$CC`, linked to its `from` libraries, which must be shared, and load it through `native/mori_ffi_stubs.c`. A library that fails to compile or load is E0116.
- The game is firefly-jar, the corpus's 27th program. [game.t](test/cram/game.t) plays it in both tiers under `xvfb-run`. It needs raylib and a display, so it has an alias of its own, `@test/cram/game`, which `dune runtest` leaves out; CI builds raylib 5.5 from source for it, since Ubuntu's archive may lack raylib. raylib 5.5 crashes in `InitWindow` with no display, so the test passes the display through rather than running in an empty environment. The game reads its last frame back after `rlDrawRenderBatchActive`, from rlgl, which raylib.h does not declare.
- [build-ffi.t](test/cram/build-ffi.t) ends with the gate's library, whose `fly` takes and returns a struct, calls back a closure and fills a `var` buffer.
- The new corpus file moved the formatter's property test onto a bug: a comment before a match arm's `->` changed the arms' alignment when formatted twice. It is fixed.
- Left for later: arrays, unions and bitfields inside structs; callbacks that C keeps after the call or makes from a thread of its own; and writing a `var` buffer in place under `mori run`.

### Phase 3 gate

The CPU benchmarks run within 3× of their C versions, every corpus program but plugin-sandbox gives its `.out` built as run, and CI is green.

## Phase 4: ecosystem

### Web playground

The docs site lets readers open an example in the playground, edit it and run it without installing Mori. The site ships the OCaml front end, interpreter and embedded standard library as WebAssembly. Programs run in the browser, so the site needs no execution server. The playground can ship independently of `mori build --target wasm`.

- Format, check, run and test the current source. Show diagnostics and suggested fixes at the lines they refer to. Let the reader supply arguments and standard input.
- Check and run in a Web Worker, since even checking can run `comptime` code. Stop the worker when the reader presses **Stop** or the run times out. Limit output and give programs no access to the host filesystem or network.
- When a simulation fails, show its seed and offer **Replay** and **Share**. A link restores the Mori version, filename, source, arguments, standard input, run or test mode and seed. Replay runs each `simulate` once with that seed, just like `mori run --seed` or `mori test --seed` (D0083). After an edit, the reader can retry the seed or run the full set of simulations.
- Show Core IR, native IR (Nir) and generated C beside the source, using the same passes as `mori dump core`, `mori dump native` and `mori build --emit-c`. If the native backend rejects a program, show its diagnostic in the affected views and keep the interpreter available.

#### Playground gate

Open a shared link to [M9's counter race](test/cram/simulate.t) in a fresh tab. Replaying seed `b9c770958d86303f` gives the same failure as the CLI. The counter reads 1 instead of 2. The fixed counter passes 1,000 simulated runs.

With its supplied input, [job-queue](examples/job-queue.mori) matches its `.out`. All three compiler views for [hello](examples/hello.mori) match the CLI. Stopping an infinite loop leaves the editor usable for the next run.

**Done 2026-12-23.** [page.test.mjs](playground/test/page.test.mjs) and [worker.test.mjs](playground/test/worker.test.mjs) check the gate in Chrome, on the site [playground/](playground/README.md) builds for mori-lang.org. Notes:
- D0142 has the toolchain and what it leaves out: a program there has no network and cannot call C, and `Mori.eval` does not enforce its budget's bytes, which the page says.
- The site also has a front page, whose trees show the runs of a race that Mori runs there. Its code samples are files Mori checks, and its errors are the compiler's own.
- A link carries the version it was made with, and the page says when that is not its own. It does not run the older version.
- Not tested: Firefox and Safari.

### Language server

`mori lsp` lets an editor show what the compiler knows while a program is being written. It is a command of the same binary, so it always agrees with `mori check`. The queries behind it live in `lib/query`, which `mori query` shares and the playground's editor uses for completion and hover (D0144, D0151).

1. **Answers about a whole program.** Diagnostics as the reader types, their fixes, formatting, go to definition, hover with types and docs, and a file outline. `editors/vscode` is a small extension with the syntax colors, and its README has a Neovim setup.
2. **Help with a half-typed one.** A mode of the checker that gives types to what it can and hides the errors that follow from another; `mori check` prints exactly what it does now. Then completion and argument hints.
3. **Answers about every use.** Find references and rename, with `mori query callers` and `mori query impls`, which the design already promises.

Zed waits for the tree-sitter grammar.

**Step 1 done 2026-12-23.** D0144 records it. **Step 2 done 2026-12-23** (D0145) and **step 3 done 2026-12-24** (D0146), with these notes:
- The editor shows the errors that `mori check` gives and no others, so where names do not resolve, type errors stay hidden, as in the command. The half-typed mode gives types to hover, completion and hints alone.
- A unit test asks for completion at names all over the corpus, and each time the name that is there must be offered.
- Completion does not add imports, and offers nothing inside a sigil or for the name of a new binding.
- A rename that would change what any name means, or cause an error, is refused with the reason. A unit test renames names all over the corpus.
- Renaming a module, which is naming a file, is left out.

#### Language server gate

A scripted editing session passes in CI: type a broken program, complete a field after `xs.`, apply a fix, and rename across two files. For every example, the server's errors match `mori check --json`. Each answer takes under 50 ms.

### Packages

A project has a `mori.toml`, and a package is a project that others can depend on. Josh approved this plan and its choices on 2026-12-24. Stop after each step.

1. **Projects.** A `mori.toml` marks a project, and its files read their imports from `src/`, wherever they are. `mori new NAME` makes a project. In one, `check`, `run`, `test` and `build` need no file name. A file in no project works as before.
2. **Dependencies.** `mori add` takes a folder or a git repository, and `mori.lock` records exact versions and content hashes. `import shapes/circle` reads from the package `shapes`; a local folder with that name is an error. The compiler checks a package's `uses`, its declaration of FFI and `unsafe`, against its code, and `mori add` asks before installing a package that uses either. Only package commands download anything; checking a file or opening it in an editor never does. Two packages can each have a `util` module, and only the package that owns a protocol or a type can implement it.
3. **Registry**, with publishing and enforced semver. It needs hosting, accounts and rules for names, so it gets its own plan once step 2 has been used for real.

Choices:
- Code lives in `src/`.
- The manifest is TOML, read by a small parser of our own, so its mistakes are Mori diagnostics.
- Git dependencies come before a registry.
- When packages disagree on a version, the lowest one that satisfies them all is used, as in Go. Needing two major versions of one package is an error at first.

#### Packages gate, for steps 1 and 2

In CI, a new project adds one git package and one local one, then checks, runs, tests and builds with the network off. A tampered package is refused. The editor shows no false errors in nested files.

**Step 1 done 2026-12-24** (D0147). Its part of the gate passes in [project.t](test/cram/project.t) and the language server's unit tests. The editor shows mistakes in `mori.toml` since D0150.

**Step 2 done 2026-12-24** (D0149). [packages.t](test/cram/packages.t) is the gate: it deletes the repository before it checks, runs, tests and builds, and then changes the installed files. Notes:
- `mori add` without a package installs what the project lists, which the plan did not name. A clone needs it, since checking never downloads.
- A repository needs version tags, such as `v1.2.0`.
- The first package is [inflect](https://github.com/YoCodingJosh/inflect), from string-ext's module. Adding it over https and ssh was tried by hand; CI uses `file://` addresses.

### Reference documentation

`mori doc` writes a reference from `///` comments. Josh approved this plan on 2026-12-25. Stop after each step.

1. **The command.** Pages for a project's `pub` declarations, whose signatures link to the types they name, with a search, and which need no server. `--json` gives the same as data, and `--std` documents the standard library.
2. **The standard library's docs.** Every public function gets a sentence, and an example where that helps. CI fails when one has no docs.
3. **The site.** The standard library's reference on mori-lang.org, from the JSON, with examples that open in the playground.

Choices:
- Docs come only from `///` comments, and only `pub` declarations are shown. An opaque type keeps what it is made of to itself.
- The standard library's docs do not mention decision records, which are for those who work on Mori.
- Pages for other people's packages wait for the registry.

**Step 1 done 2026-12-25** (D0158). `--std` was not in the plan; step 3 needs it, and it gives every install a reference to read offline.

**Step 2 done 2026-12-25** (D0159). [std-docs.t](test/cram/std-docs.t) is the check, and it runs every example.

**Step 3 done 2026-12-25.** The reference is under `/docs/std`, made from the JSON each time the site is built. [page.test.mjs](playground/test/page.test.mjs) follows every link and runs every example's playground link.

A project's own pages link to it for the standard library's types (D0160).

### First release

Version 0.1.0 is the first that people can install without building the compiler. Stop after each step.

1. **Platforms.** CI builds Mori and runs its tests on Linux arm64 and macOS arm64, as it does on Linux x86-64. Until now macOS was only run by hand, for the benchmarks, and Linux on arm64 not at all.
2. **Binaries.** Pushing a version tag builds `mori` for each platform and drafts a GitHub release with checksums. A binary needs nothing but a C compiler for `mori build`, and git for `mori add`.
3. **Soak.** The notes service runs for three days under steady traffic, with some requests that crash. Its memory, latency and failures are recorded in `bench/README.md`. Then Josh publishes the draft.

Choices:
- The sanitizers, the fuzzer, the game, the playground and the editors stay on Linux x86-64, except that ThreadSanitizer also runs on Linux arm64, whose weaker memory order can show races that x86-64 hides.
- Intel Macs are left out.
- **Windows waits** until after 0.1.0. WSL 2 runs the Linux x86-64 binary. A native port would start with what needs no runtime in C: `check`, `fmt`, `run`, `test` and `lsp`. `mori build` needs Windows versions of the runtime's stacks, overflow handler, poller, threads and file access, so it gets a plan of its own.

**Step 1 done 2026-12-28.** CI passed on `d4e0bf2` on all three platforms, with ThreadSanitizer on Linux arm64 too. Notes:
- It found two bugs. A duration too long for 64 bits became whatever the processor made of it, and is now an error (D0179). On macOS a wait of over three years, as for a call `within 2500000h`, ended the program.
- [build-linux.t](test/cram/build-linux.t) has what only Linux can test: a full disk, and file names that are not UTF-8.
- macOS sends a client that has stopped reading a little more after 5 seconds, which starts D0163's 10 seconds again, so a server there drops it after about 15.

**Step 2 done 2026-12-28.** [release.yml](.github/workflows/release.yml), run by hand on `37b0e34`, built the three archives and passed [check.sh](tools/release/check.sh) with each on clean machines. [docs/releasing.md](docs/releasing.md) says how to release. Notes:
- Linux binaries are built on AlmaLinux 8, so they need glibc 2.28 or newer. They were tried on AlmaLinux 8, Debian 12 and Fedora. The macOS one needs macOS 15, and was tried there and on GitHub's latest macOS.
- The Linux arm64 archive also passed on a Raspberry Pi 5, whose memory pages are 16 KB.
- GMP is linked statically, and each archive has the licenses of what is in its binary.
- The macOS binary is not notarized, which needs a paid Apple account, so one that a browser downloaded needs an `xattr` command that the release notes give.
- Not tested: drafting the release, which only a version tag does.

#### First release gate

CI is green on the three platforms. On a clean machine of each, with only a C compiler and git, the released binary makes a project with `mori new`, then checks, runs, tests and builds it. In the soak, no answer is wrong. After its first 24 hours the steady server grows by less than 1 MB, and the crashing one by no more than 500 bytes a crash (D0107).

### Developer experience

Mori can replay a simulated run exactly. This plan builds on that, and removes some daily friction. Josh approved the ideas on 2026-12-29. Their records are proposed, and a step starts once Josh has accepted the records it names. Work starts after 0.1.0 is published. Stop after each step.

1. **Small tools.** A crash says when the calls it waited for wait for each other (D0180). `mori fix` applies the fixes that are certain (D0181). `mori check` and `mori test` take `--watch` (D0182).
2. **The race trace.** A `simulate` that fails is shrunk to a simpler run that still fails, and the report shows the messages around the moment that matters (D0183).
3. **Tests in the editor.** `mori test --json` and `--only`, VS Code's test view with **Replay**, and inlay hints. The playground draws a race from the same data, and the front page can show it (D0184).
4. **What a program can reach, and the whole language in one file.** `mori query authority`, and what a package asks for when `mori add` installs it (D0185). `mori spec --compact`, as the design has it.
5. **Stepping through a race.** `mori debug` moves forward and back through a failing simulated run, and shows each actor's state and mailbox (D0186).
6. **Live development.** `mori dev` puts new code into a running program and keeps its actors' state (D0187). Then `mori attach` shows a running program's actors and supervisors.

Choices:
- These are tools. The language does not change.
- The trace comes before the debugger and the pictures, since both show the same simpler run.
- All of this is for the interpreter. Built programs report crashes as they do now.
- `mori spec --compact` counts four bytes as a token, so CI keeps it under 160 KB.
- `mori attach` gets its record once `mori dev` is in use: how it connects, who may, and whether it can change anything.
- `mori repl` waits. Scripts, the playground and `--watch` do most of what it would.

#### Developer experience gate

These pass in CI:

- The race in [simulate.t](test/cram/simulate.t) shows both clients reading before either writes, with the same report on every platform.
- Two actors that call each other get a report that names both calls.
- For each kind of certain fix, `mori fix` leaves a program without that diagnostic.
- A scripted debugger session goes to a message, back to an earlier one and forward again, and sees the same state the second time.
- A scripted `mori dev` session changes a handler while an actor keeps its count. An edit with an error changes nothing.

## Testing strategy

Golden tests carry most of the weight, because a compiler's behavior is its output. `dune runtest` runs every layer below, and CI runs it on every push.

| Layer | Tool | What it checks | Location |
| --- | --- | --- | --- |
| CLI golden tests | dune cram tests (`*.t`) | Exact output of `mori` commands, including every diagnostic | `test/cram/` |
| Unit tests | ppx_expect | Internals such as line tables, unification and decision trees | `test/unit/` |
| Corpus | A dune rule over `examples/` | Each program's output matches its `.out` file; programs marked `requires:` are skipped | `examples/` |
| Round trips | A dune rule over `examples/` | Formatting is idempotent and preserves the AST | `examples/` |
| Properties | QCheck | The lexer and parser never raise, and generated ASTs survive a format round trip | `test/unit/` |
| Error docs | A unit test over the code registry | Every code has a page in `docs/errors/` and at least one negative test | `docs/errors/` |
| Playground | `node --test` in Chrome | The WebAssembly's output matches the corpus, and the site's pages work | `playground/test/` |
| VS Code extension | `node --test` | Every keyword has a color, and examples are colored as expected | `editors/vscode/test/` |
| Reference pages | `node --test` in Chrome | Every link of the standard library's pages leads somewhere, and their search works | `test/doc/` |
| Tree-sitter grammar | `tree-sitter test`, `node --test` | Every program has the compiler's tree, and examples are colored as expected | `editors/tree-sitter-mori/test/` |
| CI | GitHub Actions | Everything above, plus `dune fmt` and `mori fmt --check` | `.github/workflows/` |

`dune promote` accepts new golden output. Review the diff before committing it, because a promoted diff is a behavior change.

## How sessions run

- One milestone per session. M6 can take several sessions, one numbered step each.
- Stop at every gate and report what was built, how to verify it, any decision this plan didn't cover, and anything in the plan that looks wrong. Don't start the next milestone until Josh says so.
- In M1, deliver the first 25 programs in batches of five, so the style can be steered early. Josh added the 26th, zlib-crc, at the gate.
- When a milestone closes, mark it done here and note any deviations at the end of its section.
