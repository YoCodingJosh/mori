`mori parse` prints a file's syntax tree as S-expressions, one per header, import,
item or statement. Doc comments print before the item they belong to.

  $ cat > tour.mori <<'EOF'
  > module Tour
  > 
  > import std/json.{Value}
  > 
  > /// A shape with an area.
  > pub type Shape =
  >   | Circle(radius: Float)
  >   | Rect(Float, Float)
  >   derive(Show)
  > 
  > pub fn Shape.area(self) -> Float {
  >   match self {
  >     Circle(r) -> 3.14 * r ** 2
  >     Rect(w, h) -> w * h
  >   }
  > }
  > 
  > fn largest[T: Ord](items: List[T], by key: (T) -> Float) -> T? {
  >   return None if items.is_empty()
  >   var best = items[0]
  >   for item in items.drop(1) {
  >     if key(item) > key(best) { best = item }
  >   }
  >   Some(best)
  > }
  > 
  > fn describe(shapes: List[Shape]) -> String {
  >   let names = shapes.map { s -> "#{s}" }
  >   let Some(big) = largest(shapes, by: { it.area() }) else { return "none" }
  >   names.join(", ") ?? "" |> trimmed
  > }
  > EOF
  $ mori parse tour.mori
  (module Tour)
  (import std/json (Value))
  (doc " A shape with an area.")
  (type pub Shape (variants (Circle (radius: Float)) (Rect Float Float)) (derive Show))
  (fn pub Shape.area
    (params self)
    (-> Float)
    (body (match self (arm (Circle r) (* 3.14 (** r 2))) (arm (Rect w h) (* w h)))))
  (fn largest
    (type-params (T Ord))
    (params (items (List T)) (by key (fn (T) Float)))
    (-> (? T))
    (body
      (return None (if (call (. items is_empty))))
      (var best (index items 0))
      (for item
        (call (. items drop) 1)
        (do (if (> (call key item) (call key best)) (then (= best item)))))
      (call Some best)))
  (fn describe
    (params (shapes (List Shape)))
    (-> String)
    (body
      (let names (call-block (. shapes map) (block (params s) (str "" s ""))))
      (let (Some big) (call largest shapes (by: (block (call (. it area))))) (else (return "none")))
      (|> (?? (call (. names join) ", ") "") trimmed)))

A corpus program parses cleanly.

  $ mori parse ../../examples/hello.mori
  (let name "Mori")
  (let meaning "forest")
  (call print "Hello, world!")
  (call print (str "" name " (森) means \"" meaning "\"."))
  (call print (str "" name " has " (call (. name length)) " letters, and 6 * 7 = " (* 6 7) "."))

`mori parse` needs at least one file.

  $ mori parse
  mori parse: give one or more files
  [1]

A `///` documents the declaration after it only from a line of its own. After code it is a plain
comment.

  $ cat > trailing.mori <<'MORI'
  > /// One.
  > const one = 1 /// not two's
  > const two = 2
  > actor Tally { /// not n's
  >   state n: Int = 0 /// not m's
  >   /// Another.
  >   state m: Int = 0
  > }
  > MORI
  $ mori parse trailing.mori
  (doc " One.")
  (const one 1)
  (const two 2)
  (actor Tally (state n Int 0) (doc " Another.") (state m Int 0))
