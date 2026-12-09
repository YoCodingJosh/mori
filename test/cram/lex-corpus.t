hello, the first corpus program, as tokens. Its leading comments ride on the first
token, and each interpolation splits a string into pieces.

  $ mori parse --tokens ../../examples/hello.mori
     1:1-1:89        comment " hello: the smallest Mori program. A file with no `module` header is a script: it runs"
  nl 2:1-2:70        comment " top to bottom and has `print` in scope without importing anything."
  nl 4:1-4:4         keyword let
     4:5-4:9         lower name
     4:10-4:11       =
     4:12-4:18       string "Mori"
  nl 5:1-5:4         keyword let
     5:5-5:12        lower meaning
     5:13-5:14       =
     5:15-5:23       string "forest"
  nl 7:1-7:6         lower print
     7:6-7:7         (
     7:7-7:22        string "Hello, world!"
     7:22-7:23       )
  nl 8:1-8:6         lower print
     8:6-8:7         (
     8:7-8:10        string-head ""
     8:10-8:14       lower name
     8:14-8:30       string-middle " (森) means \""
     8:30-8:37       lower meaning
     8:37-8:42       string-tail "\"."
     8:42-8:43       )
  nl 9:1-9:6         lower print
     9:6-9:7         (
     9:7-9:10        string-head ""
     9:10-9:14       lower name
     9:14-9:22       string-middle " has "
     9:22-9:26       lower name
     9:26-9:27       .
     9:27-9:33       lower length
     9:33-9:34       (
     9:34-9:35       )
     9:35-9:60       string-middle " letters, and 6 * 7 = "
     9:60-9:61       int 6
     9:62-9:63       *
     9:64-9:65       int 7
     9:65-9:68       string-tail "."
     9:68-9:69       )
  nl 10:1-10:1       eof
