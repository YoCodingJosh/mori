A `Decimal` is exact and keeps its places (D0072): `+` and `-` keep the larger count, `*`
adds them, and it shows as written. Equality compares values, so `0d == 0.00d`.

  $ cat > money.mori <<'MORI'
  > let price = 12.50d
  > let total = price * 3.to_decimal()
  > print("#{total} #{total + 0.005d} #{price - 0.5d} #{-price}")
  > print("#{0d == 0.00d} #{1.10d < 1.2d} #{[1.5d, 2.25d].sum()} #{total.places()}")
  > print("#{10.00d / 4.to_decimal()} #{1d / 3d} #{7.5d % 2d}")
  > print("#{2.345d.to_fixed(2)} #{2.355d.to_fixed(2)} #{12.5d.to_fixed(2)} #{"-3.10".to_decimal()}")
  > MORI
  $ mori run money.mori
  37.50 37.505 12.00 -12.50
  true true 3.75 2
  2.50 0.33333333333333333333 1.5
  2.34 2.36 12.50 Some(-3.10)

Dividing by zero crashes.

  $ cat > zero.mori <<'MORI'
  > let none = 0.00d
  > print("#{1d / none}")
  > MORI
  $ mori run zero.mori
  crash: division by zero
    at zero.mori:2:10
  [101]

What is not a number has no digits to round, and has one name everywhere, built or run.

  $ cat > odd.mori <<'MORI'
  > let none = (-1.0).sqrt()
  > let inf = 1.0 / 0.0
  > print("#{none} #{none.to_fixed(1)} #{(-none).to_fixed(1)}")
  > print("#{inf} #{inf.to_fixed(2)} #{(-inf).to_fixed(2)} #{2.5.to_fixed(0)} #{(-0.0).to_fixed(1)}")
  > MORI
  $ mori run odd.mori
  NaN NaN NaN
  Infinity Infinity -Infinity 2 -0.0
  $ mori build odd.mori -o odd && ./odd
  NaN NaN NaN
  Infinity Infinity -Infinity 2 -0.0

A range says whether it includes its end (D0032), and shows the way it was written. One
that ends at `Int`'s largest value stops there instead of wrapping, and two ranges are
equal when they hold the same numbers.

  $ cat > ranges.mori <<'MORI'
  > let max = 9223372036854775807
  > for i in (max - 1)..=max {
  >   print("#{i}")
  > }
  > for i in 3..=2 {
  >   print("never")
  > }
  > print("#{1..=3} #{1..<4} #{(1..=3) == (1..<4)} #{(5..<3) == (0..<0)}")
  > print("#{((max - 1)..=max).contains(max)} #{((max - 2)..=max).map { it - max }}")
  > MORI
  $ mori run ranges.mori
  9223372036854775806
  9223372036854775807
  1..=3 1..<4 true true
  true [-2, -1, 0]

A `BigInt` has the arithmetic operators and no overflow; an integer literal becomes one
when the context asks (D0031).

  $ cat > big.mori <<'MORI'
  > let big: BigInt = 9223372036854775807
  > let bigger = big * big + 1.to_big_int()
  > print("#{bigger} #{bigger / big} #{bigger % big} #{big ** 3 > bigger}")
  > MORI
  $ mori run big.mori
  85070591730234615847396907784232501250 9223372036854775807 1 true

`json.decode` keeps each number's digits until it knows the type: a `Decimal` keeps its
places, a `BigInt` every digit, and a `UInt64` its whole range. A sized integer that does
not fit is an error, never a wrapped value. A `Decimal`'s exponent moves its point, every
digit kept, by at most 1,000 places (D0090).

  $ cat > exact.mori <<'MORI'
  > import std/json
  > let amount = 1000000000000000.01d
  > print("#{json.decode[Decimal](json.encode(amount))} #{json.decode[Decimal]("0.10")}")
  > for text in ["1.5e2", "1000000000000000.01e0", "1e-9", "-2.50E-3", "1e1001"] {
  >   print("#{text} -> #{json.decode[Decimal](text)}")
  > }
  > print("#{json.decode[BigInt]("123456789012345678901234567890")}")
  > let max: UInt64 = 18446744073709551615
  > print("#{json.decode[UInt64](json.encode(max))}")
  > for text in ["-1", "18446744073709551616", "1.5"] {
  >   print("#{text} -> #{json.decode[UInt64](text)}")
  > }
  > print("#{json.decode[UInt8]("-1")} #{json.decode[Int]("99999999999999999999")}")
  > print("#{json.decode[Float]("0.1")} #{json.parse("[0.1, 99999999999999999999]")}")
  > MORI
  $ mori run exact.mori
  Ok(1000000000000000.01) Ok(0.10)
  1.5e2 -> Ok(150)
  1000000000000000.01e0 -> Ok(1000000000000000.01)
  1e-9 -> Ok(0.000000001)
  -2.50E-3 -> Ok(-0.00250)
  1e1001 -> Err(expected a Decimal, found a number whose exponent is outside -1000 to 1000)
  Ok(123456789012345678901234567890)
  Ok(18446744073709551615)
  -1 -> Err(expected UInt64, found a number outside it)
  18446744073709551616 -> Err(expected UInt64, found a number outside it)
  1.5 -> Err(expected an integer, found a number)
  Err(expected UInt8, found a number outside it) Err(expected Int, found a number outside it)
  Ok(0.1) Ok(Array([Float(0.1), Float(1e+20)]))

Every integer type has its bits (D0129): `shr` fills with the sign, `shl` and what is named
`wrapping_` drop what does not fit, and a shift past the type's width crashes.

  $ cat > bits.mori <<'MORI'
  > let flags = 0xA6
  > print("#{flags.shr(4)} #{flags.shl(1)} #{flags.bit_and(15)} #{flags.bit_or(1)} #{flags.bit_xor(flags)} #{flags.bit_not()}")
  > print("#{(-8).shr(1)} #{(-1).shr(63)} #{1.shl(63)} #{9223372036854775807.wrapping_add(1)}")
  > let byte: UInt8 = 200
  > print("#{byte.shr(3)} #{byte.shl(1)} #{byte.bit_not()} #{byte.wrapping_mul(3)} #{byte.wrapping_sub(201)}")
  > let low = Int8.from(-128)
  > print("#{low.shr(7)} #{low.shl(1)} #{low.bit_not()} #{low.wrapping_sub(1)}")
  > 
  > /// splitmix64's finalizer, whose first output from seed 0 is 0xe220a8397b1dcdaf.
  > fn mix(_ seed: UInt64) -> UInt64 {
  >   let a = seed.bit_xor(seed.shr(30)).wrapping_mul(0xbf58476d1ce4e5b9)
  >   let b = a.bit_xor(a.shr(27)).wrapping_mul(0x94d049bb133111eb)
  >   b.bit_xor(b.shr(31))
  > }
  > print("#{mix(0x9e3779b97f4a7c15)} #{mix(0x9e3779b97f4a7c15) == 0xe220a8397b1dcdaf}")
  > print("#{UInt64.from(7).to_int()} #{UInt32.from(4294967295)} #{Int64.from(-1)}")
  > print("#{byte.shl(8)}")
  > MORI
  $ mori run bits.mori
  10 332 6 167 0 -167
  -4 -1 -9223372036854775808 -9223372036854775808
  25 144 55 88 255
  -1 0 127 127
  16294208416658607535 true
  7 4294967295 -1
  crash: a shift by 8 is out of bounds for an integer of 8 bits
    at bits.mori:17:10
  [101]

  $ cat > negative.mori <<'MORI'
  > print("#{1.shr(-1)}")
  > MORI
  $ mori run negative.mori
  crash: a shift by -1 is out of bounds for an integer of 64 bits
    at negative.mori:1:10
  [101]
  $ cat > narrow.mori <<'MORI'
  > print("#{UInt8.from(256)}")
  > MORI
  $ mori run narrow.mori
  crash: integer overflow
    at narrow.mori:1:10
  [101]
