A prelude sigil's value has the same fields whether a literal, a constant or a parser
built it (D0024). Version orders by its numeric parts and pre-release identifiers, with
the full text breaking ties. Invalid input gives the same error in either tier.

  $ cat > sigils.mori <<'MORI'
  > import std/json
  > const v = ~v"1.2.3-alpha.10+build"
  > const leap = ~d"2000-02-29"
  > print("#{v} #{v == ~v"1.2.3-alpha.10+build"} #{~v"1.2.3-alpha.2" < v} #{v < ~v"1.2.3-alpha.beta"} #{v < ~v"1.2.3"}")
  > print("#{~v"1.2.3+a" < ~v"1.2.3+b"} #{~v"10.0.0" > ~v"9.99.99"} #{leap} #{leap < ~d"2000-03-01"}")
  > for text in ["1.2.03", "01.x.2", "1.2.3-", "1.2.3-a..b", "1.2.3+a-b", "9223372036854775807.0.0", "9223372036854775808.0.0"] {
  >   print("#{Version.parse(text)}")
  > }
  > for text in ["1900-02-29", "2000-02-29", "2026-04-31", "2026-00-01", "2026-1-1"] {
  >   print("#{Date.parse(text)}")
  > }
  > print("#{~u"mailto:me@example.com"}")
  > for text in ["https://[::1]:65535/?q", "file:///empty", "localhost", "s p", "a://host:", "a://host:65536"] {
  >   print("#{Url.parse(text)}")
  > }
  > print("#{json.decode[Url](json.encode(~u"about:blank"))} #{json.decode[Version](json.encode(v))} #{json.decode[Date](json.encode(leap))}")
  > print("#{json.decode[Date](json.encode("2026-02-29"))} #{json.decode[Url]("null")}")
  > MORI
  $ mori run sigils.mori > run.txt
  $ mori build --check-leaks sigils.mori && ./sigils > built.txt && cat built.txt
  1.2.3-alpha.10+build true true true true
  true true 2000-02-29 true
  Err(`1.2.03` has a leading zero in `03`)
  Err(`01.x.2` is not a version written `MAJOR.MINOR.PATCH`)
  Err(`1.2.3-` is not a version written `MAJOR.MINOR.PATCH`)
  Err(`1.2.3-a..b` is not a version written `MAJOR.MINOR.PATCH`)
  Ok(1.2.3+a-b)
  Ok(9223372036854775807.0.0)
  Err(`9223372036854775808.0.0` has a number too large for an `Int`)
  Err(`1900-02-29` has no day 29 in month 2)
  Ok(2000-02-29)
  Err(`2026-04-31` has no day 31 in month 4)
  Err(`2026-00-01` has no month 0)
  Err(`2026-1-1` is not a date written `YYYY-MM-DD`)
  mailto:me@example.com
  Ok(https://[::1]:65535/?q)
  Err(`file:///empty` has no host)
  Err(`localhost` has no scheme)
  Err(`s p` has a space in it)
  Err(`a://host:` has no valid port)
  Err(`a://host:65536` has no valid port)
  Ok(about:blank) Ok(1.2.3-alpha.10+build) Ok(2000-02-29)
  Err(`2026-02-29` has no day 29 in month 2) Err(expected a string, found null)
  $ diff run.txt built.txt

A version literal must also fit. The checker rejects it before it can reach the
interpreter's or the runtime's literal constructor.

  $ echo 'print("#{~v"9223372036854775808.0.0"}")' > large.mori
  $ mori build large.mori
  error[E0088]: `9223372036854775808.0.0` has a number too large for an `Int`
   --> large.mori:1:10
    |
  1 | print("#{~v"9223372036854775808.0.0"}")
    |          ^^^^^^^^^^^^^^^^^^^^^^^^^^^ `~v` rejects this text
    = note: a sigil checks its literal while compiling, so a bad one fails the build (D0024)
  
  [1]
