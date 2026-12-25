`mori lsp` is the language server (D0144). An editor starts it and talks to it over standard
input and output, each message after a header with its length. lsp_test.ml has what it answers;
this has the command around it.

  $ export MORI_CACHE_DIR=$PWD/cache
  $ frame() { printf 'Content-Length: %d\r\n\r\n%s' "$(printf %s "$1" | wc -c)" "$1"; }
  $ lines() { tr -d '\r' | sed -e 's/}Content-Length/}\nContent-Length/g' | grep '^{'; }

  $ cat > session.sh <<'SH'
  > frame '{"id":1,"method":"initialize","params":{"capabilities":{}}}'
  > frame '{"method":"initialized","params":{}}'
  > frame '{"method":"textDocument/didOpen","params":{"textDocument":{"uri":"file:///p/a.mori","version":1,"text":"let n = max(1, 2)\nlet m: Int = \"森\"\n"}}}'
  > frame '{"id":2,"method":"textDocument/definition","params":{"textDocument":{"uri":"file:///p/a.mori"},"position":{"line":0,"character":9}}}'
  > frame '{"id":3,"method":"shutdown"}'
  > frame '{"method":"exit"}'
  > SH
  $ . ./session.sh > session
  $ mori lsp --stdio < session > replies
  $ lines < replies | sed -e "s|$PWD|DIR|" -e 's/stdlib-[0-9a-f]*/stdlib-HASH/'
  {"jsonrpc":"2.0","id":1,"result":{"capabilities":{"positionEncoding":"utf-16","textDocumentSync":{"openClose":true,"change":1,"save":true},"hoverProvider":true,"definitionProvider":true,"referencesProvider":true,"renameProvider":{"prepareProvider":true},"completionProvider":{"triggerCharacters":[".","/"]},"signatureHelpProvider":{"triggerCharacters":["(",","]},"documentSymbolProvider":true,"documentFormattingProvider":true,"codeActionProvider":{"codeActionKinds":["quickfix"]}},"serverInfo":{"name":"mori","version":"0.1.0-dev"}}}
  {"jsonrpc":"2.0","id":2,"result":[{"uri":"file://DIR/cache/stdlib-HASH/prelude.mori","range":{"start":{"line":37,"character":7},"end":{"line":37,"character":10}}}]}
  {"jsonrpc":"2.0","id":3,"result":null}

The definition is in a copy of the standard library's source, made for the editor to open. It
is read-only, since changing it would change nothing.

  $ grep -c 'pub fn max' cache/stdlib-*/prelude.mori
  1
  $ ls -l cache/stdlib-*/prelude.mori | cut -c1-10
  -r--r--r--

Header names may be in any case, with others beside them. The end of the input without `exit`
is a failure, and so is a stream that holds no messages.

  $ printf 'Content-Type: x\r\ncontent-length: 59\r\n\r\n{"id":1,"method":"initialize","params":{"capabilities":{}}}' | mori lsp | lines | cut -c1-50
  {"jsonrpc":"2.0","id":1,"result":{"capabilities":{
  $ mori lsp < /dev/null
  [1]
  $ printf 'hello\r\n\r\n' | mori lsp
  mori lsp: a message has no Content-Length
  [1]
