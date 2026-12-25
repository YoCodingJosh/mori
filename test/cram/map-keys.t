What can be a map's key (D0154): a type with `Eq`, wherever a key goes into a map.

  $ cat > without.mori <<'MORI'
  > type P = { x: Int }
  > let lit = %{ P { x: 1 } => 1, P { x: 2 } => 2 }
  > var m: Map[P, Int] = %{}
  > m[P { x: 1 }] = 2
  > let l = Map.from_list([(P { x: 1 }, 1)])
  > let f = %{ { 1 } => 1 }
  > fn count[T](_ x: T) -> Int { %{ x => 1 }.length() }
  > MORI
  $ mori check without.mori
  error[E0075]: `P` does not implement `Eq`
   --> without.mori:2:14
    |
  2 | let lit = %{ P { x: 1 } => 1, P { x: 2 } => 2 }
    |              ^^^^^^^^^^ a map's key needs `Eq` (D0154)
    = help: derive `Eq`
  
  error[E0075]: `P` does not implement `Eq`
   --> without.mori:4:3
    |
  4 | m[P { x: 1 }] = 2
    |   ^^^^^^^^^^ a map's key needs `Eq` (D0154)
    = help: derive `Eq`
  
  error[E0075]: `P` does not implement `Eq`
   --> without.mori:5:13
    |
  5 | let l = Map.from_list([(P { x: 1 }, 1)])
    |             ^^^^^^^^^ `from_list` needs `K: Eq`
    = help: derive `Eq`
  
  error[E0075]: `() -> _` does not implement `Eq`
   --> without.mori:6:12
    |
  6 | let f = %{ { 1 } => 1 }
    |            ^^^^^ a map's key needs `Eq` (D0154)
  
  error[E0075]: `T` does not implement `Eq`
   --> without.mori:7:33
    |
  7 | fn count[T](_ x: T) -> Int { %{ x => 1 }.length() }
    |                                 ^ a map's key needs `Eq` (D0154)
    = note: a type parameter has only the protocols its bounds name: `[T: Eq]`
  
  [1]

A type parameter needs the bound, and changing a value under a key that is there puts none in.

  $ cat > with.mori <<'MORI'
  > type P = { x: Int } derive(Eq)
  > var m: Map[P, List[Int]] = %{ P { x: 1 } => [1] }
  > m[P { x: 2 }] = [2]
  > m[P { x: 2 }][0] = 5
  > fn count[T: Eq](_ x: T) -> Int { %{ x => 1 }.length() }
  > let l = Map.from_list([(P { x: 1 }, 1), (P { x: 1 }, 2)])
  > print("#{m.values()} #{count(P { x: 1 })} #{l.values()}")
  > var n: Map[Int, Map[P, Int]] = %{ 1 => %{} }
  > n[1][P { x: 3 }] = 4
  > print("#{n[1].length()} #{[(1, 2)] |> Map.from_list}")
  > let g: (List[(Int, Int)]) -> Map[Int, Int] = Map.from_list
  > print("#{g([(3, 4)])}")
  > MORI
  $ mori run with.mori
  [[1], [5]] 1 [2]
  1 {1: 2}
  {3: 4}
  $ mori build -o with with.mori
  $ ./with
  [[1], [5]] 1 [2]
  1 {1: 2}
  {3: 4}

A method of an `extend` block restates the type's parameter to give it the bound (D0066).

  $ cat > extended.mori <<'MORI'
  > extend Map[K, V] {
  >   fn merged[K: Eq](self, with other: Self) -> Self {
  >     var all: Self = self
  >     for (k, v) in other.entries() { all[k] = v }
  >     all
  >   }
  >   fn first(self) -> K? { self.keys().get(0) }
  > }
  > extend List[T] {
  >   fn has[T: Eq](self, _ x: T) -> Bool { self.any { it == x } }
  >   fn pairs[U](self, _ f: (T) -> U) -> List[(T, U)] { self.map { x -> (x, f(x)) } }
  > }
  > type P = { x: Int }
  > print("#{%{ "a" => 1 }.merged(with: %{ "b" => 2 })} #{[1].has(1)} #{[1].pairs { it + 1 }}")
  > print("#{%{ "a" => 1 }.first()}")
  > MORI
  $ mori run extended.mori
  {"a": 1, "b": 2} true [(1, 2)]
  Some("a")
  $ mori build -o extended extended.mori
  $ ./extended
  {"a": 1, "b": 2} true [(1, 2)]
  Some("a")
  $ cat >> extended.mori <<'MORI'
  > print("#{[P { x: 1 }].has(P { x: 1 })}")
  > MORI
  $ mori check extended.mori
  error[E0075]: `P` does not implement `Eq`
    --> extended.mori:16:23
     |
  16 | print("#{[P { x: 1 }].has(P { x: 1 })}")
     |                       ^^^ `has` needs `T: Eq`
     = help: derive `Eq`
  
  [1]
