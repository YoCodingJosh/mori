A triple-quoted string removes the closing line's indentation from every line and drops
the newlines after the opening quotes and before the closing ones. Interpolation works as
in other strings, and a CRLF line ending becomes a plain newline.

  $ printf 'print("""\n  <html>\n    <title>#{page.title ?? "Untitled"}</title>\n\n  #{page.html.join("\\n")}\n  </html>\n  """)\nlet empty = """\n  """\nlet crlf = """\r\n  a\r\n  b\r\n  """\n' > triple.mori
  $ mori parse --tokens triple.mori
     1:1-1:6         lower print
     1:6-1:7         (
     1:7-3:14        triple-head "<html>\n  <title>"
     3:14-3:18       lower page
     3:18-3:19       .
     3:19-3:24       lower title
     3:25-3:27       ??
     3:28-3:38       string "Untitled"
     3:38-5:5        triple-middle "</title>\n\n"
     5:5-5:9         lower page
     5:9-5:10        .
     5:10-5:14       lower html
     5:14-5:15       .
     5:15-5:19       lower join
     5:19-5:20       (
     5:20-5:24       string "\n"
     5:24-5:25       )
     5:25-7:6        triple-tail "\n</html>"
     7:6-7:7         )
  nl 8:1-8:4         keyword let
     8:5-8:10        lower empty
     8:11-8:12       =
     8:13-9:6        triple ""
  nl 10:1-10:4       keyword let
     10:5-10:9       lower crlf
     10:10-10:11     =
     10:12-13:6      triple "a\nb"
  nl 14:1-14:1       eof

The text starts on the line after the opening quotes, the closing quotes start their own
line, and every line has at least their indentation. Each rule has its own code, and the
string still becomes a token.

  $ cat > layout.mori <<'MORI'
  > let a = """inline"""
  > let b = """ stray
  >   text
  >   """
  > let c = """
  >   x
  >   y """
  > let d = """
  >     deep
  >   shallow
  >     """
  > MORI
  $ mori parse --tokens layout.mori
     1:1-1:4         keyword let
     1:5-1:6         lower a
     1:7-1:8         =
     1:9-1:21        triple "inline"
  nl 2:1-2:4         keyword let
     2:5-2:6         lower b
     2:7-2:8         =
     2:9-4:6         triple "text"
  nl 5:1-5:4         keyword let
     5:5-5:6         lower c
     5:7-5:8         =
     5:9-7:8         triple "x\ny "
  nl 8:1-8:4         keyword let
     8:5-8:6         lower d
     8:7-8:8         =
     8:9-11:8        triple "deep\nshallow"
  nl 12:1-12:1       eof
  error[E0012]: a triple-quoted string starts on the line after its opening `"""`
   --> layout.mori:1:9
    |
  1 | let a = """inline"""
    |         ^^^^^^^^^^^^
    = note: for text on one line, use an ordinary string: "..."
  
  error[E0012]: a triple-quoted string starts on the line after its opening `"""`
   --> layout.mori:2:13
    |
  2 | let b = """ stray
    |             ^^^^^
  
  error[E0013]: the closing `"""` must start its own line
   --> layout.mori:7:5
    |
  7 |   y """
    |     ^^^
    = note: the whitespace before the closing `"""` is removed from every line
  
  error[E0014]: this line is indented less than the closing `"""`
    --> layout.mori:10:1
     |
  10 |   shallow
     | ^^
     = note: every line must start with the whitespace before the closing `"""`
  
  [1]

An interpolation that runs into the closing line ends there, and lexing resumes after the
string. A string that never closes takes the rest of the file.

  $ cat > unclosed.mori <<'MORI'
  > let e = """
  >   #{oops
  >   """
  > let f = """
  >   never closed
  > MORI
  $ mori parse --tokens unclosed.mori
     1:1-1:4         keyword let
     1:5-1:6         lower e
     1:7-1:8         =
     1:9-2:5         triple-head ""
     2:5-2:9         lower oops
  nl 3:3-3:6         triple-tail ""
  nl 4:1-4:4         keyword let
     4:5-4:6         lower f
     4:7-4:8         =
     4:9-6:1         triple "  never closed\n"
     6:1-6:1         eof
  error[E0008]: this interpolation has no closing `}`
   --> unclosed.mori:2:3
    |
  2 |   #{oops
    |   ^^
  
  error[E0011]: this triple-quoted string has no closing `"""`
   --> unclosed.mori:4:9
    |
  4 | let f = """
    |         ^^^
  
  [1]
