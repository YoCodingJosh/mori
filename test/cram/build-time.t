Time, built as run (M17). A Duration and an Instant are nanoseconds, each a block of its own
kind, and their arithmetic is the operators' (D0042): Durations add and subtract, scale by an
Int, and divide to an Int; an Instant moves by a Duration, and two subtract to the Duration
between them. A Duration shows in the largest unit that holds it exactly. The program's own
clock counts from the start of the run, and a sleep on it waits.

  $ cat > time.mori <<'MORI'
  > let d = 1500ms
  > print("#{[0s, 1s, 2m, 3h, 1500ms, 250us, 7ns, 90s, -2s]}")
  > print("#{d + 2s} #{d - 2s} #{d * 3} #{d / 4} #{10s / 3s} #{-d}")
  > print("#{1s < 2s} #{2s == 2000ms} #{3s >= 3s} #{1m > 59s} #{max(1s, 2s)} #{min(1s, 2s)}")
  > for text in ["10s", "2500ms", "1.5h", "3_000ms", "12", "1.s", "5 s", "7ns", "1_000_000ns", "0.1us", "s", ""] {
  >   print("#{text}: #{text.to_duration()}")
  > }
  > let start = env.clock.now()
  > env.clock.sleep(for: 20ms)
  > print("slept long enough: #{env.clock.now() - start >= 20ms}")
  > let later = start + 5s
  > print("#{later - start} #{later > start} #{later - 5s == start}")
  > let every = 1s
  > let earned = (later - start) / every
  > print("earned #{earned}, last #{start + every * earned - start}")
  > var names = %{2s => "two", 1s => "one"}
  > names[90s] = "ninety"
  > print("#{names} #{dbg(3s)}")
  > print("#{9223372036854775807ns + 1ns}")
  > MORI
  $ mori run time.mori > run.txt 2>&1
  [101]
  $ mori build --check-leaks time.mori && ./time > built.txt 2>&1
  [101]
  $ cat built.txt
  [0s, 1s, 2m, 3h, 1500ms, 250us, 7ns, 90s, -2s]
  3500ms -500ms 4500ms 375ms 3 -1500ms
  true true true true 2s 1s
  10s: Some(10s)
  2500ms: Some(2500ms)
  1.5h: Some(90m)
  3_000ms: Some(3s)
  12: None
  1.s: None
  5 s: None
  7ns: Some(7ns)
  1_000_000ns: Some(1ms)
  0.1us: Some(100ns)
  s: None
  : None
  slept long enough: true
  5s true true
  earned 5, last 5s
  [time.mori:18] 3s = 3s
  {2s: "two", 1s: "one", 90s: "ninety"} 3s
  crash: integer overflow
    at time.mori:19:10
  $ diff run.txt built.txt

Text for a duration past what 64 bits of nanoseconds hold is not one, on every processor (D0179).

  $ cat > long.mori <<'MORI'
  > for text in ["9223372036854775807ns", "9223372036854775808ns", "2562047h", "2562048h", "99999999999h"] {
  >   print("#{text}: #{text.to_duration()}")
  > }
  > MORI
  $ mori run long.mori
  9223372036854775807ns: Some(9223372036854775807ns)
  9223372036854775808ns: None
  2562047h: Some(2562047h)
  2562048h: None
  99999999999h: None
  $ mori run long.mori > run.txt && mori build --check-leaks long.mori && ./long | diff run.txt -

A whole number of any unit is exact, up to the most that fits, so a duration's text gives it back.

  $ cat > exact.mori <<'MORI'
  > for text in ["9223372036854775us", "9223372036854776us", "9223372036854ms", "9223372036855ms", "9223372036s", "9223372037s", "153722867m", "153722868m", "100000000000001us"] {
  >   print("#{text}: #{text.to_duration()}")
  > }
  > print("#{100000000000001us - 100000000000000us} #{9223372036854775us}")
  > print("#{100000000000001us == 100000000000001000ns}")
  > MORI
  $ mori run exact.mori
  9223372036854775us: Some(9223372036854775us)
  9223372036854776us: None
  9223372036854ms: Some(9223372036854ms)
  9223372036855ms: None
  9223372036s: Some(9223372036s)
  9223372037s: None
  153722867m: Some(153722867m)
  153722868m: None
  100000000000001us: Some(100000000000001us)
  1us 9223372036854775us
  true
  $ mori run exact.mori > run.txt && mori build --check-leaks exact.mori && ./exact | diff run.txt -
