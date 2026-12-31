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

Keys in order can change their spacing at every step. Updating existing
entries and looking up a key in the middle still need no hash probes.

  $ cat > ordered.mori <<'MORI'
  > for direction in [1, -1] {
  >   var m: Map[Int, Int] = %{}
  >   for i in 0..<256 { m[direction * (i * i - 8192)] = i }
  >   for i in [7, 65, 200] { m[direction * (i * i - 8192)] = -i }
  >   print("#{m.length()} #{m[direction * (65 * 65 - 8192)]}")
  > }
  > MORI
  $ mori run ordered.mori > expected
  $ CFLAGS="$CFLAGS -DMORI_COUNT_PROBES" mori build --check-leaks ordered.mori
  $ ./ordered > actual
  probes: 0
  $ diff expected actual

Keep a snapshot after removing the first key, then change an interior value.
Insert a missing key between neighbors, reinsert a deleted key and add wide
keys on separate copies. Each copy must keep its own insertion order.

  $ cat > pivot.mori <<'MORI'
  > let lo = -4611686018427387904
  > let hi = 4611686018427387903
  > let up = [lo, -300, -7, -4, 0, 1, 2, 25, hi]
  > for keys in [up, up.reversed()] {
  >   var m: Map[Int, String] = %{}
  >   for k in keys { m[k] = "v#{k}" }
  >   for k in [lo, 0, hi] { if m[k] != "v#{k}" { panic("wrong value") } }
  >   for k in [lo - 1, -8, -1, 3, hi + 1] {
  >     if m.get(k) != None || m.remove(k) != None { panic("false hit") }
  >   }
  >   let first = m.remove(keys[0])
  >   let saved = m
  >   m[0] = "changed"
  >   m[3] = "between"
  >   print("#{first} #{saved[0]} #{saved.get(3)} #{m[0]} #{m[3]} #{m.keys()}")
  >   var holes = saved
  >   holes.remove(-7)
  >   holes.remove(2)
  >   holes[-7] = "back"
  >   print("#{holes.keys()} #{holes[-7]} #{holes.get(2)} #{saved[2]}")
  >   var wide = saved
  >   wide[hi + 1] = "high"
  >   wide[lo - 1] = "low"
  >   print("#{wide[lo - 1]} #{wide[hi + 1]} #{wide.keys()} #{saved.keys()}")
  > }
  > var spaced = %{0 => 1, 4 => 2, 8 => 3, 12 => 4}
  > spaced.remove(8)
  > spaced[19] = 5
  > print("#{spaced.get(8)} #{spaced[4]} #{spaced[12]} #{spaced[19]}")
  > actor Reader {
  >   on read(_ m: Map[Int, String]) -> String {
  >     "#{m.get(4)} #{m[9]} #{m.keys().take(4)}"
  >   }
  > }
  > var squares: Map[Int, String] = %{}
  > for i in 0..<128 { squares[i * i] = "v#{i}" }
  > squares.remove(4)
  > squares.remove(127 * 127)
  > squares[128 * 128] = "last"
  > let reader = spawn Reader()
  > print(reader.read(squares))
  > let frozen = squares
  > for i in 0..<127 {
  >   if i != 2 && squares[i * i] != "v#{i}" { panic("lost entry after indexing") }
  > }
  > squares[4] = "back"
  > print("#{squares[4]} #{frozen.get(4)} #{frozen.get(127 * 127)} #{frozen[128 * 128]}")
  > var mixed: Map[Int, String] = %{}
  > for i in 0..<512 { mixed[(i * 89) % 256] = "v#{i}" }
  > for i in 256..<512 {
  >   if mixed[(i * 89) % 256] != "v#{i}" { panic("lost update") }
  > }
  > print("#{mixed.length()} #{mixed.keys().take(4)}")
  > MORI
  $ mori run pivot.mori > expected
  $ mori build --check-leaks pivot.mori && ./pivot > actual
  $ diff expected actual

A constant with uneven key spacing is shared by all readers. Its first
lookups must not race to build an index on different threads.

  $ cat > frozen.mori <<'MORI'
  > const squares: Map[Int, Int] = %{0 => 10, 1 => 11, 4 => 12, 9 => 13, 16 => 14}
  > actor Counter {
  >   on run(_ n: Int) -> Int {
  >     var total = 0
  >     for i in 0..<n {
  >       let j = i % 5
  >       total += squares[j * j]
  >     }
  >     total
  >   }
  > }
  > let workers = (0..<8).map { _ -> spawn Counter() }
  > let tasks = workers.map { async it.run(1000) }
  > print("#{Task.await_all(tasks).sum()}")
  > MORI
  $ mori build --check-leaks frozen.mori
  $ MORI_THREADS=4 ./frozen
  96000

A counted loop can reserve space for its writes. Its bounds can be empty,
and repeated keys still keep their original positions. Check every key of a
permutation, then update a shared map and grow it past the reserved space.

  $ cat > capacity.mori <<'MORI'
  > fn fill(_ start: Int, _ stop: Int, _ width: Int) -> Map[Int, Int] {
  >   var m: Map[Int, Int] = %{}
  >   for i in start..<stop { m[(i * 73) % width] = i }
  >   m
  > }
  > print("#{fill(9, 9, 0)} #{fill(7, -3, 0)} #{fill(5, 1029, 3)}")
  > var m = fill(17, 274, 257)
  > for i in 17..<274 {
  >   if m[(i * 73) % 257] != i { panic("wrong value for #{i}") }
  > }
  > let saved = m
  > for i in 200..<600 { m[i] = -i }
  > print("#{saved.length()} #{saved[201]} #{m.length()} #{m[201]} #{m[599]}")
  > m.remove(15)
  > m[9223372036854775807] = 123
  > let promoted = m
  > m[201] = 33
  > for i in 600..<1600 { m[i] = -i }
  > print("#{m.get(15)} #{m[201]} #{promoted[201]} #{m.remove(9223372036854775807)}")
  > print("#{m[599]} #{m[1599]} #{promoted[9223372036854775807]} #{promoted.get(600)}")
  > var wide: Map[Int, Int] = %{}
  > for i in 9223372036854775802..=9223372036854775807 { wide[i] = i }
  > print("#{wide.keys()} #{wide[9223372036854775807]}")
  > var partial: Map[Int, Int] = %{}
  > for i in -5..=9223372036854775807 {
  >   break if i == 4
  >   continue if i == 0
  >   partial[i] = i * i
  > }
  > print("#{partial}")
  > MORI
  $ mori build --emit-c capacity.mori | grep -c 'mori_map_reserve_loop('
  3
  $ mori run capacity.mori > expected
  $ mori build --check-leaks capacity.mori && ./capacity > actual
  $ diff expected actual

Cycle through a full indexed map in insertion order, then change the order
on a shared copy. A miss must grow the map and a removed key must return
at the end. Check every value after each new permutation of the keys.
Replacing heap values must release only the updated copy's values.

  $ cat > cycles.mori <<'MORI'
  > var m: Map[Int, Int] = %{}
  > for i in 0..<128 { m[(i * 53) % 128] = i }
  > for i in 128..<640 { m[(i * 53) % 128] = i }
  > let saved = m
  > for i in 0..<256 { m[(i * 31) % 128] = -i }
  > for i in 0..<128 { m[53] = i }
  > m[107] = 9223372036854775807
  > m[107] = 13
  > m[-1] = 999
  > print("#{saved} #{m} #{saved.get(-1)}")
  > let removed = m.remove(53)
  > print("#{removed} #{m.get(53)}")
  > for i in 0..<256 { m[(i * 53) % 128] = i }
  > print("#{m} #{m[53]} #{m[-1]}")
  > for i in 0..<100 { m.remove(i) }
  > m[107] = 42
  > print("#{m}")
  > var shuffled: Map[Int, Int] = %{}
  > for step in [53, 17, 127, 91, 255] {
  >   for i in 0..<256 {
  >     let k = (i * step + step) % 256
  >     shuffled[k] = step * 256 + k
  >   }
  >   for k in 0..<256 {
  >     if shuffled[k] != step * 256 + k { panic("wrong value for #{k} after step #{step}") }
  >   }
  > }
  > let frozen = shuffled
  > shuffled.remove(7)
  > shuffled[256] = -1
  > print("#{frozen[7]} #{frozen.get(256)} #{shuffled.get(7)} #{shuffled[256]} #{shuffled.length()}")
  > // With even a, i + a*i*i visits every key once modulo a power of two.
  > for n in [16, 512] {
  >   var table: Map[Int, Int] = %{}
  >   for i in 0..<n { table[(3 * i) % n] = -1 }
  >   for a in [2, 6, 10] {
  >     for i in 0..<n {
  >       let k = (i + a * i * i) % n
  >       table[k] = a * n + k
  >     }
  >     for k in 0..<n {
  >       if table[k] != a * n + k { panic("wrong quadratic update at #{k}") }
  >     }
  >   }
  >   for k in [n + 3, -7, 3 * n, -1] {
  >     if table.get(k) != None { panic("false hit at #{k}") }
  >     table[k] = k
  >   }
  >   print("#{table.length()} #{table.keys().drop(n)} #{table[-7]} #{table[n + 3]}")
  > }
  > var words: Map[Int, String] = %{}
  > for i in 0..<32 { words[(i * 13) % 32] = "before #{i}" }
  > let original = words
  > for i in 0..<96 { words[(i * 13) % 32] = "after #{i}" }
  > print("#{original} #{words}")
  > MORI
  $ mori run cycles.mori > expected
  $ mori build --check-leaks cycles.mori && ./cycles > actual
  $ diff expected actual

Dense keys in arbitrary order can use the key as an index into the slots.
Check a prefix removal, an interior gap and reinsertion, then force hashing
on separate copies with a negative, sparse or boxed key. Map equality must
work in both directions even when only one side uses hashes.

  $ cat > slots.mori <<'MORI'
  > var m: Map[Int, Int] = %{}
  > for i in 0..<256 { m[(i * 73) % 256] = i }
  > for i in 0..<4096 {
  >   let k = (i * i + i / 7) % 256
  >   m[k] = i
  > }
  > let before = m
  > m.remove(0)
  > m.remove(37)
  > print("#{m.get(0)} #{m.get(37)} #{before[0]} #{before[37]}")
  > m[37] = 9223372036854775807
  > m[0] = 123
  > m[37] = 456
  > print("#{m.keys().drop(254)} #{m[0]} #{m[37]}")
  > for k in [-1, 4294967296, 9223372036854775807] {
  >   var other = m
  >   if other.get(k) != None { panic("false hit") }
  >   other[k] = -9
  >   if other.remove(k) != Some(-9) { panic("lost key") }
  >   print("#{other == m} #{m == other} #{other[0]} #{other[37]}")
  > }
  > // The fifth key can fit the old index, only the new index, or neither.
  > for key in [15, 16, 63, 64, -1, 4294967296, 9223372036854775807] {
  >   var full: Map[Int, Int] = %{}
  >   for i in [1, 0, 3, 2] { full[i] = i }
  >   full[key] = -7
  >   if full.length() != 5 || full[key] != -7 { panic("lost new key") }
  >   for i in 0..<4 { if full[i] != i { panic("lost old key") } }
  >   print("#{full.keys()}")
  > }
  > MORI
  $ mori run slots.mori > expected
  $ mori build --check-leaks slots.mori && ./slots > actual
  $ diff expected actual

Use sparse keys so the updates exercise prediction in a hashed index.
The update positions advance by 3, 27, 19, 11, then repeat modulo 32.
The step changes by the same amount each time. Count probes to check
that most writes bypass the index, allowing for construction and collisions.

  $ cat > steps.mori <<'MORI'
  > var m: Map[Int, Int] = %{}
  > for i in 0..<32 { m[((3 * i) % 32) * 1009] = 0 }
  > for i in 0..<8192 { m[((5 * i + 4 * i * i) % 32) * 1009] = i }
  > print("#{m.length()} #{m[31 * 1009]}")
  > MORI
  $ CFLAGS="$CFLAGS -DMORI_COUNT_PROBES" mori build --check-leaks steps.mori
  $ ./steps 2> probes.txt
  32 8191
  $ test "$(sed 's/probes: //' probes.txt)" -lt 4096

Cloning 32,767 entries gives 131,072 narrow slots. Doubling the pair
capacity needs the same number of wide slots. Keep both snapshots while
removing enough entries to shrink the index again. Copy a wide index
with a removed prefix and cached hashes back into 32,768 positions.

  $ cat > positions.mori <<'MORI'
  > var m: Map[Int, Int] = %{}
  > for i in 0..<32767 { m[i.bit_xor(1)] = i }
  > let narrow = m
  > m[32766] = 32767
  > m[32769] = 32768
  > let wide = m
  > for i in 0..<32769 {
  >   let k = i.bit_xor(1)
  >   if i < 32767 && narrow[k] != i { panic("lost narrow position #{i}") }
  >   if wide[k] != i { panic("lost wide position #{i}") }
  >   if i < 30000 && m.remove(k) != Some(i) { panic("lost key during shrink") }
  > }
  > for i in 30000..<32769 {
  >   if m[i.bit_xor(1)] != i { panic("lost survivor #{i}") }
  > }
  > m[1] = -1
  > print("#{narrow.get(32766)} #{wide[1]} #{m[1]} #{m.length()} #{m.keys().take(2)}")
  > let hi = 9223372036854775807
  > var mixed = wide
  > mixed[hi] = 33
  > mixed.remove(1)
  > mixed.remove(0)
  > let saved = mixed
  > mixed[hi] = -33
  > print("#{saved[hi]} #{mixed[hi]} #{mixed.length()} #{mixed[32766]} #{mixed.get(0)}")
  > MORI
  $ mori build --check-leaks positions.mori && ./positions
  None 0 -1 2770 [30001, 30000]
  33 -33 32768 32767 None

Repeat the width transition with sparse keys. Remove an interior entry,
then reinsert it after the slot width has changed.

  $ cat > sparse.mori <<'MORI'
  > var m: Map[Int, Int] = %{}
  > for i in 0..<32767 { m[i.bit_xor(1) * 65537] = i }
  > let saved = m
  > m[32766 * 65537] = 32767
  > m[32769 * 65537] = 32768
  > for i in 0..<32769 {
  >   let k = i.bit_xor(1) * 65537
  >   if m[k] != i || (i < 32767 && saved[k] != i) { panic("lost key") }
  > }
  > let k = 17 * 65537
  > print("#{m.remove(k)} #{m.get(k)}")
  > m[k] = 73
  > print("#{saved[k]} #{m[k]} #{m.keys().drop(32768)}")
  > MORI
  $ mori build --check-leaks sparse.mori && ./sparse
  Some(16) None
  16 73 [1114129]
