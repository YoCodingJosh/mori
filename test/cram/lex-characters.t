Characters that start no token are errors with their own code, and lexing carries on
after them. A `;` at the end of a line comes with a fix that removes it.

  $ cat > chars.mori <<'MORI'
  > let total = price $ 2;
  > let café = 1
  > MORI
  $ mori parse --tokens chars.mori
     1:1-1:4         keyword let
     1:5-1:10        lower total
     1:11-1:12       =
     1:13-1:18       lower price
     1:21-1:22       int 2
  nl 2:1-2:4         keyword let
     2:5-2:8         lower caf
     2:10-2:11       =
     2:12-2:13       int 1
  nl 3:1-3:1         eof
  error[E0001]: unexpected character `$`
   --> chars.mori:1:19
    |
  1 | let total = price $ 2;
    |                   ^
  
  error[E0001]: unexpected character `;`
   --> chars.mori:1:22
    |
  1 | let total = price $ 2;
    |                      ^
    = note: a newline ends a statement in Mori, so no `;` is needed
    = help: remove the `;`
  
  error[E0001]: unexpected character `é`
   --> chars.mori:2:8
    |
  2 | let café = 1
    |        ^
    = note: identifiers and operators are ASCII
  
  [1]

Between two statements on a line, a `;` is where a newline goes. It ends the statement, so what
follows it is no error of its own.

  $ cat > semicolons.mori <<'MORI'
  > let x = 1; var y = 2;
  > if x < y { y = 3; print("less"); }
  > print("#{x; y}")
  > MORI
  $ mori check semicolons.mori
  error[E0001]: unexpected character `;`
   --> semicolons.mori:1:10
    |
  1 | let x = 1; var y = 2;
    |          ^
    = note: a newline ends a statement in Mori, so no `;` is needed
    = help: put the next statement on its own line
  
  error[E0001]: unexpected character `;`
   --> semicolons.mori:1:21
    |
  1 | let x = 1; var y = 2;
    |                     ^
    = note: a newline ends a statement in Mori, so no `;` is needed
    = help: remove the `;`
  
  error[E0001]: unexpected character `;`
   --> semicolons.mori:2:17
    |
  2 | if x < y { y = 3; print("less"); }
    |                 ^
    = note: a newline ends a statement in Mori, so no `;` is needed
    = help: put the next statement on its own line
  
  error[E0001]: unexpected character `;`
   --> semicolons.mori:2:32
    |
  2 | if x < y { y = 3; print("less"); }
    |                                ^
    = note: a newline ends a statement in Mori, so no `;` is needed
    = help: remove the `;`
  
  error[E0001]: unexpected character `;`
   --> semicolons.mori:3:11
    |
  3 | print("#{x; y}")
    |           ^
    = note: a newline ends a statement in Mori, so no `;` is needed
  
  error[E0017]: expected `}` to end the interpolation, found `y`
   --> semicolons.mori:3:13
    |
  3 | print("#{x; y}")
    |             ^
  
  [1]

A byte that is not UTF-8 is reported once per bad sequence.

  $ printf 'let x = \377\376 1\n' > bytes.mori
  $ mori parse --tokens bytes.mori
     1:1-1:4         keyword let
     1:5-1:6         lower x
     1:7-1:8         =
     1:12-1:13       int 1
  nl 2:1-2:1         eof
  error[E0002]: this byte is not valid UTF-8, which Mori source must be
   --> bytes.mori:1:9
    |
  1 | let x = �� 1
    |         ^
  
  error[E0002]: this byte is not valid UTF-8, which Mori source must be
   --> bytes.mori:1:10
    |
  1 | let x = �� 1
    |          ^
  
  [1]

A file that cannot be read has no source to point into, so it gets a plain message.

  $ mori parse --tokens missing.mori
  mori parse: cannot read missing.mori: No such file or directory
  [1]
