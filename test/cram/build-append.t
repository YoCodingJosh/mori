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
  >     xs.length()
  >   }
  > }
  > let w = spawn Worker()
  > print("#{w.count(20000)}")
  > MORI
  $ mori build --emit-c scheduled.mori | grep -c 'mori_list_append_range('
  0
  [1]
  $ mori build --check-leaks scheduled.mori && ./scheduled
  20000
