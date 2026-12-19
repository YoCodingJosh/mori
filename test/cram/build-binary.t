Binary literals and patterns use the layouts compiled from Core (D0030). Include
both byte orders, numbers with the high bit set and a size that follows a skipped
segment. A failed pattern must drop just the values it already bound.

  $ cat > binary.mori <<'MORI'
  > comptime fn make(_ n: Int) -> Bytes { <<0, n, 255>> }
  > fn describe(_ packet: Bytes) -> String {
  >   match packet {
  >     <<>> -> "empty"
  >     <<0xCA, size: u16le, data: bytes(size), 255, rest: bytes>> -> "#{data.to_hex()} plus #{rest}"
  >     <<0xCA, _: bytes>> -> "bad packet"
  >     <<-1: i8, size: i8, data: bytes(size)>> -> "#{data}"
  >     <<_: bytes(999999999999999999999999)>> -> "too many"
  >     <<size: u64be, _: bytes(size)>> -> "fits"
  >     <<18_446_744_073_709_551_615: u64be>> -> "max"
  >     <<first: bytes(0x02), last: u8>> -> "#{first} #{last}"
  >     _ -> "other"
  >   }
  > }
  > let max: UInt64 = 18446744073709551615
  > let high: BigInt = 9223372036854775808
  > let low: BigInt = -9223372036854775808
  > let text = "é".to_utf8()
  > let header = <<0xCA, text.length(): u16le, text: bytes>>
  > for packet in [<<>>, <<header: bytes, 255, 3>>, header, <<header: bytes, 4>>,
  >                <<255, 1, 42>>, <<255, 255>>, <<1, 2, 3>>, <<max: u64be>>,
  >                <<high: u64be>>, <<1: u64be, 0>>] {
  >   print(describe(packet))
  > }
  > let mixed = <<(-1): i8, (-258): i16be, 0x12345678: u32le, low: i64le, max: u64be>>
  > print(mixed.to_hex())
  > match mixed {
  >   <<a: i8, b: i16be, c: u32le, d: i64le, e: u64be>> -> print("#{a} #{b} #{c} #{d} #{e}")
  >   _ -> print("wrong width")
  > }
  > print("#{make(128)}")
  > MORI
  $ mori run binary.mori > run.txt
  $ mori build --check-leaks binary.mori && ./binary > built.txt
  $ diff run.txt built.txt
  $ cat built.txt
  empty
  c3a9 plus <<3>>
  bad packet
  bad packet
  <<42>>
  other
  <<1, 2>> 3
  max
  other
  fits
  fffefe785634120000000000000080ffffffffffffffff
  -1 -258 305419896 -9223372036854775808 18446744073709551615
  <<0, 128, 255>>

All integer types can supply a segment. Check the original value before truncation.

  $ cat > fit.mori <<'MORI'
  > let size: BigInt = 18446744073709551616
  > let max: UInt64 = 18446744073709551615
  > match env.args[0] {
  >   "unsigned" -> print("#{<<max: i64be>>}")
  >   "negative" -> print("#{<<(-1): u8>>}")
  >   _ -> print("#{<<size: u64le>>}")
  > }
  > MORI
  $ mori build --check-leaks fit.mori
  $ ./fit unsigned
  crash: 18446744073709551615 does not fit in an i64be segment
    at fit.mori:4:26
  [101]
  $ ./fit negative
  crash: -1 does not fit in a u8 segment
    at fit.mori:5:26
  [101]
  $ ./fit big
  crash: 18446744073709551616 does not fit in a u64le segment
    at fit.mori:6:17
  [101]
