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

A `BigInt` has the arithmetic operators and no overflow; an integer literal becomes one
when the context asks (D0031).

  $ cat > big.mori <<'MORI'
  > let big: BigInt = 9223372036854775807
  > let bigger = big * big + 1.to_big_int()
  > print("#{bigger} #{bigger / big} #{bigger % big} #{big ** 3 > bigger}")
  > MORI
  $ mori run big.mori
  85070591730234615847396907784232501250 9223372036854775807 1 true
