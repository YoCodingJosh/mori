`mori test --explore` runs the tests as usual, then runs those that call `simulate` again with new
seeds until its time is up or one fails (D0172). This counter loses an update under about one seed
in eleven, and the five runs that its test always makes miss it.

  $ cat > race.mori <<'MORI'
  > actor Counter {
  >   state count: Int = 0
  > 
  >   on get() -> Int {
  >     count
  >   }
  > 
  >   on set(_ n: Int) {
  >     count = n
  >   }
  > }
  > 
  > actor Client(counter: Ref[Counter]) {
  >   on bump() -> Bool {
  >     let seen = counter.get()
  >     counter.set(seen + 1)
  >     true
  >   }
  > }
  > 
  > actor Noise {
  >   on ping() -> Bool {
  >     true
  >   }
  > }
  > 
  > fn race() -> Int {
  >   let counter = spawn Counter()
  >   let noise = spawn Noise()
  >   let a = spawn Client(counter)
  >   let b = spawn Client(counter)
  >   let first = async a.bump()
  >   noise.ping()
  >   noise.ping()
  >   noise.ping()
  >   let second = async b.bump()
  >   Task.await_all([first, second])
  >   counter.get()
  > }
  > 
  > test "without simulation, the race hides" {
  >   assert race() == 2
  > }
  > 
  > test "no update is lost" {
  >   simulate(runs: 5) { sim ->
  >     assert race() == 2
  >   }
  > }
  > MORI
  $ cat > fixed.mori <<'MORI'
  > actor Counter {
  >   state count: Int = 0
  > 
  >   on incr() -> Int {
  >     count += 1
  >     count
  >   }
  > }
  > 
  > test "one message has no race" {
  >   simulate(runs: 2) { sim ->
  >     let counter = spawn Counter()
  >     Task.await_all([async counter.incr(), async counter.incr()])
  >     assert counter.incr() == 3
  >   }
  > }
  > MORI
  $ mori test fixed.mori race.mori
  test "one message has no race" ... ok (2 runs)
  1 passed, 0 failed
  test "without simulation, the race hides" ... ok
  test "no update is lost" ... ok (5 runs)
  2 passed, 0 failed

Exploring takes both files' tests in turn, and finds the race. The seed and the number of runs it
took are new each time.

  $ mori test --explore 1h fixed.mori race.mori > found.txt; echo "exits with $?"
  exits with 1
  $ sed 's/[0-9a-f]\{16\}/SEED/g; s/after [0-9]* new runs*/after N new runs/' found.txt
  test "one message has no race" ... ok (2 runs)
  1 passed, 0 failed
  test "without simulation, the race hides" ... ok
  test "no update is lost" ... ok (5 runs)
  2 passed, 0 failed
  test "no update is lost" ... FAILED
    assertion failed: race() == 2
    left:  1
    right: 2
    in run 1 of 1 (seed SEED); `mori test --seed SEED race.mori` replays it
    at race.mori:47:12 in a block
    at race.mori:46:3
  a test failed after N new runs

The command it prints replays the failure.

  $ sh -c "$(sed -n 's/.*`\(mori test[^`]*\)` replays.*/\1/p' found.txt)" > replay.txt; echo "exits with $?"
  exits with 1
  $ grep -A 6 FAILED found.txt > expected.txt; grep -A 6 FAILED replay.txt | cmp - expected.txt && echo same
  same

Tests that go on passing are explored until the time is up.

  $ mori test --explore 200ms fixed.mori > passed.txt; echo "exits with $?"
  exits with 0
  $ sed 's/explored [0-9]* new runs/explored N new runs/' passed.txt
  test "one message has no race" ... ok (2 runs)
  1 passed, 0 failed
  explored N new runs of 1 test in 200ms

A test that fails as usual is reported as usual, and nothing is explored.

  $ printf 'test "adds" {\n  assert 1 + 1 == 3\n}\n' > wrong.mori
  $ mori test --explore 1h fixed.mori wrong.mori
  test "one message has no race" ... ok (2 runs)
  1 passed, 0 failed
  test "adds" ... FAILED
    assertion failed: 1 + 1 == 3
    left:  2
    right: 3
    at wrong.mori:2:10
  0 passed, 1 failed
  [1]

With no `simulate` there is nothing to explore, which is a mistake to report.

  $ printf 'test "adds" {\n  assert 1 + 1 == 2\n}\n' > plain.mori
  $ mori test --explore 1h plain.mori
  test "adds" ... ok
  1 passed, 0 failed
  no test calls `simulate`, so there is nothing to explore
  [1]

The time is a `Duration` as Mori writes one, more than zero, and `--seed` asks for something else.

  $ for time in 10 0s soon -1s 99999999999h; do
  >   mori test "--explore=$time" plain.mori 2>&1 | tr -s ' \n' ' ' | grep -o 'option .*'
  > done
  option --explore: `10` is not a time: write one as `30s`, `10m` or `1h` 
  option --explore: `0s` is not a time: write one as `30s`, `10m` or `1h` 
  option --explore: `soon` is not a time: write one as `30s`, `10m` or `1h` 
  option --explore: `-1s` is not a time: write one as `30s`, `10m` or `1h` 
  option --explore: `99999999999h` is not a time: write one as `30s`, `10m` or `1h` 
  $ mori test --explore 1s --seed 1 plain.mori 2> error.txt; echo "exits with $?"
  exits with 124
  $ grep -o -e '--seed replays.*' error.txt
  --seed replays one run and --explore looks for new ones: give one
