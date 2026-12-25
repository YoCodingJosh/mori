A `derive P for T` item says how to derive `P` (D0034). `derive(P)` on a record copies
its functions into an impl for that record, with `comptime for field in T.fields` copied
once per field, in declaration order.

  $ cat > row.mori <<'MORI'
  > protocol Row {
  >   fn cells(self) -> List[(String, String)]
  > }
  > 
  > derive Row for T {
  >   fn cells(self) -> List[(String, String)] {
  >     var cells: List[(String, String)] = []
  >     comptime for field in T.fields {
  >       cells.append((field.name, "#{field.get(self)}"))
  >     }
  >     cells
  >   }
  > }
  > 
  > type Point = { x: Int, label: String } derive(Row)
  > type Size = { width: Float } derive(Row)
  > 
  > print("#{Point { x: 1, label: "here" }.cells()}")
  > print("#{Size { width: 2.5 }.cells()}")
  > MORI
  $ mori run row.mori
  [("x", "1"), ("label", "here")]
  [("width", "2.5")]

Each copy is checked with the field's real type, and an error in one is reported at the
`derive(P)` that asked for it, naming the field and the line in the derive.

  $ head -14 row.mori > pen.mori
  $ cat >> pen.mori <<'MORI'
  > type Pen = { colour: String }
  > type Point = { x: Int, pen: Pen } derive(Row)
  > MORI
  $ mori check pen.mori
  error[E0075]: `Pen` does not implement `Show`
    --> pen.mori:16:42
     |
  16 | type Point = { x: Int, pen: Pen } derive(Row)
     |                                          ^^^ the derive for `Point` fails
     = note: at pen.mori:9:36, in the derive's copy for field `pen` (D0034)
     = help: derive `Show`
  
  [1]

Only a record has fields to loop over.

  $ head -14 row.mori > light.mori
  $ echo 'type Light = | Red | Green derive(Row)' >> light.mori
  $ mori check light.mori
  error[E0096]: `derive(Row)` reads the fields of `Light`, but `Light` is not a record
    --> light.mori:15:35
     |
  15 | type Light = | Red | Green derive(Row)
     |                                   ^^^ asks for a derive that needs fields
     = note: `comptime for field in T.fields` works only for record types (D0034)
  
  [1]

A protocol that is not built in derives only through a `derive` item.

  $ head -4 row.mori > bare.mori
  $ echo 'type Point = { x: Int } derive(Row)' >> bare.mori
  $ mori check bare.mori
  error[E0097]: nothing derives `Row`
   --> bare.mori:5:32
    |
  5 | type Point = { x: Int } derive(Row)
    |                                ^^^ asks for a derive that does not exist
    = note: only `Eq`, `Ord`, `Show`, `ToJson`, `FromJson`, `Json` and `IntoResponse` derive without help; another protocol needs a `derive P for T` item in its package (D0034), or an `impl`
  
  [1]

`comptime for` loops only over `T.fields`, in a derive; anywhere else, removing
`comptime` makes it a loop that runs.

  $ cat > loop.mori <<'MORI'
  > fn total() -> Int {
  >   var sum = 0
  >   comptime for x in [1, 2, 3] {
  >     sum += x
  >   }
  >   sum
  > }
  > print("#{total()}")
  > MORI
  $ mori check loop.mori
  error[E0098]: `comptime for` runs only over `T.fields`, in a derive
   --> loop.mori:3:3
    |
  3 |   comptime for x in [1, 2, 3] {
    |   ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ not a derive's loop over its type's fields
    = note: `comptime for field in T.fields { ... }` copies its body once per field of the type that asks for a `derive P for T` (D0034)
    = help: make it a loop that runs: remove `comptime`
  
  [1]
