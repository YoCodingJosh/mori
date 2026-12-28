A program does not stop when its output cannot be written, as on a full disk. Its end says why, and it
fails (D0176). /dev/full, which only Linux has,
refuses every byte, as a full disk does.

  $ cat > full.mori <<'MORI'
  > let big = "x".repeat(100_000)
  > print("small")
  > if env.args.length() > 0 { print(big) }
  > env.stdio.print_error("going on")
  > MORI
  $ mori build --check-leaks full.mori
  $ for run in "mori run full.mori" ./full; do
  >   $run > /dev/full; echo $?
  >   $run more > /dev/full; echo $?
  > done
  going on
  error: cannot write to standard output: No space left on device
  1
  going on
  error: cannot write to standard output: No space left on device
  1
  going on
  error: cannot write to standard output: No space left on device
  1
  going on
  error: cannot write to standard output: No space left on device
  1

A crash keeps its own code, and so does a `main` that fails.

  $ cat > crash.mori <<'MORI'
  > print("small")
  > print("#{[1][4]}")
  > MORI
  $ cat > failing.mori <<'MORI'
  > module Failing
  > pub fn main(env: Env) -> Result[(), String] {
  >   env.stdio.print("small")
  >   Err("no luck")
  > }
  > MORI
  $ mori build --check-leaks crash.mori && mori build --check-leaks failing.mori
  $ for run in "mori run crash.mori" ./crash "mori run failing.mori" ./failing; do
  >   $run > /dev/full; echo $?
  > done
  crash: index 4 is out of bounds for a list of length 1
    at crash.mori:2:10
  error: cannot write to standard output: No space left on device
  101
  crash: index 4 is out of bounds for a list of length 1
    at crash.mori:2:10
  error: cannot write to standard output: No space left on device
  101
  error: no luck
  error: cannot write to standard output: No space left on device
  1
  error: no luck
  error: cannot write to standard output: No space left on device
  1

The other commands say so as well, and give the code they would have given when it is standard error
that is full.

  $ echo 'test "a" { assert 1 == 1 }' > passing.mori
  $ echo 'let x: Int = ""' > wrong.mori
  $ for command in "test passing.mori" "check --json wrong.mori" "dump core full.mori" --version; do
  >   mori $command > /dev/full; echo $?
  > done
  mori: cannot write to standard output: No space left on device
  1
  mori: cannot write to standard output: No space left on device
  1
  mori: cannot write to standard output: No space left on device
  1
  mori: cannot write to standard output: No space left on device
  1
  $ mori check wrong.mori 2> /dev/full
  [1]
  $ mori run crash.mori 2> /dev/full
  small
  [101]
