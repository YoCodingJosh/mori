The functions on Floats (D0169), interpreted and built. Both ask the same C library, so even the last
digit is the same.

  $ both() {
  >   mori run "$1.mori" > run.txt 2>&1; echo "[$?]" >> run.txt
  >   for how in --check-leaks --release; do
  >     mori build $how "$1.mori" || return 1
  >     ./"$1" > built.txt 2>&1; echo "[$?]" >> built.txt
  >     diff run.txt built.txt || return 1
  >   done
  >   cat run.txt
  > }

Rounding: a tie goes to the even number, and the closest number under a half goes down.

  $ cat > round.mori <<'MORI'
  > let xs = [2.5, 3.5, -2.5, 0.5, -0.5, 0.49999999999999994, 2.4, -2.6, 4503599627370495.5, 1e300]
  > print("#{xs.map { it.round() }}")
  > print("#{xs.map { it.floor() }}")
  > print("#{xs.map { it.ceil() }}")
  > print("#{xs.map { it.abs() }}")
  > print("#{xs.drop_last(1).map { it.to_int() }}")
  > let nan = 0.0 / 0.0
  > let inf = 1.0 / 0.0
  > print("#{nan.round()} #{nan.abs()} #{inf.floor()} #{(-inf).ceil()} #{(-inf).abs()}")
  > print("#{(-9223372036854775808.0).to_int()} #{9223372036854774784.0.to_int()}")
  > print("#{(-3).abs()} #{3.abs()} #{(-2.50d).abs()} #{0d.abs()}")
  > MORI
  $ both round
  [2.0, 4.0, -2.0, 0.0, -0.0, 0.0, 2.0, -3.0, 4503599627370496.0, 1e+300]
  [2.0, 3.0, -3.0, 0.0, -1.0, 0.0, 2.0, -3.0, 4503599627370495.0, 1e+300]
  [3.0, 4.0, -2.0, 1.0, -0.0, 1.0, 3.0, -2.0, 4503599627370496.0, 1e+300]
  [2.5, 3.5, 2.5, 0.5, 0.5, 0.49999999999999994, 2.4, 2.6, 4503599627370495.5, 1e+300]
  [2, 3, -2, 0, 0, 0, 2, -2, 4503599627370495]
  NaN NaN Infinity -Infinity Infinity
  -9223372036854775808 9223372036854774784
  3 3 2.50 0
  [0]

The C library's functions, of constants and of numbers a program works out. Their last digit is the
system's own: macOS's `tan` ends in another than glibc's.

  $ cat > library.mori <<'MORI'
  > import std/random.Random
  > 
  > print("#{1.0.sin()} #{1.0.cos()} #{(1.0.tan() - 1.5574077246549023).abs() < 1.0e-15} #{1.0.exp()} #{10.0.ln()} #{10.0.log2()} #{2.0.log10()}")
  > print("#{1.0.atan2(2.0)} #{0.0.atan2(-1.0) == pi} #{(-1.0).atan2(0.0)} #{pi.sin()}")
  > print("#{(-1.0).ln()} #{0.0.ln()} #{1000.0.exp()} #{(1.0 / 0.0).sin()}")
  > 
  > // Every digit of these goes into the total, so one that differed would show.
  > let rng = Random.seeded(3)
  > var total = 0
  > for _ in 0..<5_000 {
  >   let x = rng.float() * 20.0 - 10.0
  >   for y in [x.sin(), x.cos(), x.tan(), x.exp(), x.abs().ln(), x.abs().log2(), x.abs().log10(), x.atan2(3.0)] {
  >     for c in "#{y}".to_utf8().to_list() { total = (total * 31 + c.to_int()) % 1_000_000_007 }
  >   }
  > }
  > print("total #{total}")
  > MORI
  $ both library | grep -v '^total'
  0.8414709848078965 0.5403023058681398 true 2.718281828459045 2.302585092994046 3.321928094887362 0.3010299956639812
  0.4636476090008061 true -1.5707963267948966 1.2246467991473532e-16
  NaN -Infinity Infinity NaN
  [0]

A number with no Int crashes, as overflow does.

  $ cat > nan.mori <<'MORI'
  > let none: List[Float] = []
  > print("#{(none.sum() / none.length().to_float()).to_int()}")
  > MORI
  $ both nan
  crash: NaN does not fit in an Int
    at nan.mori:2:10
  [101]
  $ cat > large.mori <<'MORI'
  > print("#{9223372036854775808.0.to_int()}")
  > MORI
  $ both large
  crash: 9.223372036854776e+18 does not fit in an Int
    at large.mori:1:10
  [101]
  $ cat > smallest.mori <<'MORI'
  > print("#{(-9_223_372_036_854_775_807 - 1).abs()}")
  > MORI
  $ both smallest
  crash: integer overflow
    at stdlib/prelude.mori:115:17 in Int.abs()
    at smallest.mori:1:10
  [101]
