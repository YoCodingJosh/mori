The same command on an unchanged file must execute the tests each time.
Only standard input changes between these two invocations.

  $ cat > input.mori <<'MORI'
  > import std/script.stdin
  > test "reads stdin" {
  >   assert stdin.read_all() == "yes"
  > }
  > test "schedules" {
  >   simulate(runs: 3) { _ -> assert true }
  > }
  > MORI
  $ printf yes | mori test input.mori
  test "reads stdin" ... ok
  test "schedules" ... ok (3 runs)
  2 passed, 0 failed
  $ printf no | mori test input.mori
  test "reads stdin" ... FAILED
    assertion failed: stdin.read_all() == "yes"
    left:  "no"
    right: "yes"
    at input.mori:3:10
  test "schedules" ... ok (3 runs)
  1 passed, 1 failed
  [1]

Cmdliner still handles options after a path, the end of options, and help.
An empty file list reaches Mori's own diagnostic.

  $ printf yes | mori test input.mori --seed=42 > replay
  $ cp input.mori './-input file.mori'
  $ printf yes | mori test --seed 42 -- '-input file.mori' > dashed
  $ cmp replay dashed
  $ cat replay
  test "reads stdin" ... ok
  test "schedules" ... ok (1 run)
  2 passed, 0 failed
  $ mori test --help=plain > help
  $ grep -q 'mori-test' help
  $ mori test input.mori --help=plain > after
  $ cmp help after
  $ mori test input.mori --unknown 2> err
  [124]
  $ grep -q -- '--unknown' err
  $ mori test > out
  mori test: give one or more files, or run it in a project, which has a `mori.toml`
  [1]
  $ test ! -s out

Built-ins can be passed as functions, selected by a method call or looked up
by source position. An additional standard module forces a full recheck.
Switch between both paths in one process to catch any shared state.

  $ cat > builtins.mori <<'MORI'
  > test "primitives" {
  >   let larger: (Int, Int) -> Int = max
  >   assert larger(4, 9).to_float().sqrt() == 3.0
  >   assert [1, 3, 2].map { min(2, it) } == [1, 2, 2]
  > }
  > print("#{max(1, 4).to_float().sqrt()}")
  > MORI
  $ (echo 'import std/json'; cat builtins.mori) > more.mori
  $ mori test builtins.mori more.mori builtins.mori
  test "primitives" ... ok
  1 passed, 0 failed
  test "primitives" ... ok
  1 passed, 0 failed
  test "primitives" ... ok
  1 passed, 0 failed
  $ mori query def builtins.mori:2:35 > before
  $ grep -q 'stdlib/prelude.mori:.*function `max(_:_:)`' before
  $ mori query def more.mori:3:35 > after
  $ cmp before after
  $ mori dump core builtins.mori > core
  $ mori dump core more.mori > rechecked
  $ cmp core rechecked
