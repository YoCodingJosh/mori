The lexer checks the text of every regex literal (lib/syntax/regex.ml). Each mistake
is reported where it is, and most come with a fix.

A plain group would capture text no name can reach, so it becomes `(?:...)`. A stray
`)` and a repeat with nothing before it match themselves once escaped.

  $ cat > groups.mori <<'MORI'
  > let date = /(\d{4})-(?<month>\d{2})/
  > let close = /x)/
  > let rule = /*=/
  > MORI
  $ mori parse --json groups.mori | grep -E '"(code|message|title|replacement)"'
      "code": "E0039",
      "title": "invalid regex",
      "message": "a plain group would capture text that no name can reach",
          "title": "group without capturing",
              "replacement": "(?:"
      "code": "E0039",
      "title": "invalid regex",
      "message": "this `)` closes no group",
          "title": "match a literal `)`",
              "replacement": "\\)"
      "code": "E0039",
      "title": "invalid regex",
      "message": "`*` has nothing before it to repeat",
          "title": "match a literal `*`",
              "replacement": "\\*"

A backwards range or count is swapped. A repeated anchor loses its repeat, and a
repeat cannot repeat again.

  $ cat > counts.mori <<'MORI'
  > let a = /[z-a]x{5,2}/
  > let b = /^*x/
  > let c = /x**/
  > MORI
  $ mori parse counts.mori
  (let a /[z-a]x{5,2}/)
  (let b /^*x/)
  (let c /x**/)
  error[E0039]: the range `z-a` runs backwards
   --> counts.mori:1:11
    |
  1 | let a = /[z-a]x{5,2}/
    |           ^^^
    = help: swap its ends
  
  error[E0039]: the count {5,2} runs backwards
   --> counts.mori:1:16
    |
  1 | let a = /[z-a]x{5,2}/
    |                ^^^^^
    = help: swap its bounds
  
  error[E0039]: an anchor matches a position, so repeating it means nothing
   --> counts.mori:2:10
    |
  2 | let b = /^*x/
    |          ^^
    = help: remove the repeat
  
  error[E0039]: a repeat cannot repeat again
   --> counts.mori:3:12
    |
  3 | let c = /x**/
    |            ^
    = note: group it first, as in `(?:a{2})+`
  
  [1]

Unknown escapes, backreferences, lookaround and unclosed groups and classes have no
single right edit, so their notes say what to write instead.

  $ cat > missing.mori <<'MORI'
  > let a = /\q\1/
  > let b = /x(?=y)/
  > let c = /[abc/
  > let d = /(?:ab/
  > let e = /a{x}/
  > MORI
  $ mori parse missing.mori 2>&1 | grep -E "^error|= (note|help)"
  error[E0039]: `\q` is not a regex escape
    = note: the escapes are `\d \w \s \D \W \S \b \B \n \t \r` and `\u{...}`
  error[E0039]: Mori regexes have no backreferences
    = note: name the group, `(?<name>...)`, and compare the capture in code
  error[E0039]: Mori regexes have no lookaround
    = note: match more text and pick out the part you want with a named capture
  error[E0039]: this character class has no closing `]`
    = note: a `[` that matches itself is written `\[`
  error[E0039]: this group has no closing `)`
    = note: a `(` that matches itself is written `\(`
  error[E0039]: a `{` starts a repeat count, such as `{2,5}`
    = help: match a literal `{`

A capture's name becomes a field and a binding, so it is lowercase, not a keyword, and
used once per regex (E0040). A capitalized name is lowercased.

  $ cat > names.mori <<'MORI'
  > let a = /(?<Year>\d{4}) (?<type>\w+)/
  > let b = /(?<n>\d+) (?<n>\d+)/
  > MORI
  $ mori parse names.mori 2>&1 | grep -v "^ *(let"
  error[E0040]: `Year` is capitalized, but a capture becomes a field, which is lowercase
   --> names.mori:1:13
    |
  1 | let a = /(?<Year>\d{4}) (?<type>\w+)/
    |             ^^^^
    = help: lowercase it
  
  error[E0040]: `type` is a keyword, so no field or binding can have that name
   --> names.mori:1:28
    |
  1 | let a = /(?<Year>\d{4}) (?<type>\w+)/
    |                            ^^^^
  
  error[E0040]: the capture `n` appears twice
   --> names.mori:2:23
    |
  2 | let b = /(?<n>\d+) (?<n>\d+)/
    |                       ^
    |             - first here
    = note: each named capture becomes one field of the match
  
