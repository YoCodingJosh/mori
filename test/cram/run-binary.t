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
