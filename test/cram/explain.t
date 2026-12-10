`mori explain` prints a code's page from docs/errors, whatever case the code is
written in.

  $ mori explain e0005 | head -3
  # E0005: unterminated string
  
  A string reaches the end of its line, or of the file, without a closing `"`.

An unknown code is an error.

  $ mori explain E9999
  mori explain: there is no code E9999
  [1]
