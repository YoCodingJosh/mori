Decimals and BigInts, built as run (M15). The runtime computes them as the interpreter's
Decimal and Z do (D0072): a Decimal keeps its places through `+`, `-` and `*`, divides to
at most 20 places, rounding half to even, and equals another of the same value whatever
their places, as a map's key too. Literals are static blocks the compiler writes.

  $ cat > numbers.mori <<'MORI'
  > let price = 12.50d
  > let qty = 3.to_decimal()
  > let total = price * qty
  > print("#{price} #{qty} #{total} #{total.places()} #{price + 0.005d} #{price - 20d} #{-price}")
  > print("#{1d / 3d} #{2d / 3d} #{10d / 4d} #{1.00d / 8d} #{7.5d % 2d} #{-7.5d % 2d} #{(-1d) / 3d}")
  > print("#{0d == 0.00d} #{1.10d == 1.1d} #{1.1d < 1.11d} #{[3.5d, 1.25d, 2d].sum()} #{[3.5d, 1.25d, 2d].max()}")
  > print("#{12.5d.to_fixed(2)} #{2.345d.to_fixed(2)} #{2.355d.to_fixed(2)} #{(-2.345d).to_fixed(2)} #{0.5d.to_fixed(0)} #{1.5d.to_fixed(0)} #{99.995d.to_fixed(-1)}")
  > print("#{"-12.50".to_decimal()} #{" 7 ".to_decimal()} #{"1.".to_decimal()} #{".5".to_decimal()} #{"1e5".to_decimal()} #{"+0.010".to_decimal()}")
  > print("#{0.001d} #{-0.001d} #{100000000000000000000000000000.5d * 3d} #{12_000.50d}")
  > var seen = %{1.0d => "one"}
  > seen[1.00d] = "uno"
  > seen[2d] = "two"
  > print("#{seen} #{seen.length()} #{seen.get(2.000d)}")
  > let big = 2.to_big_int() ** 100
  > let small = 7.to_big_int()
  > print("#{big} #{-big} #{big / small} #{big % small} #{(-big) / small} #{(-big) % small} #{big * big - big}")
  > print("#{big > small} #{big == 2.to_big_int() ** 100} #{small ** 0} #{(0 - 3).to_big_int() ** 3}")
  > let huge: BigInt = 123456789012345678901234567890
  > let part: BigInt = 1234567890123
  > let zero: BigInt = 0
  > print("#{huge} #{huge / part} #{huge % part} #{zero} #{-zero} #{huge * zero}")
  > print("#{1d / 0d}")
  > MORI
  $ mori run numbers.mori > run.txt 2>&1
  [101]
  $ mori build --check-leaks numbers.mori && ./numbers > built.txt 2>&1
  [101]
  $ cat built.txt
  12.50 3 37.50 2 12.505 -7.50 -12.50
  0.33333333333333333333 0.66666666666666666667 2.5 0.125 1.5 -1.5 -0.33333333333333333333
  true true true 6.75 Some(3.5)
  12.50 2.34 2.36 -2.34 0 2 100
  Some(-12.50) Some(7) None None None Some(0.010)
  0.001 -0.001 300000000000000000000000000001.5 12000.50
  {1.00: "uno", 2: "two"} 2 Some("two")
  1267650600228229401496703205376 -1267650600228229401496703205376 181092942889747057356671886482 2 -181092942889747057356671886482 -2 1606938044258990275541962092339894951921974764381296132096000
  true true 1 -27
  123456789012345678901234567890 100000000000036999 1123867907013 0 0 0
  crash: division by zero
    at numbers.mori:22:10
  $ diff run.txt built.txt

Division is Knuth's algorithm D. Quotients and remainders of numbers of up to nine 32-bit
limbs, of either sign, agree with the interpreter's.

  $ cat > divide.mori <<'MORI'
  > fn next(_ s: Int) -> Int {
  >   s * 48271 % 2147483647
  > }
  > 
  > fn build(_ seed: Int, _ limbs: Int) -> BigInt {
  >   var n = 0.to_big_int()
  >   var s = seed
  >   for _ in 0..<limbs {
  >     s = next(s)
  >     n = n * 4294967296.to_big_int() + (s * 2 + s % 2).to_big_int()
  >   }
  >   n
  > }
  > 
  > var s = 12345
  > var acc = 0.to_big_int()
  > for i in 0..<400 {
  >   s = next(s)
  >   let a = build(s, 1 + s % 9)
  >   s = next(s)
  >   let b = build(s, 1 + s % 5)
  >   let sa = if s % 3 == 0 { -a } else { a }
  >   let sb = if s % 5 == 0 { -b } else { b }
  >   if b > 0.to_big_int() {
  >     let q = sa / sb
  >     let r = sa % sb
  >     acc = acc + q * 3.to_big_int() + r
  >     if i % 40 == 0 {
  >       print("#{sa} / #{sb} = #{q} r #{r} #{q * sb + r == sa}")
  >     }
  >     if q * sb + r != sa {
  >       print("MISMATCH #{sa} #{sb}")
  >     }
  >   }
  > }
  > print("#{acc}")
  > var d = 1.000d
  > for i in 1..<60 {
  >   d = d * 1.07d / (i.to_decimal() + 0.5d) + 3.25d
  > }
  > print("#{d} #{d.to_fixed(5)} #{d.places()}")
  > MORI
  $ mori run divide.mori > run.txt 2>&1
  $ mori build --check-leaks divide.mori && ./divide > built.txt 2>&1
  $ diff run.txt built.txt
  $ grep -c true built.txt
  10

Integer powers check the base's width. Decimal powers keep every place, and
raising a value to zero produces one even when the base is zero.

  $ cat > powers.mori <<'MORI'
  > let x: Int8 = -2
  > let y: UInt64 = 2
  > let z: UInt8 = 3 ** 5
  > print("#{x ** 7} #{y ** 63} #{z} #{x ** 0}")
  > print("#{1.20d ** 2} #{(-1.50d) ** 3} #{0.00d ** 0} #{(-2.0) ** -3}")
  > print("#{2 ** 3 ** 2} #{-2 ** 2} #{(-2) ** 2}")
  > print("#{z ** 2}")
  > MORI
  $ mori run powers.mori > run.txt 2>&1
  [101]
  $ mori build --check-leaks powers.mori && ./powers > built.txt 2>&1
  [101]
  $ cat built.txt
  -128 9223372036854775808 243 1
  1.4400 -3.375000 1 -0.125
  512 -4 4
  crash: integer overflow
    at powers.mori:7:10
  $ diff run.txt built.txt

  $ echo 'print("#{1.20d ** -1}")' > negative.mori
  $ mori run negative.mori > run.txt 2>&1
  [101]
  $ mori build --check-leaks negative.mori && ./negative > built.txt 2>&1
  [101]
  $ cat built.txt
  crash: Decimal power -1 is out of range
    at negative.mori:1:10
  $ diff run.txt built.txt

Precision must fit before conversion to the host's integer type.

  $ echo 'print(2d.to_fixed(9223372036854775807))' > precision.mori
  $ mori run precision.mori > run.txt 2>&1
  [101]
  $ mori build --check-leaks precision.mori && ./precision > built.txt 2>&1
  [101]
  $ cat built.txt
  crash: out of memory
    at precision.mori:1:7
  $ diff run.txt built.txt
