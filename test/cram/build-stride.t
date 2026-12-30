Regular Int keys cross zero in either direction. Removing 65 of 96 entries
compacts the prefix. Remove the second key and then the first, so the copy
on the next successful removal starts with a gap. Append at the original
stride. None of this needs a hash probe, even when the low 32 bits of every
key are identical.

  $ cat > regular.mori <<'MORI'
  > for step in [3, -8, 4294967296, -2654435761] {
  >   var m: Map[Int, Int] = %{}
  >   for i in 0..<96 { m[(i - 80) * step] = i }
  >   for i in 0..<65 {
  >     if m.remove((i - 80) * step) != Some(i) { panic("missing prefix") }
  >   }
  >   m.remove(-14 * step)
  >   m.remove(-15 * step)
  >   let saved = m
  >   for k in [-15 * step, -14 * step, step + 1, step - 1, 16 * step] {
  >     if m.get(k) != None || m.remove(k) != None { panic("false hit") }
  >   }
  >   let removed = m.remove(0)
  >   m[step] = -1
  >   m[16 * step] = 96
  >   print("#{step} #{removed} #{saved[0]} #{saved[step]} #{m.get(0)} #{m[step]} #{m[16 * step]}")
  >   for k in m.keys() { m.remove(k) }
  >   for i in 0..<10 { m[5 - step * i] = i }
  >   if m.length() != 10 || m[5 - step * 9] != 9 { panic("stale stride") }
  > }
  > MORI
  $ mori run regular.mori > expected
  $ CFLAGS="$CFLAGS -DMORI_COUNT_PROBES" mori build --check-leaks regular.mori
  $ ./regular > actual
  probes: 0
  $ diff expected actual

An off-stride insertion cannot overwrite its neighbor. Reinsert a removed
key at the end, preserving order across an update. Compact a map whose
surviving keys have unequal spacing. The extreme tagged keys are 2^63 − 1 apart.
The next position would overflow, and a wide key must still be distinct.

  $ cat > irregular.mori <<'MORI'
  > for step in [3, -3] {
  >   var close = %{0 => 0, step => 1, 2 * step => 2}
  >   close[step + 1] = 3
  >   print("#{close} #{close[step]} #{close[step + 1]}")
  >   var m: Map[Int, String] = %{}
  >   for i in 0..<96 { m[i * step] = "v#{i}" }
  >   m.remove(0)
  >   m.remove(2 * step)
  >   let saved = m
  >   m[2 * step] = "back"
  >   m[step] = "changed"
  >   print("#{saved[step]} #{saved.get(2 * step)} #{m[step]} #{m.keys().drop(93)}")
  >   var sparse = saved
  >   for i in 3..<80 { if i != 11 && i != 17 { sparse.remove(i * step) } }
  >   for (k, v) in sparse.entries() {
  >     if sparse[k] != v { panic("lost entry") }
  >   }
  >   print("#{sparse.keys()} #{sparse.get(18 * step)} #{saved[18 * step]}")
  > }
  > let lo = -4611686018427387904
  > let hi = 4611686018427387903
  > for (a, b) in [(lo, hi), (hi, lo), (0, -1), (lo, 0)] {
  >   var ends = %{a => 0, a => 1, b => 2}
  >   for wide in [-9223372036854775808, 9223372036854775807, lo - 1, hi + 1] {
  >     if ends.remove(wide) != None { panic("wide miss") }
  >   }
  >   let old = ends
  >   ends[b] = 3
  >   ends[hi + 1] = 4
  >   ends[lo - 1] = 5
  >   print("#{old[b]} #{ends[a]} #{ends[b]} #{ends.remove(hi + 1)} #{ends[lo - 1]}")
  > }
  > var squares: Map[Int, String] = %{}
  > for i in 0..<512 { squares[i * i] = "v#{i}" }
  > for i in 0..<128 { squares.remove(i * i) }
  > for i in 512..<1100 { squares[i * i] = "v#{i}" }
  > for i in 128..<1100 {
  >   if squares[i * i] != "v#{i}" { panic("lost key during growth") }
  > }
  > print("#{squares.length()} #{squares.keys().take(3)}")
  > MORI
  $ mori run irregular.mori > expected
  $ mori build --check-leaks irregular.mori && ./irregular > actual
  $ diff expected actual
