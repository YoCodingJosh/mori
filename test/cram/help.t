The help lists every subcommand.

  $ mori --help=plain
  NAME
         mori - the Mori compiler and interpreter
  
  SYNOPSIS
         mori [COMMAND] …
  
  DESCRIPTION
         Mori is a statically typed, actor-based language. This is its
         bootstrap compiler and interpreter. Subcommands that are not
         implemented yet exit with code 2.
  
  COMMANDS
         add [OPTION]… [SOURCE] [VERSION]
             Add a package to the project, or install those it lists.
  
         bindgen [--from=LIBRARY] [OPTION]… HEADER
             Write Mori declarations for the functions a C header declares.
  
         build [OPTION]… [FILE]
             Compile a program to a native binary, through C.
  
         check [OPTION]… [FILE]…
             Check files and report diagnostics.
  
         doc [--json] [--output=DIR] [--std] [OPTION]…
             Write the reference of what the project offers, from its doc
             comments.
  
         dump COMMAND …
             Print what the compiler makes of a program, for tests.
  
         explain [OPTION]… [CODE]…
             Explain an error code, such as E0005, in long form.
  
         fmt [--check] [OPTION]… [PATH]…
             Format files in Mori's canonical style.
  
         lsp [--stdio] [OPTION]…
             Run the language server, which an editor starts and talks to.
  
         new [OPTION]… NAME
             Make a project: a directory with a mori.toml and a first program.
  
         parse [--json] [--tokens] [OPTION]… [FILE]…
             Print a file's syntax tree, its tokens, or its diagnostics as
             JSON.
  
         query COMMAND …
             Answer questions about a program, as a language server would.
  
         run [--seed=SEED] [OPTION]… [FILE]…
             Run a program or script.
  
         test [--explore=TIME] [--seed=SEED] [OPTION]… [FILE]…
             Run test blocks, property tests and doc examples.
  
         version [OPTION]…
             Print the version of mori.
  
  COMMON OPTIONS
         --help[=FMT] (default=auto)
             Show this help in format FMT. The value FMT must be one of auto,
             pager, groff or plain. With auto, the format is pager or plain
             whenever the TERM env var is dumb or undefined.
  
         --version
             Show version information.
  
  EXIT STATUS
         mori exits with:
  
         0   on success.
  
         123 on indiscriminate errors reported on standard error.
  
         124 on command line parsing errors.
  
         125 on unexpected internal errors (bugs).
  

With no subcommand, mori shows the same help instead of a usage error.

  $ TERM=dumb mori > bare.txt
  $ mori --help=plain > help.txt
  $ cmp bare.txt help.txt
