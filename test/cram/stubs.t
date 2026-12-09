Each subcommand whose milestone has not landed names that milestone and exits
with code 2. Remove a line here when its subcommand is implemented.

  $ mori parse hello.mori
  mori parse: not implemented yet (arrives in M3); try --tokens
  [2]
  $ mori check hello.mori
  mori check: not implemented yet (arrives in M6)
  [2]
  $ mori fmt hello.mori
  mori fmt: not implemented yet (arrives in M4)
  [2]
  $ mori run hello.mori
  mori run: not implemented yet (arrives in M7)
  [2]
  $ mori test hello.mori
  mori test: not implemented yet (arrives in M7)
  [2]
  $ mori explain E0412
  mori explain: not implemented yet (arrives in M3)
  [2]

Stubs accept no arguments too, so they never fail with a usage error first.

  $ mori parse
  mori parse: not implemented yet (arrives in M3); try --tokens
  [2]
