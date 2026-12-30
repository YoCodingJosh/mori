A loop appending its counter can reserve once, including when the list's old value
must survive. A wide Int in the prefix still needs its reference. Wide endpoints
use ordinary appends, including when the last Int has no successor.

  $ cat > ranges.mori <<'MORI'
  > fn appending(_ prefix: List[Int], _ lo: Int, _ hi: Int) -> List[Int] {
  >   var out = prefix
  >   for i in lo..=hi { out.append(i) }
  >   out
  > }
  > fn upto(_ n: Int) -> List[Int] {
  >   var xs: List[Int] = []
  >   for i in 0..<n { xs.append(i) }
  >   xs
  > }
  > let prefix = [9223372036854775807, 0]
  > let more = appending(prefix, -3, 2)
  > print("#{prefix} #{more}")
  > print("#{appending([], 3, 2)} #{appending([4], 3, 3)} #{upto(0)} #{upto(4)}")
  > print("#{appending([], 4611686018427387902, 4611686018427387905)}")
  > print("#{appending([], 9223372036854775805, 9223372036854775807)}")
  > print("#{(-2..<3).to_list()} #{(4611686018427387903..=4611686018427387904).to_list()}")
  > let xs = upto(4097)
  > print("#{xs.length()} #{xs.sum()} #{xs[4096]}")
  > MORI
  $ mori build --emit-c ranges.mori | grep -c 'mori_list_append_range('
  2
  $ mori run ranges.mori > expected
  $ mori build --check-leaks ranges.mori && ./ranges > actual
  $ diff expected actual

An early exit, a changed element or a scheduler tick still needs each step.

  $ cat > steps.mori <<'MORI'
  > var xs: List[Int] = []
  > for i in 0..<8 {
  >   break if i == 3
  >   xs.append(i)
  > }
  > for i in 1..=3 { xs.append(i * i) }
  > print("#{xs}")
  > MORI
  $ mori build --emit-c steps.mori | grep -c 'mori_list_append_range('
  0
  [1]
  $ mori build --check-leaks steps.mori && ./steps
  [0, 1, 2, 1, 4, 9]

  $ cat > scheduled.mori <<'MORI'
  > actor Worker {
  >   on count(_ n: Int) -> Int {
  >     var xs: List[Int] = []
  >     for i in 0..<n { xs.append(i) }
  >     for i in 0..<n { xs[(i * 3).bit_and(7)] = i }
  >     xs.length()
  >   }
  > }
  > let w = spawn Worker()
  > print("#{w.count(20000)}")
  > MORI
  $ mori build --emit-c scheduled.mori | grep -Ec 'mori_list_(append_range|store_masked)\('
  0
  [1]
  $ mori build --check-leaks scheduled.mori && ./scheduled
  20000

A map or sort key loop can fill its own reserved space. An Int list must still
own every wide integer, including one followed by more tagged integers. Compare
a named function, raw floats and sized integers, an empty range and a filter.

  $ cat > fill.mori <<'MORI'
  > fn number(_ n: Int) -> Int { if n == 2 { 9223372036854775807 } else { n } }
  > let wide = [0,1,2,3].map(number)
  > let floats = [1.0, 0.0, -2.0].map { x -> -x }
  > let sized = (1..=5).map { i -> UInt64.from(i).bit_not() }
  > let sparse = sized.filter { x -> x != sized[2] }
  > let empty = (5..<5).map { x -> UInt64.from(x) }
  > print("#{wide} #{wide[2]} #{wide.sorted_by { x -> x }}")
  > print("#{floats} #{sized} #{sparse} #{empty}")
  > print("#{wide.sorted_by { x -> if x == 1 { 9223372036854775807 } else { 0 } }}")
  > MORI
  $ mori build --emit-c fill.mori | grep -c 'mori_list_fill_number('
  6
  $ mori run fill.mori > expected
  $ mori build --check-leaks fill.mori && ./fill > actual
  $ diff expected actual
