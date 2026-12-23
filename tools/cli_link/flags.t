Use only a static archive in the directory specified by Zarith. Missing,
relative or ambiguous library paths leave the installed link flags alone.

  $ echo "Extra C object files: -lzarith -L$PWD -lgmp" > info
  $ ./cli_link.exe auto < info
  ()
  $ touch libgmp.a
  $ ./cli_link.exe auto < info > actual
  $ printf '(-ccopt "%s/libgmp.a" -ccopt -Wl,-dead_strip_dylibs)\n' "$PWD" > expected
  $ cmp expected actual
  $ ./cli_link.exe 0 < info
  ()
  $ echo 'Extra C object files: -lzarith -L. -lgmp' | ./cli_link.exe auto
  ()
  $ echo "Extra C object files: -lzarith -L$PWD -L/other -lgmp" | ./cli_link.exe auto
  ()
  $ echo 'Extra C object files: -lzarith -lgmp' | ./cli_link.exe auto
  ()
