`mori build --release` makes a binary to ship (D0105). Each `dbg` gives its value and
writes nothing, so the argument still runs. Overflow and the other checks stay, and so
does the crash trace.

  $ cat > dbg.mori <<'MORI'
  > fn first(_ items: List[Int], at i: Int) -> Int { items[i] }
  > let doubled = dbg([1, 2, 3].map { it * 2 })
  > print("#{doubled} #{dbg(9223372036854775806) + 1}")
  > print("#{first(doubled, at: 3)}")
  > MORI
  $ mori build dbg.mori -o dev && ./dev
  [dbg.mori:2] [1, 2, 3].map { it * 2 } = [2, 4, 6]
  [dbg.mori:3] 9223372036854775806 = 9223372036854775806
  [2, 4, 6] 9223372036854775807
  crash: index 3 is out of bounds for a list of length 3
    at dbg.mori:1:50 in first(_:at:)
    at dbg.mori:4:10
  [101]
  $ mori build --release dbg.mori -o release && ./release
  [2, 4, 6] 9223372036854775807
  crash: index 3 is out of bounds for a list of length 3
    at dbg.mori:1:50 in first(_:at:)
    at dbg.mori:4:10
  [101]
  $ printf 'print("#{dbg(9223372036854775807) + 1}")\n' > overflow.mori
  $ mori build --release overflow.mori && ./overflow
  crash: integer overflow
    at overflow.mori:1:10
  [101]

The C has no `dbg` left in it.

  $ mori build --emit-c dbg.mori | grep -c 'mori_p_dbg('
  2
  $ mori build --release --emit-c dbg.mori | grep -c 'mori_p_dbg('
  0
  [1]

The linker drops the runtime code the program never calls, and the symbol table, which only a
debugger or a profiler reads. The binary is smaller and runs the same.

  $ test "$(wc -c < release)" -lt "$(wc -c < dev)" && echo smaller
  smaller

Corpus programs built for release print their `.out`, zlib-crc's call to zlib included.

  $ ex=$(cd ../../examples && pwd)
  $ for name in json-pretty zlib-crc; do
  >   mori build --release "$ex/$name.mori" -o "$name.bin" &&
  >     ./"$name.bin" < "$ex/$name.in" | diff "$ex/$name.out" - && echo "$name: same"
  > done
  json-pretty: same
  zlib-crc: same
