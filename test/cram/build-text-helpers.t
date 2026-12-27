The text and list helpers of D0169, interpreted and built.

  $ cat > helpers.mori <<'MORI'
  > let tree = "né🌲a"
  > print("#{(-1..=5).map { tree.drop(it) }}")
  > print("#{["né", "🌲a", "a", "", tree, "ab", "né🌲ab", "🌳"].map { tree.contains(it) }} #{"".contains("")} #{"".contains("a")}")
  > print("#{"aaab".contains("aab")} #{"a\0b".contains("\0b")}")
  > print("#{tree.strip_prefix("né")} #{tree.strip_prefix("")} #{tree.strip_prefix("e")} #{tree.strip_prefix(tree)}")
  > print("#{" \t\r\n oak ".trim_start()}|#{"   ".trim_start()}|#{"oak".trim_start()}|#{"".trim_start()}|")
  > print("#{"né".pad_left(4)}|#{"né".pad_left(2)}|#{"né".pad_left(-1)}|")
  > 
  > let none: List[Int] = []
  > print("#{none.first()} #{[4, 5].first()} #{["a"].first()} #{[1.5].first()}")
  > print("#{none.sorted()} #{[3, 1, 2].sorted()} #{["b", "a", "B"].sorted()} #{[2.5, -1.0].sorted()} #{[(2, "a"), (1, "b")].sorted()}")
  > print("#{none.appended(all: none)} #{none.appended(all: [1])} #{[1].appended(all: none)} #{["a"].appended(all: ["b", "c"])}")
  > var xs = [1.5]
  > let before = xs
  > xs.append(all: [2.5, 3.5])
  > xs.append(all: xs)
  > print("#{xs} #{before}")
  > var rows = [["a"], ["b"]]
  > rows[1].append(all: ["c", "d"])
  > print("#{rows}")
  > var many: List[Int] = []
  > for i in 0..<2_000 { many.append(all: [i, i + 1, i + 2]) }
  > print("#{many.length()} #{many.sum()}")
  > MORI
  $ mori run helpers.mori | tee run.txt
  ["né🌲a", "né🌲a", "é🌲a", "🌲a", "a", "", ""]
  [true, true, true, true, true, false, false, false] true false
  true true
  Some("🌲a") Some("né🌲a") None Some("")
  oak ||oak||
    né|né|né|
  None Some(4) Some("a") Some(1.5)
  [] [1, 2, 3] ["B", "a", "b"] [-1.0, 2.5] [(1, "b"), (2, "a")]
  [] [1] [1] ["a", "b", "c"]
  [1.5, 2.5, 3.5, 1.5, 2.5, 3.5] [1.5]
  [["a"], ["b", "c", "d"]]
  6000 6003000
  $ mori build --check-leaks helpers.mori && ./helpers | diff run.txt -
  $ mori build --release helpers.mori && ./helpers | diff run.txt -
