`/` starts a regex only where the parser expects an operand (D0002). Until the parser
lands in M3, `mori parse --tokens` guesses as it would: a regex follows an operator, an
opening bracket or a keyword such as `match`, or starts a line outside brackets. A `/`
after an operand divides, and one in an import path is a plain slash.

  $ cat > regex.mori <<'MORI'
  > import std/json
  > let half = total / 2
  > let rate = (now - last) / every
  > if line =~ /^(?<key>[a-z_]+)\s*=\s*(?<value>.*)$/i {
  >   continue
  > }
  > match path {
  >   /^\/(?<raw>[\w-]{6,10})$/ -> serve(raw)
  >   /=+/ -> rule()
  > }
  > MORI
  $ mori parse --tokens regex.mori
     1:1-1:7         keyword import
     1:8-1:11        lower std
     1:11-1:12       /
     1:12-1:16       lower json
  nl 2:1-2:4         keyword let
     2:5-2:9         lower half
     2:10-2:11       =
     2:12-2:17       lower total
     2:18-2:19       /
     2:20-2:21       int 2
  nl 3:1-3:4         keyword let
     3:5-3:9         lower rate
     3:10-3:11       =
     3:12-3:13       (
     3:13-3:16       lower now
     3:17-3:18       -
     3:19-3:23       lower last
     3:23-3:24       )
     3:25-3:26       /
     3:27-3:32       lower every
  nl 4:1-4:3         keyword if
     4:4-4:8         lower line
     4:9-4:11        =~
     4:12-4:51       regex /^(?<key>[a-z_]+)\s*=\s*(?<value>.*)$/i
     4:52-4:53       {
  nl 5:3-5:11        keyword continue
  nl 6:1-6:2         }
  nl 7:1-7:6         keyword match
     7:7-7:11        lower path
     7:12-7:13       {
  nl 8:3-8:28        regex /^\/(?<raw>[\w-]{6,10})$/
     8:29-8:31       ->
     8:32-8:37       lower serve
     8:37-8:38       (
     8:38-8:41       lower raw
     8:41-8:42       )
  nl 9:3-9:7         regex /=+/
     9:8-9:10        ->
     9:11-9:15       lower rule
     9:15-9:16       (
     9:16-9:17       )
  nl 10:1-10:2       }
  nl 11:1-11:1       eof

A regex ends at its first unescaped `/`, on the same line, and takes only the flags `i`,
`m` and `s`, once each.

  $ cat > bad-regex.mori <<'MORI'
  > let path = /^\/files
  > let word = /forest/gii
  > MORI
  $ mori parse --tokens bad-regex.mori 2>&1 >/dev/null
  error[E0015]: this regex has no closing `/`
   --> bad-regex.mori:1:12
    |
  1 | let path = /^\/files
    |            ^^^^^^^^^
    = note: a `/` inside a regex is written `\/`
  
  error[E0016]: `g` is not a regex flag
   --> bad-regex.mori:2:20
    |
  2 | let word = /forest/gii
    |                    ^
    = note: the flags are `i` (ignore case), `m` (multiline) and `s` (dot matches newline)
    = help: remove the flag
  
  error[E0016]: the flag `i` appears twice
   --> bad-regex.mori:2:22
    |
  2 | let word = /forest/gii
    |                      ^
    = help: remove the flag
  
  [1]
