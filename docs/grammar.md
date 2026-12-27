# Mori Grammar

This file is the source of truth for Mori's syntax. Until it covers a construct,
`docs/design.md` is the spec for it.

**Status:** draft. The lexical structure covers the whole design. The syntax covers the
constructs in all five corpus batches (hello through http-retry); the section "Not yet
specified" lists what no program uses yet. Rules marked `Dnnnn` are explained in
`docs/decisions.md`.

## Notation

```
rule      = alternative | alternative ;
"if"      a token, written as it appears in source
[ x ]     x is optional
{ x }     x repeats zero or more times
UPPER     a token class from the lexer, such as INT or LOWER_IDENT
```

## 1. Lexical structure

### Source text

A source file is UTF-8. If its first line begins with `#!`, the lexer skips that line
(D0012).

### Whitespace, newlines and comments

Spaces, tabs and carriage returns separate tokens. A newline is not a token: instead, each
token records whether a newline came before it, and the parser uses that flag to end
statements (section 2).

`//` starts a comment that runs to the end of the line. `///` starts a doc comment, which
attaches to the item that follows it, or before the `module` header, to the module (D0158).
One that follows code on its line attaches to nothing (D0175).
Both are kept as trivia for the formatter. There are
no block comments.

### Identifiers

```
LOWER_IDENT = ( "a".."z" | "_" ) { letter | digit | "_" } ;
UPPER_IDENT = "A".."Z" { letter | digit | "_" } ;
```

Lowercase identifiers name values, functions, fields, labels and modules. Capitalized
identifiers name types, constructors, protocols and actors. `_` alone is the wildcard.
Identifiers are ASCII.

### Keywords

```
actor  assert  async  break  comptime  const  continue  derive  else  extend  extern
false  finish  fn  for  forall  if  impl  import  in  let  match  module  on  opaque  panic
protocol  pub  return  self  send  spawn  state  test  todo  true  try  type  unsafe  var
```

`it` is an ordinary identifier with a special meaning inside blocks (D0009).

### Numbers

```
INT      = digits | "0x" hex_digit { hex_digit | "_" } ;
FLOAT    = digits "." digits [ exponent ] | digits exponent ;
DECIMAL  = ( digits | digits "." digits ) "d" ;
DURATION = digits ( "ns" | "us" | "ms" | "s" | "m" | "h" ) ;
digits   = digit { digit | "_" } ;
exponent = ( "e" | "E" ) [ "+" | "-" ] digits ;
```

`1_000`, `0xCA`, `4.5`, `19.99d` and `250ms` are examples. A float needs a digit on each
side of its dot, so `1..<10` lexes as a range. Any other letter directly after a number is
an "unknown suffix" error, and lexing continues after it. An integer literal takes any
integer type that inference asks for, and is an `Int` otherwise (D0031).

### Strings

```
STRING = '"' { char | escape | interpolation } '"' ;
escape = "\" ( '"' | "\" | "n" | "t" | "r" | "0" | "#" | "u{" hex_digit { hex_digit } "}" ) ;
interpolation = "#{" expr "}" ;
RAW_STRING = 'r"' { char } '"' ;
TRIPLE_STRING = '"""' newline { line } indent '"""' ;
SIGIL = "~" LOWER_IDENT STRING ;
```

- A string cannot contain a raw newline; triple-quoted strings can. A double-quoted string's
  interpolations sit on its line too, while a triple-quoted string's may span lines (D0055).
- Inside `#{ }` the lexer reads ordinary tokens, counting braces, until the matching `}`.
  The expression may contain strings, which may interpolate in turn:
  `"#{counts.get("forest", default: 0)}"`.
- `\#` writes a literal `#`, so `"\#{x}"` is the text `#{x}`. A `{` with no `#` before it is
  plain text, which keeps JSON readable: `"{#{pairs.join(", ")}}"`.
- A raw string has no escapes and no interpolation, and cannot contain `"`.
- In a triple-quoted string, the whitespace before the closing `"""` is removed from the
  start of every line, and the newlines right after the opening `"""` and right before the
  closing one are dropped. Every other line must start with that whitespace or be blank.
  The indentation is removed from the source text before interpolation, so interpolated
  text is never re-indented. A triple-quoted string may contain `"` and `""`, and ends at
  the first `"""`. Spaces and tabs may follow the opening `"""`, and a carriage return
  before a newline is dropped (D0055).
- A sigil's string has no interpolation. The sigil's name chooses the compile-time check
  (`~d` dates, `~u` URLs, `~v` versions).

### Regex literals

```
REGEX = "/" regex_char { regex_char } "/" { "a".."z" } ;
regex_char = any character except "/", "\" and newline | "\" any character except newline ;
```

The lexer produces a regex token only when the parser asks for one, which it does wherever
an expression or pattern can begin (D0002). The text between the slashes follows the regex
syntax in `lib/syntax/regex.ml` (M5): character classes, `\d \w \s` and their negations,
anchors, quantifiers including `{m,n}`, non-capturing groups `(?:...)`, and named groups
`(?<name>...)`. The trailing letters are flags; `i`, `m` and `s` are the only valid ones,
each at most once (D0055). A regex literal never interpolates, so in `/^#{1,6} /` the
`#{1,6}` is a quantifier.

Matching follows Perl's leftmost-first rule: of the matches that start earliest, the one
the pattern reaches first wins, trying alternatives left to right and quantifiers
greedily. csv-to-json depends on it, since its quoted-cell branch and its plain-cell
branch can match the same text.

### Operators and punctuation

```
+   -   *   /   %   **   ==   !=   <   <=   >   >=   =~   &&   ||   !
?   ?.  ??  |>  ..  ..<  ..=  =    +=   -=   *=   /=   ->  =>   .    ,    :    |
(   )   [   ]   {   }    %{   <<   >>  ~    #
```

`<<` and `>>` only delimit binary literals and patterns (D0006).

## 2. Where statements end (D0001)

A newline ends a statement, and the value of a `const` or `state`, except:

- inside parentheses, square brackets, or the braces of a record or map literal;
- after a binary operator, a comma, or a match arm's `->` (D0050);
- before a line whose first token is `.`, `?.`, `??` or `|>`.

Indentation never matters.

## 3. Files

```
file          = [ module_header ] { import } { item | statement } ;
module_header = "module" UPPER_IDENT ;
import        = "import" module_path [ "." import_names ] ;
module_path   = LOWER_IDENT { "/" LOWER_IDENT } ;
import_names  = name | "{" name { "," name } [ "," ] "}" ;
name          = LOWER_IDENT | UPPER_IDENT ;
```

A file with a module header is a module and holds items only. A file without one is a
script, which may also hold statements (D0012). `import std/json` binds `json` for
qualified access; `import std/http.{Request, Response}` brings names into scope. A path
that does not start with `std/` names a file under the package's source root:
`import lib/inflect` reads `lib/inflect.mori` (D0037). Importing a module, in any form,
makes its `pub` extensions visible in the importing file (D0038).

## 4. Items

```
item       = { doc_comment } [ "pub" ]
             ( fn_item | type_item | protocol_item | impl_item | derive_item
             | extend_item | actor_item | test_item | const_item | extern_item ) ;

fn_item    = [ "comptime" ] "fn" fn_name [ type_params ] "(" [ params ] ")" [ "->" type ] body ;
fn_name    = LOWER_IDENT | UPPER_IDENT "." LOWER_IDENT | "~" LOWER_IDENT ;
const_item = "const" [ UPPER_IDENT "." ] LOWER_IDENT [ ":" type ] "=" expr ;
extern_item = "extern" STRING [ "from" STRING ] "{" { { doc_comment } ( extern_fn | type_item ) } "}" ;
extern_fn  = [ "blocking" ] "fn" LOWER_IDENT "(" [ params ] ")" [ "->" type ] [ "=" STRING ] ;
params     = param { "," param } [ "," ] ;
param      = [ "var" ] "self" | [ "var" ] [ label ] LOWER_IDENT ":" type ;
label      = label_name | "_" ;
label_name = LOWER_IDENT | KEYWORD ;
type_params = "[" type_param { "," type_param } "]" ;
type_param = UPPER_IDENT [ ":" UPPER_IDENT { "+" UPPER_IDENT } ] ;

type_item  = [ "opaque" ] "type" UPPER_IDENT [ type_params ] "=" type_body [ derive ] ;
type_body  = variant { variant } | record_type | type ;
variant    = "|" UPPER_IDENT [ "(" variant_field { "," variant_field } ")" ] ;
variant_field = [ label_name ":" ] type ;
record_type = "{" record_field { "," record_field } [ "," ] "}" ;
record_field = LOWER_IDENT ":" type ;
derive     = "derive" "(" UPPER_IDENT { "," UPPER_IDENT } ")" ;

protocol_item = "protocol" UPPER_IDENT [ type_params ] "{" { protocol_fn } "}" ;
protocol_fn   = { doc_comment } ( "fn" LOWER_IDENT "(" params ")" [ "->" type ] [ body ]
                                | "on" LOWER_IDENT "(" [ params ] ")" [ "->" type ] ) ;
impl_item     = "impl" type "for" type "{" { { doc_comment } fn_member } "}" ;
fn_member     = "fn" LOWER_IDENT [ type_params ] "(" params ")" [ "->" type ] body ;
derive_item   = "derive" UPPER_IDENT "for" UPPER_IDENT "{" { { doc_comment } fn_member } "}" ;
extend_item   = "extend" type "{" { { doc_comment } [ "pub" ] fn_member } "}" ;
test_item     = "test" STRING body ;

actor_item    = "actor" UPPER_IDENT [ "(" [ params ] ")" ] [ ":" qualified { "," qualified } ]
                "{" { { doc_comment } actor_member } "}" ;
actor_member  = state_decl | handler | fn_member ;
state_decl    = "state" LOWER_IDENT ":" type "=" expr ;
handler       = "on" LOWER_IDENT "(" [ params ] ")" [ "->" type ] body ;
```

- `fn T.name` defines a function in type `T`'s namespace; with `self` first it is a method
  (D0013). With `var self` first, the method can change its receiver (D0029).
- `comptime fn ~name` defines a sigil (D0024).
- A `const` is computed while compiling, and every function in the file sees it. A
  `pub const` gives its type (D0052).
- `const T.name` puts a constant in type `T`'s namespace, read as `T.name`, as
  `Money.zero`. Like `fn T.name`, it is for the module's own types, and one name in the
  namespace is a function or a constant, not both (D0070).
- `extern "C" from "z" { ... }` declares C functions without bodies, found in the library
  `libz`. `from` is not a keyword: it means this only between the ABI string and the `{`.
  Calling an extern function needs `unsafe` (D0054). `pub extern` makes each of the block's
  functions public (D0109).
- `blocking fn` in an `extern` block marks a C function that may block, which a built
  program runs on the blocking pool (D0114). `blocking` is not a keyword either: it means
  this only before `fn`, and only in an `extern` block, where anything else is E0114.
- `= "InitWindow"` after a function in an `extern` block names the C symbol it binds, when
  that differs from its Mori name, as a capitalized C name must (D0119). The string is a
  C identifier, or E0115.
- A `type` in an `extern` block declares a C struct: a record type of C fields, which C
  takes and gives by value (D0118). It is an item of the module like any type, public when
  the block is. It is a record with no type parameters that does not hold itself, or E0112;
  the parser takes any `type_item` there so the checker can say so.
- A parameter list too long for one line puts each parameter on its own line, with a
  trailing comma, as bank-transfer's `transfer` does.
- `opaque type T = R` declares a one-constructor type whose constructor is visible only in
  its module (D0023).
- A protocol function with a body is a default method, which an `impl` may replace. A
  function that takes `self` takes it first. One without `self` is called on a type,
  `Email.from_json(value)`, or on a type parameter with the bound, `T.from_json(value)`
  (D0153). An `impl` may appear only in the package that defines the protocol or the type.
- Labels follow D0007: `fn token(text: String, at column: Int)` is called
  `token("+", at: 3)`. In `label_name`, `KEYWORD` is any keyword other than `let` and
  `var`, so a label may read `clock.sleep(for: wait)` (D0056).
- Inside a protocol, `impl` or derive, `Self` names the implementing type, and inside an
  `extend` block the extended type with its arguments, as `Map[K, V]`. A protocol may
  take type parameters, as `Multiply[By]` does, and an `impl` gives them:
  `impl Multiply[Int] for Money` (D0044).
- A protocol member written `on` is a message, which an actor declaring the protocol
  handles. Inside an actor, header parameters and `state` fields are in scope by name, and
  fields are places (D0041).
- `extend T` adds methods to `T`; each takes `self` or `var self` first (D0038). One may
  restate a type parameter the block names, to give it bounds: `fn has[T: Eq](self, _ x: T)`
  in `extend List[T]` (D0066).
- In a doc comment, `/// > expr` followed by a line holding the expected value is an
  example that `mori test` runs (D0040).
- Every variant starts with `|`, including the first. A variant type's `derive` may go on
  its own line after the last variant. `derive (` continues the type, and `derive Name for`
  starts a new item.
- `derive P for T { ... }` writes the derive for protocol `P`; `derive(P)` on a record
  instantiates it with `T` set to that record (D0034).
- `type_body = type` is allowed only with `opaque` until type aliases are decided.

## 5. Statements

```
statement  = let_stmt | var_stmt | assign_stmt | for_stmt | comptime_for | jump_stmt
           | assert_stmt | forall_stmt | expr ;
body       = "{" { statement } "}" ;

let_stmt   = "let" pattern [ ":" type ] "=" expr [ "else" body ] ;
var_stmt   = "var" pattern [ ":" type ] "=" expr ;
assign_stmt = place ( "=" | "+=" | "-=" | "*=" | "/=" ) expr ;
place      = ( LOWER_IDENT | "self" ) { "[" expr "]" | "." LOWER_IDENT } ;
for_stmt   = "for" pattern "in" head_expr body ;
comptime_for = "comptime" "for" pattern "in" head_expr body ;
assert_stmt = "assert" expr ;
forall_stmt = "forall" binding { "," binding } body ;
binding    = LOWER_IDENT ":" type | LOWER_IDENT "in" head_expr ;
jump_stmt  = jump [ "if" expr ] ;
jump       = ( "return" | "finish" ) [ expr ] | "break" | "continue" | "panic" "(" expr ")" ;
```

- The patterns of `let` without `else`, `var` and `for` must be irrefutable (D0016). With
  `else`, the pattern may fail, and the `else` body must leave the enclosing block.
- `counts[word] = n` on a `var` binds a new map to `counts`; it never mutates a shared value.
  `p.f = v` binds `p` to `{ ..p, f: v }`. A place starts at a `var` binding, an actor's
  `state` field, or `self` inside a `var self` method.
- A call to a `var self` method needs a place as its receiver, and stores the changed
  receiver back into that place (D0029). What `?.` reaches is a copy inside an option, not a
  place, so `xs?.append(x)` is an error.
- An assignment or a `var self` call computes the indexes in its place, then its value or
  arguments, and only then reads the place and stores into it (D0075).
- A C function's parameter may be `var`, as `fn fill(var buf: Bytes, n: CSize)` is: C writes
  the memory it points to, and the argument, a place, takes what C wrote when C returns
  (D0120). The arguments are computed left to right, a `var` one by reading its place; then
  the places take their values, left to right. Two `var` arguments of one call may not
  overlap (E0118). A Mori function takes no `var` parameter but `self` (E0119).
- A C function's parameter may have a function type, as `each: (CInt) -> CInt` does, whose
  parameters and result are C values or `()`: C calls the argument back during the call
  (D0121). A `blocking fn` takes none (E0120).
- `return` takes a value only if it starts on the same line. A postfix `if` on that line
  guards a jump (D0008). In `return if done`, the return has no value. To return the
  result of an `if`, write `return (if done { 1 } else { 0 })`. A whole match arm can be
  a jump without a guard (D0015).
- `return` leaves the nearest function or block. It is an error where neither encloses it,
  even inside a script's top-level `if`, `match` or `for` (D0088). `break` and `continue`
  belong to the nearest `for` within the same block or function body (D0036).
- `finish` replies to the message being handled, with a value as `return` takes one, and ends the
  actor (D0168). It is allowed only in a handler's own body, and not in a block there: anywhere
  else it is E0130.
- `forall` runs its body for generated values, and `assert` fails the test when its
  expression is false. Both belong in tests (D0039).
- `for` is the only loop (D0020). `comptime for` is not a loop at run time: inside a derive,
  it copies its body once per field of `T.fields` while compiling (D0034).

## 6. Expressions

### Precedence

From tightest to loosest:

| Level | Operators | Associativity |
| --- | --- | --- |
| Postfix | call `f(...)`, index-or-apply `e[...]`, `.name`, `?.name`, `?`, trailing block | left |
| Limit | `within` after a message | none |
| Power | `**` | right |
| Prefix | `-`, `!`, `send`, `try`, `async` | right |
| Multiplicative | `*`, `/`, `%` | left |
| Additive | `+`, `-` | left |
| Range | `..<`, `..=` | none |
| Coalesce | `??` | right |
| Comparison | `==`, `!=`, `<`, `<=`, `>`, `>=`, `=~` | none |
| And | `&&` | left |
| Or | `\|\|` | left |
| Pipe | `\|>` | left |

- `-x ** 2` is `-(x ** 2)`, as in Python, and `-eval(e)?` is `-(eval(e)?)`.
  The exponent can itself start with a prefix operator, as in `x ** -n`.
- `+`, `-`, `*`, `/`, `%` and prefix `-` call the methods of the operator protocols, so any
  type that implements them can use them (D0045). `**` requires a numeric base and an `Int` exponent.
- Comparisons do not chain: `a < b < c` is an error.
- `x |> f` is `f(x)`. When the right side is a call, `x` becomes its first argument:
  `x |> f(y)` is `f(x, y)`. Parenthesize a call to pipe into the function it returns
  (D0025).

### Grammar

```
expr        = or_expr { "|>" or_expr } ;
or_expr     = and_expr { "||" and_expr } ;
and_expr    = comparison { "&&" comparison } ;
comparison  = coalesce [ compare_op coalesce ] ;
compare_op  = "==" | "!=" | "<" | "<=" | ">" | ">=" | "=~" ;
coalesce    = range [ "??" coalesce ] ;
range       = sum [ ( "..<" | "..=" ) sum ] ;
sum         = product { ( "+" | "-" ) product } ;
product     = unary { ( "*" | "/" | "%" ) unary } ;
unary       = ( "-" | "!" | "send" | "try" | "async" ) unary | power ;
power       = limited [ "**" unary ] ;
limited     = postfix [ "within" product ] ;
head_expr   = expr without a top-level trailing block or record literal (D0003) ;

postfix     = primary { call_suffix | "[" args "]" | "." LOWER_IDENT | "?." LOWER_IDENT | "?" } ;
call_suffix = "(" [ args ] ")" [ block ] | block ;
args        = arg { "," arg } [ "," ] ;
arg         = [ label_name ":" ] expr ;

primary     = literal | LOWER_IDENT | qualified | "self"
            | "(" ")" | "(" expr ")" | "(" expr "," expr { "," expr } [ "," ] ")"
            | "[" [ expr { "," expr } [ "," ] ] "]"
            | "%{" [ entry { "," entry } [ "," ] ] "}"
            | record_lit | block | if_expr | match_expr | binary | spawn | unsafe_expr
            | "todo" ;
qualified   = [ LOWER_IDENT "." ] UPPER_IDENT ;
literal     = INT | FLOAT | DECIMAL | DURATION | STRING | RAW_STRING | TRIPLE_STRING
            | SIGIL | REGEX | "true" | "false" ;
entry       = expr "=>" expr ;

spawn       = "spawn" qualified "(" [ args ] ")" ;
unsafe_expr = "unsafe" body ;
binary      = "<<" [ segment { "," segment } [ "," ] ] ">>" ;
segment     = postfix [ ":" LOWER_IDENT ] ;

record_lit  = qualified "{" [ field_init { "," field_init } [ "," ] ] "}"
            | "{" ".." expr { "," field_init } [ "," ] "}"
            | "{" LOWER_IDENT ":" expr { "," field_init } [ "," ] "}" ;
field_init  = LOWER_IDENT [ ":" expr ] ;

block       = "{" [ pattern { "," pattern } "->" ] { statement } "}" ;

if_expr     = "if" ( head_expr | "let" pattern "=" head_expr ) body
              [ "else" ( body | if_expr ) ] ;
match_expr  = "match" head_expr "{" { arm } "}" ;
arm         = pattern "->" ( body | jump | expr ) ;
```

- A call's trailing block must start on the callee's line (D0004). A trailing block after
  `(...)` becomes the last argument, whatever that parameter's label:
  `text.replace(matches: /\*(?<inner>[^*]+)\*/) { "<em>#{it.inner}</em>" }` passes the
  block as `with:`.
- `a?.name` and `a?.m(...)` are `None` when `a` is `None`, and otherwise read the field or
  call the method on the value inside. A result that is already an option is not wrapped
  again, so `rows.get(r)?.get(c)` is a `Bool?`.
- `a..<b` stops before `b` and `a..=b` includes it. A bare `a..b` is an error with fixes
  offering both; `..` alone only starts a record update's base (D0032).
- In a binary literal, a segment's kind is `u8`, `i8`, `u16be` and the like, or `bytes`;
  `u8` is the default (D0030).
- A call to a `comptime fn` runs while compiling, and its arguments must be constants
  (D0033).
- `send`, `try` and `async` take a message send, `ref.name(args)`. They bind as prefix
  operators do, so `(try store.get(key))?` propagates the `CallError` and
  `try store.get(key)?` is an error. In `spawn`, every parameter has a label.
  A pun can supply it (D0041, D0046).
- `store.save() within 500ms` says how long a message may take, as a `Duration` (D0152). It
  belongs to the send, so `try store.save() within 500ms` and `async store.save() within 500ms`
  limit the call they wait for. The limit is a product: `store.count() within limit * 2 + 1` adds
  1 to the count. `within` is not a keyword: it means this only after a call, on the line where
  the call ends. After a call that is no message, or in a `send`, it is E0128.
- `.name` followed by `(` or a trailing block is a method call; otherwise it reads a field.
- A field pun such as `tokens` in `Parser { tokens, next: 0 }` means `tokens: tokens`.
  An argument that is a bare name matching its label may also omit the label, as in
  `load(dir, file)` for `load(dir, file: file)`. This applies to calls, constructors,
  `spawn` and messages (D0046).
- If another overload takes as many arguments and has a different label at that position,
  write the label explicitly (D0080). With both `insert(_:at:)` and `insert(_:after:)`
  in scope, `insert(0, at)` is [E0102](errors/E0102.md). Write `insert(0, at: at)`.
- A block is a closure (D0011). It has parameters if its first line, up to a top-level
  `->`, parses as a list of patterns; otherwise it uses `it` or takes none. It captures
  the values of the outer bindings it uses, and cannot assign them (D0043).
- An arm whose body starts with `{` takes that brace as a statement body (D0011). Arms are
  separated by newlines.
- `e[...]` is one node, read as indexing or type application by the resolver (D0005). An index
  is one value, on a list or a map; anything else is E0129.

## 7. Patterns

```
pattern     = "_" | LOWER_IDENT | literal_pat | REGEX
            | qualified [ "(" pattern { "," pattern } [ "," ] ")" ]
            | "(" pattern "," pattern { "," pattern } [ "," ] ")"
            | binary_pat ;
literal_pat = [ "-" ] INT | [ "-" ] FLOAT | STRING | "true" | "false" ;
binary_pat  = "<<" [ pat_segment { "," pat_segment } [ "," ] ] ">>" ;
pat_segment = ( [ "-" ] INT | LOWER_IDENT | "_" ) [ ":" seg_kind ] ;
seg_kind    = LOWER_IDENT [ "(" ( INT | LOWER_IDENT ) ")" ] ;
```

- A lowercase name binds; a capitalized name is a constructor, qualified by module when it
  is imported that way (D0014).
- Constructor patterns are positional, and take no labels (D0007).
- A string pattern cannot interpolate. An integer pattern takes the scrutinee's integer
  type, so `1` matches a `UInt8` (D0031).
- A binary pattern matches only if its segments use every byte. `bytes(n)` may name an
  integer bound earlier in the same pattern (D0030).
- A regex pattern matches a `String` and binds each named group as a variable: `String` when
  the group always takes part in a match, `String?` when it sits inside an optional group or
  one branch of an alternation. A regex pattern can fail, so it cannot appear where D0016
  requires an irrefutable pattern.

## 8. Types

```
type      = type_atom [ "?" ] ;
type_atom = qualified [ "[" type { "," type } "]" ]
          | "(" ")"
          | "(" type "," type { "," type } [ "," ] ")"
          | "(" [ type { "," type } ] ")" "->" type ;
```

`T?` is `Option[T]`, `()` is the unit type, and `(A, B) -> C` is the type of a function or
block.

## 9. Not yet specified

No corpus program uses these, and the design does not promise them. Each arrives with a
decision record and its grammar when a program first needs it:

- Record patterns.
- Type aliases.
