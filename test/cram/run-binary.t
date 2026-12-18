A binary literal builds `Bytes` from segments, and a binary pattern takes them apart
(D0030). The pattern must use every byte, and `bytes(size)` takes as many as an earlier
segment read.

  $ cat > frames.mori <<'MORI'
  > fn parse(_ packet: Bytes) -> String {
  >   match packet {
  >     <<0xCA, size: u16be, body: bytes(size), rest: bytes>> -> "body #{body.to_hex()}, #{rest.length()} left"
  >     <<0xCA, _: bytes>> -> "truncated"
  >     <<tenths: i16le>> -> "reading #{tenths}"
  >     _ -> "unknown"
  >   }
  > }
  > print(parse(<<0xCA, 2: u16be, 0xBE, 0xEF, 7>>))
  > print(parse(<<0xCA, 9: u16be, 0xBE>>))
  > print(parse(<<(-25): i16le>>))
  > print(parse(<<1, 2, 3>>))
  > let n: UInt8 = 250
  > print("#{n.wrapping_add(10)} #{<<n, n>>.to_hex()} #{Bytes.from_hex("ca fe")?.to_list() ?? []}")
  > MORI
  $ mori run frames.mori
  body beef, 1 left
  truncated
  reading -25
  unknown
  4 fafa [202, 254]

A value too large for its segment crashes, as overflow does.

  $ cat > too-big.mori <<'MORI'
  > let size = 300
  > print(<<size: u8>>.to_hex())
  > MORI
  $ mori run too-big.mori
  crash: 300 does not fit in a u8 segment
    at too-big.mori:2:7
  [101]

`Bytes` show as the literal that builds them, in a list, a derived `Show` and `dbg` alike
(D0082).

  $ cat > show.mori <<'MORI'
  > type Packet = { body: Bytes } derive(Show)
  > let b = <<1, 2, 0xFF>>
  > print("#{b} #{[b, <<7>>]} #{Packet { body: b }}")
  > let same = dbg(b)
  > MORI
  $ mori run show.mori
  <<1, 2, 255>> [<<1, 2, 255>>, <<7>>] Packet { body: <<1, 2, 255>> }
  [show.mori:4] b = <<1, 2, 255>>

The empty literal `<<>>` builds no bytes, and the empty pattern matches only them.

  $ cat > empty.mori <<'MORI'
  > fn describe(_ b: Bytes) -> String {
  >   match b {
  >     <<>> -> "empty"
  >     _ -> "#{b.length()} bytes"
  >   }
  > }
  > print("#{describe(<<>>)}, #{describe(<<1>>)}, #{<<>>}")
  > MORI
  $ mori run empty.mori
  empty, 1 bytes, <<>>

A length that cannot fit the input fails the pattern before conversion to a byte
index. An unsigned literal in the pattern can use all 64 bits.

  $ cat > lengths.mori <<'MORI'
  > fn classify(_ b: Bytes) -> String {
  >   match b {
  >     <<size: u64be, _: bytes(size)>> -> "fits"
  >     <<_: bytes(9223372036854775807)>> -> "too many"
  >     <<18446744073709551615: u64be>> -> "max"
  >     _ -> "short"
  >   }
  > }
  > let n: UInt64 = 9223372036854775808
  > let max: UInt64 = 18446744073709551615
  > print(classify(<<n: u64be>>))
  > print(classify(<<max: u64be>>))
  > print(classify(<<1: u64be, 42>>))
  > MORI
  $ mori run lengths.mori
  short
  max
  fits

Any integer type can supply an integer segment when its value fits (D0030).

  $ cat > big-bytes.mori <<'MORI'
  > let n: BigInt = 18446744073709551615
  > let low: BigInt = -128
  > print(<<n: u64be, low: i8>>.to_hex())
  > print(<<n: i64be>>.to_hex())
  > MORI
  $ mori run big-bytes.mori
  ffffffffffffffff80
  crash: 18446744073709551615 does not fit in an i64be segment
    at big-bytes.mori:4:7
  [101]
