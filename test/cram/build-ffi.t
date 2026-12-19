The C integer types (D0054) are as wide as the platform's C types. `from` crashes when the
number does not fit, as overflow does, and `to_int()` converts back. Both tiers agree.

  $ cat > convert.mori <<'MORI'
  > let a = CInt.from(-2147483648)
  > let b = CUInt.from(4294967295)
  > let c = CLong.from(-9223372036854775807)
  > let d = CULong.from(9223372036854775807)
  > let e = CSize.from(12)
  > print("#{a.to_int()} #{b.to_int()} #{c.to_int()} #{d.to_int()} #{e.to_int()}")
  > let bytes = "hi".to_utf8()
  > let p = bytes.ptr()
  > print("#{CUInt.from(-1).to_int()}")
  > MORI
  $ mori run convert.mori
  -2147483648 4294967295 -9223372036854775807 9223372036854775807 12
  crash: integer overflow
    at convert.mori:9:10
  [101]
  $ mori build --check-leaks convert.mori && ./convert
  -2147483648 4294967295 -9223372036854775807 9223372036854775807 12
  crash: integer overflow
    at convert.mori:9:10
  [101]
  $ printf 'print("#{CInt.from(2147483648).to_int()}")\n' > wide.mori
  $ mori run wide.mori
  crash: integer overflow
    at wide.mori:1:10
  [101]
  $ mori build wide.mori && ./wide
  crash: integer overflow
    at wide.mori:1:10
  [101]
