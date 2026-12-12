Each subcommand whose milestone has not landed names that milestone and exits
with code 2. Remove a line here when its subcommand is implemented.

  $ mori run hello.mori
  mori run: not implemented yet (arrives in M7)
  [2]
  $ mori test hello.mori
  mori test: not implemented yet (arrives in M7)
  [2]

Stubs accept no arguments too, so they never fail with a usage error first.
