C interop (D0054). An `extern` block declares C functions, which only code inside `unsafe`
may call, and only call: a function value could carry one out of the block. Their
parameters and results are C types. `mori run` compiles a library to call them through
(D0122), and `mori build` links them (build-ffi.t); code that runs while compiling cannot
call C.

The ABI must be C. The error is the parser's, and the fix names C.

  $ cat > rust.mori <<'MORI'
  > extern "Rust" from "checksums" {
  >   fn crc32(crc: CULong, buf: Ptr[UInt8], len: CUInt) -> CULong
  > }
  > MORI
  $ mori check rust.mori
  error[E0109]: Mori calls C functions only, not `Rust` ones
   --> rust.mori:1:8
    |
  1 | extern "Rust" from "checksums" {
    |        ^^^^^^ not `"C"`
    = note: a library with another ABI usually also offers a C interface (D0054)
    = help: use the C ABI
  
  [1]

C takes the sized integers, `Float`, `Bool`, the C integer types and pointers to them, and
gives those or nothing. An `Int` or `Bytes` gets a note on what to pass instead.

  $ cat > types.mori <<'MORI'
  > extern "C" {
  >   fn strlen(s: String) -> Int
  >   fn fill(buf: Ptr[Ptr[UInt8]], value: Float, ok: Bool)
  >   fn rows(of table: Bytes) -> List[Int]
  >   fn swap(self, by: CInt) -> CSize
  > }
  > MORI
  $ mori check types.mori
  error[E0112]: a C function cannot take a parameter of type `String`
   --> types.mori:2:16
    |
  2 |   fn strlen(s: String) -> Int
    |                ^^^^^^ not a C type
    = note: C takes the sized integers, `Float`, `Bool`, `CInt`, `CUInt`, `CLong`, `CULong`, `CSize`, `CFloat`, `Ptr[T]` and the structs an `extern` block declares (D0054, D0118, D0119)
    = note: C reads bytes through a `Ptr[UInt8]`, which `bytes.ptr()` gives
  
  error[E0112]: a C function cannot take a result of type `Int`
   --> types.mori:2:27
    |
  2 |   fn strlen(s: String) -> Int
    |                           ^^^ not a C type
    = note: C takes the sized integers, `Float`, `Bool`, `CInt`, `CUInt`, `CLong`, `CULong`, `CSize`, `CFloat`, `Ptr[T]` and the structs an `extern` block declares (D0054, D0118, D0119)
    = note: an `Int` becomes a C integer with `CLong.from(n)` or a sibling such as `CUInt.from(n)`
  
  error[E0112]: a C function cannot take a parameter of type `Bytes`
   --> types.mori:4:21
    |
  4 |   fn rows(of table: Bytes) -> List[Int]
    |                     ^^^^^ not a C type
    = note: C takes the sized integers, `Float`, `Bool`, `CInt`, `CUInt`, `CLong`, `CULong`, `CSize`, `CFloat`, `Ptr[T]` and the structs an `extern` block declares (D0054, D0118, D0119)
    = note: C reads bytes through a `Ptr[UInt8]`, which `bytes.ptr()` gives, and writes them through a `var` parameter (D0120)
  
  error[E0112]: a C function cannot take a result of type `List[Int]`
   --> types.mori:4:31
    |
  4 |   fn rows(of table: Bytes) -> List[Int]
    |                               ^^^^^^^^^ not a C type
    = note: C takes the sized integers, `Float`, `Bool`, `CInt`, `CUInt`, `CLong`, `CULong`, `CSize`, `CFloat`, `Ptr[T]` and the structs an `extern` block declares (D0054, D0118, D0119)
  
  error[E0112]: a C function takes no `self`
   --> types.mori:5:11
    |
  5 |   fn swap(self, by: CInt) -> CSize
    |           ^^^^ not a C value
    = note: an `extern` block declares plain functions (D0054)
  
  [1]

A call outside `unsafe` is an error whose fix wraps the call in an `unsafe` block. A C
function as a value is one even inside `unsafe`, and so is passing it to another function.

  $ cat > calls.mori <<'MORI'
  > extern "C" {
  >   fn abs(n: CInt) -> CInt
  > }
  > let n = abs(CInt.from(-3)).to_int()
  > let absolute = unsafe { abs }
  > let m = unsafe { [CInt.from(-1)].map(abs) }
  > let fine = unsafe { abs(CInt.from(-3)) }.to_int()
  > MORI
  $ mori check calls.mori
  error[E0110]: calling the C function `abs` needs `unsafe`
   --> calls.mori:4:9
    |
  4 | let n = abs(CInt.from(-3)).to_int()
    |         ^^^ called outside `unsafe`
    = note: C code can break any rule Mori keeps, so each call of it is marked (D0054)
    = note: the usual shape is a small safe function around the `unsafe` block, which keeps the C function's rules so its callers need not
    = help: call it inside `unsafe`
  
  error[E0111]: `abs` is a C function, so it can only be called
   --> calls.mori:5:25
    |
  5 | let absolute = unsafe { abs }
    |                         ^^^ used as a value
    = note: a function value could carry it out of `unsafe` and be called anywhere (D0054)
    = note: pass a Mori function that calls `abs` instead
  
  error[E0111]: `abs` is a C function, so it can only be called
   --> calls.mori:6:38
    |
  6 | let m = unsafe { [CInt.from(-1)].map(abs) }
    |                                      ^^^ used as a value
    = note: a function value could carry it out of `unsafe` and be called anywhere (D0054)
    = note: pass a Mori function that calls `abs` instead
  
  [1]
  $ mori check --json calls.mori | grep -B6 '"replacement"' | grep -E '"offset"|replacement'
                "start": { "offset": 49, "line": 4, "column": 9 },
                "end": { "offset": 49, "line": 4, "column": 9 }
              "replacement": "unsafe { "
                "start": { "offset": 67, "line": 4, "column": 27 },
                "end": { "offset": 67, "line": 4, "column": 27 }
              "replacement": " }"

`pub extern "C"` makes each of the block's functions public (D0109). A call through the
module's name needs `unsafe` as a local call does, and the function is no value there
either. A function of a block without `pub` stays private, and `pub` on one function is an
error whose note points to the block's.

  $ mkdir lib
  $ cat > lib/cmath.mori <<'MORI'
  > module Cmath
  > 
  > pub extern "C" {
  >   fn abs(n: CInt) -> CInt
  > }
  > 
  > extern "C" {
  >   fn labs(n: CLong) -> CLong
  > }
  > MORI
  $ cat > outside.mori <<'MORI'
  > import lib/cmath
  > let n = cmath.abs(CInt.from(-3)).to_int()
  > let f = unsafe { cmath.abs }
  > let fine = unsafe { cmath.abs(CInt.from(-3)) }.to_int()
  > MORI
  $ mori check outside.mori
  error[E0110]: calling the C function `abs` needs `unsafe`
   --> outside.mori:2:15
    |
  2 | let n = cmath.abs(CInt.from(-3)).to_int()
    |               ^^^ called outside `unsafe`
    = note: C code can break any rule Mori keeps, so each call of it is marked (D0054)
    = note: the usual shape is a small safe function around the `unsafe` block, which keeps the C function's rules so its callers need not
    = help: call it inside `unsafe`
  
  error[E0111]: `abs` is a C function, so it can only be called
   --> outside.mori:3:24
    |
  3 | let f = unsafe { cmath.abs }
    |                        ^^^ used as a value
    = note: a function value could carry it out of `unsafe` and be called anywhere (D0054)
    = note: pass a Mori function that calls `abs` instead
  
  [1]
  $ printf 'import lib/cmath\nlet n = unsafe { cmath.labs(CLong.from(-4)) }\n' > private.mori
  $ mori check private.mori
  error[E0045]: `labs` is private to `lib/cmath`
   --> private.mori:2:24
    |
  2 | let n = unsafe { cmath.labs(CLong.from(-4)) }
    |                        ^^^^
    = note: only `pub` names can be used outside `lib/cmath`
  
  [1]
  $ printf 'extern "C" {\n  pub fn abs(n: CInt) -> CInt\n}\n' > one.mori
  $ mori check one.mori
  error[E0035]: `pub` does not apply here
   --> one.mori:2:3
    |
  2 |   pub fn abs(n: CInt) -> CInt
    |   ^^^
    = note: `pub` marks items, and methods in an `extend` block
    = note: `pub extern "C" { ... }` makes each of a block's functions public (D0109)
    = help: remove `pub`
  
  [1]

`blocking fn` marks a C function that may block, so a built program runs it on the blocking
pool (D0114). Only a function in an `extern` block can be `blocking`: Mori runs any other
function itself, and E0114's fix removes the word. `blocking` stays an ordinary name
elsewhere, as `from` does, and `mori fmt` keeps it.

  $ cat > blocking.mori <<'MORI'
  > extern "C" from "curl" {
  >   blocking   fn curl_easy_perform(handle: Ptr[UInt8]) -> CInt
  >   fn curl_easy_init() -> Ptr[UInt8]
  > }
  > 
  > let blocking = 3
  > print("#{blocking}")
  > MORI
  $ mori fmt blocking.mori && sed -n 2p blocking.mori
    blocking fn curl_easy_perform(handle: Ptr[UInt8]) -> CInt
  $ mori run blocking.mori
  3
  $ cat > misplaced.mori <<'MORI'
  > blocking fn fetch() -> Int {
  >   1
  > }
  > 
  > actor Poller {
  >   blocking fn poll() {}
  > }
  > MORI
  $ mori check misplaced.mori
  error[E0114]: only a function in an `extern` block can be `blocking`
   --> misplaced.mori:1:1
    |
  1 | blocking fn fetch() -> Int {
    | ^^^^^^^^ Mori runs this function itself
    = note: `blocking fn` marks a C function that may block, so a built program runs it on a thread of its own (D0114)
    = help: remove `blocking`
  
  error[E0114]: only a function in an `extern` block can be `blocking`
   --> misplaced.mori:6:3
    |
  6 |   blocking fn poll() {}
    |   ^^^^^^^^ Mori runs this function itself
    = note: `blocking fn` marks a C function that may block, so a built program runs it on a thread of its own (D0114)
    = help: remove `blocking`
  
  [1]

`CFloat` is C's `float` (D0119). `from` rounds to the nearest one, as a built program's does.

  $ printf 'print("#{CFloat.from(0.1).to_float()} #{CFloat.from(-1.0e39).to_float()}")\n' > cfloat.mori
  $ mori run cfloat.mori
  0.10000000149011612 -Infinity

A C function whose symbol is not a Mori function name, as raylib's capitalized ones are,
names it after `=` (D0119). Mori code calls it by its Mori name. `mori fmt` keeps the
symbol, and a string that is not a C identifier is E0115.

  $ cat > symbol.mori <<'MORI'
  > extern "C" {
  >   fn absolute(n: CInt) -> CInt   =  "abs"
  >   fn bump()="Bump"
  > }
  > MORI
  $ mori fmt symbol.mori && cat symbol.mori
  extern "C" {
    fn absolute(n: CInt) -> CInt = "abs"
    fn bump() = "Bump"
  }
  $ mori check symbol.mori
  $ cat > bad-symbol.mori <<'MORI'
  > extern "C" {
  >   fn draw() = "Draw Text"
  >   fn shout() = "#{x}"
  > }
  > MORI
  $ mori check bad-symbol.mori
  error[E0115]: `Draw Text` is not a C symbol
   --> bad-symbol.mori:2:15
    |
  2 |   fn draw() = "Draw Text"
    |               ^^^^^^^^^^^ not a C identifier
    = note: a C symbol is a letter or `_`, then letters, digits and `_`, as `"InitWindow"` is (D0119)
  
  error[E0033]: a C symbol cannot interpolate
   --> bad-symbol.mori:3:16
    |
  3 |   fn shout() = "#{x}"
    |                ^^^^^^
    = note: write `\#{` for a literal `#{`
  
  [1]

An `extern` block declares a C struct as a record type (D0118), which Mori code makes, reads
and derives for as it does any record. `mori fmt` formats it where it is written. Its
fields are C values; it takes no type parameters, is no variant type, and cannot hold
itself, which would make it endless. Each is E0112. A struct may hold a pointer to its own
type, and other structs.

  $ cat > structs.mori <<'MORI'
  > extern "C" from "raylib" {
  >   /// A point, as raylib's `Vector2` is.
  >   type Vector2 = {x: CFloat,   y: CFloat}
  >   type Color = { r: UInt8, g: UInt8, b: UInt8, a: UInt8 }   derive(Eq,Show)
  >   type Node = { at: Vector2, next: Ptr[Node] }
  >   fn draw_pixel(at: Vector2, color: Color) = "DrawPixelV"
  > }
  > 
  > let red = Color { r: 230, g: 41, b: 55, a: 255 }
  > print("#{red} #{{ ..red, a: 0 } == red}")
  > MORI
  $ mori fmt structs.mori && head -7 structs.mori
  extern "C" from "raylib" {
    /// A point, as raylib's `Vector2` is.
    type Vector2 = { x: CFloat, y: CFloat }
    type Color = { r: UInt8, g: UInt8, b: UInt8, a: UInt8 } derive(Eq, Show)
    type Node = { at: Vector2, next: Ptr[Node] }
    fn draw_pixel(at: Vector2, color: Color) = "DrawPixelV"
  }
  $ mori check structs.mori
  $ cat > bad-structs.mori <<'MORI'
  > extern "C" {
  >   type Pair[T] = { a: T, b: T }
  >   type Shape =
  >     | Circle(radius: Float)
  >   type Named = { name: String, size: CSize }
  >   type Ring = { link: Link }
  >   type Link = { ring: Ring }
  > }
  > MORI
  $ mori check bad-structs.mori
  error[E0112]: a C struct takes no type parameters
   --> bad-structs.mori:2:13
    |
  2 |   type Pair[T] = { a: T, b: T }
    |             ^ a type parameter
    = note: C lays a struct out once, so its fields' types are fixed (D0118)
  
  error[E0112]: a C struct is a record of C fields
   --> bad-structs.mori:3:8
    |
  3 |   type Shape =
    |        ^^^^^ not a record
    = note: an `extern` block declares a struct as `type Color = { r: UInt8, g: UInt8, b: UInt8, a: UInt8 }` (D0118)
  
  error[E0112]: a C struct cannot hold a field of type `String`
   --> bad-structs.mori:5:24
    |
  5 |   type Named = { name: String, size: CSize }
    |                        ^^^^^^ not a C type
    = note: a field takes what a C function does: the sized integers, `Float`, `Bool`, the C integer types, `CFloat`, `Ptr[T]` and other C structs (D0118)
  
  error[E0112]: the C struct `Ring` holds itself
   --> bad-structs.mori:6:8
    |
  6 |   type Ring = { link: Link }
    |        ^^^^ held by value through its fields
    = note: C cannot lay out a struct that holds itself; hold a `Ptr` to it instead
  
  error[E0112]: the C struct `Link` holds itself
   --> bad-structs.mori:7:8
    |
  7 |   type Link = { ring: Ring }
    |        ^^^^ held by value through its fields
    = note: C cannot lay out a struct that holds itself; hold a `Ptr` to it instead
  
  [1]
  $ printf 'extern "C" {\n  opaque type Handle = CInt\n}\n' > opaque.mori
  $ mori check opaque.mori
  error[E0112]: a C struct is a record of C fields
   --> opaque.mori:2:15
    |
  2 |   opaque type Handle = CInt
    |               ^^^^^^ not a record
    = note: an `extern` block declares a struct as `type Color = { r: UInt8, g: UInt8, b: UInt8, a: UInt8 }` (D0118)
  
  [1]

A pointer's `read()` copies what it points to into Mori (D0118). C may have freed it, so the
read needs `unsafe`, or it is E0117, whose fix wraps the call; and only C knows how a value
lies in memory, so it reads a type C takes or a C struct, or it is E0112, which a type
parameter is not. `Ptr.read` cannot be a value (E0111), which could carry it out of
`unsafe`. `p.is_null()` is safe.

  $ cat > read.mori <<'MORI'
  > extern "C" {
  >   type Pair = { a: CInt, b: CInt }
  >   fn pair_at(i: CInt) -> Ptr[Pair]
  > }
  > 
  > fn first[T](_ p: Ptr[T]) -> T {
  >   unsafe { p.read() }
  > }
  > 
  > let p = unsafe { pair_at(CInt.from(0)) }
  > let pair = p.read()
  > let reader = Ptr.read
  > print("#{p.is_null()}")
  > MORI
  $ mori check read.mori
  error[E0112]: C cannot read a value of type `T`
   --> read.mori:7:14
    |
  7 |   unsafe { p.read() }
    |              ^^^^ what the pointer points to
    = note: C lays out the types a C function takes and the structs an `extern` block declares, so `read()` reads only those (D0118)
  
  error[E0117]: reading through a pointer needs `unsafe`
    --> read.mori:11:14
     |
  11 | let pair = p.read()
     |              ^^^^ read outside `unsafe`
     = note: C may have freed what a pointer points to, or put something else there, so each read is marked (D0118)
     = help: call it inside `unsafe`
  
  error[E0111]: `Ptr.read` reads C memory, so it can only be called
    --> read.mori:12:18
     |
  12 | let reader = Ptr.read
     |                  ^^^^ used as a value
     = note: a function value could carry it out of `unsafe` and be called anywhere (D0118)
  
  [1]
  $ mori check --json read.mori | grep -B3 '"replacement"' | grep -E 'start|replacement'
                "start": { "offset": 195, "line": 11, "column": 12 },
              "replacement": "unsafe { "
                "start": { "offset": 203, "line": 11, "column": 20 },
              "replacement": " }"
  $ printf 'let b = "A".to_utf8()\nlet p = b.ptr()\nprint("#{unsafe { p.read() }.to_int()} #{p.is_null()}")\n' > bytes.mori
  $ mori run bytes.mori
  65 false

A C struct's `s.ptr()` gives C a pointer to a copy of it, so the struct's module cannot define
a `ptr` method of its own, wherever it writes it.

  $ printf 'fn Color.ptr(self) -> Int {\n  1\n}\n\nextern "C" {\n  type Color = { r: UInt8 }\n}\n' > clash.mori
  $ mori check clash.mori
  error[E0047]: `Color.ptr()` is defined twice
   --> clash.mori:1:10
    |
  1 | fn Color.ptr(self) -> Int {
    |          ^^^
    = note: a C struct has a `ptr()` method of its own, which copies it for C (D0118); give this one another name
  
  [1]

A C function's `var` parameter is memory C writes (D0120): a C type, a C struct or `Bytes`.
`mori fmt` keeps the keyword. The argument is a place, which takes what C wrote: anything
else is E0085, and a binding that is not `var` is E0061. Two `var` arguments of one call
cannot overlap (E0118), though two fields of one record can both be written. Only a C
function takes a `var` parameter (E0119), whose fix removes the keyword.

  $ cat > var.mori <<'MORI'
  > extern "C" {
  >   type Pt = { x: CInt, y: CInt }
  >   fn fill(var   buf: Bytes, n: CSize) -> CSize
  >   fn swap(var a: CInt, var b: CInt)
  >   fn name(var s: String)
  >   fn nudge(var p: Pt, var x: CInt)
  > }
  > 
  > let fixed = Bytes.zeroed(4)
  > var n = CInt.from(1)
  > var pt = Pt { x: CInt.from(0), y: CInt.from(0) }
  > unsafe {
  >   fill(fixed, n: CSize.from(4))
  >   fill(Bytes.zeroed(2), n: CSize.from(2))
  >   swap(n, b: n)
  >   swap(pt.x, b: pt.y)
  >   nudge(pt, x: pt.x)
  > }
  > MORI
  $ mori check var.mori
  error[E0112]: a C function cannot take a `var` parameter of type `String`
   --> var.mori:5:18
    |
  5 |   fn name(var s: String)
    |                  ^^^^^^ not a C type
    = note: C takes the sized integers, `Float`, `Bool`, `CInt`, `CUInt`, `CLong`, `CULong`, `CSize`, `CFloat`, `Ptr[T]` and the structs an `extern` block declares (D0054, D0118, D0119)
    = note: C reads bytes through a `Ptr[UInt8]`, which `bytes.ptr()` gives
    = note: a `var` parameter may also be `Bytes`, whose bytes C writes (D0120)
  
  error[E0061]: `fixed` is not a `var`, so `fill` cannot write it
    --> var.mori:13:8
     |
   9 | let fixed = Bytes.zeroed(4)
     |     ----- bound here
  13 |   fill(fixed, n: CSize.from(4))
     |        ^^^^^ `fill` takes it as `var`
     = help: bind it with `var`
  
  error[E0085]: `fill` writes this argument, but it is not stored anywhere
    --> var.mori:14:8
     |
  14 |   fill(Bytes.zeroed(2), n: CSize.from(2))
     |        ^^^^^^^^^^^^^^^ a temporary value
     = note: C writes a `var` parameter, and the argument's place takes what it wrote: a `var` binding, an actor's `state` field or `self` in a `var self` method, then any fields and indexes (D0120); bind the value with `var` first
  
  error[E0118]: `n` overlaps `n`, which `swap` also writes
    --> var.mori:15:14
     |
  15 |   swap(n, b: n)
     |              ^ the second `var` argument
     |        - the first
     = note: C writes both, and the places take what it wrote one after the other, so one write would be lost (D0120); two indexes may be the same, so they count as one place
  
  error[E0118]: `pt.x` overlaps `pt`, which `nudge` also writes
    --> var.mori:17:16
     |
  17 |   nudge(pt, x: pt.x)
     |                ^^^^ the second `var` argument
     |         -- the first
     = note: C writes both, and the places take what it wrote one after the other, so one write would be lost (D0120); two indexes may be the same, so they count as one place
  
  [1]
  $ mori fmt var.mori && sed -n 3p var.mori
    fn fill(var buf: Bytes, n: CSize) -> CSize
  $ printf 'fn grow(var by n: Int) -> Int {\n  n\n}\n' > mori-var.mori
  $ mori check mori-var.mori
  error[E0119]: only a C function takes a `var` parameter
   --> mori-var.mori:1:9
    |
  1 | fn grow(var by n: Int) -> Int {
    |         ^^^ a `var` parameter
    = note: a Mori function changes only `self`, as a `var self` method (D0029); C writes a `var` parameter of a function an `extern` block declares (D0120)
    = note: return the new value instead, and let the caller store it
    = help: remove `var`
  
  [1]

A C function's parameter may be a function, which C calls back during the call (D0121). Its
parameters and result must be C values, or no result. A `blocking fn` runs on the blocking
pool, where no process can run Mori code, so it cannot take a function (E0120).

  $ cat > callback.mori <<'MORI'
  > extern "C" {
  >   fn sort_with(cmp: (String) -> CInt)
  >   fn each(f: (CInt) -> String)
  >   blocking fn slow_visit(n: CInt, each: (CInt) -> CInt) -> CInt
  >   fn fine(cmp: (Ptr[CInt], Ptr[CInt]) -> CInt, done: () -> ())
  > }
  > MORI
  $ mori check callback.mori
  error[E0112]: a C function cannot take a function of type `(String) -> CInt`
   --> callback.mori:2:21
    |
  2 |   fn sort_with(cmp: (String) -> CInt)
    |                     ^^^^^^^^^^^^^^^^ not a C type
    = note: C takes the sized integers, `Float`, `Bool`, `CInt`, `CUInt`, `CLong`, `CULong`, `CSize`, `CFloat`, `Ptr[T]` and the structs an `extern` block declares (D0054, D0118, D0119)
    = note: a function C calls back takes C values and gives one, or nothing (D0121)
  
  error[E0112]: a C function cannot take a function of type `(CInt) -> String`
   --> callback.mori:3:14
    |
  3 |   fn each(f: (CInt) -> String)
    |              ^^^^^^^^^^^^^^^^ not a C type
    = note: C takes the sized integers, `Float`, `Bool`, `CInt`, `CUInt`, `CLong`, `CULong`, `CSize`, `CFloat`, `Ptr[T]` and the structs an `extern` block declares (D0054, D0118, D0119)
    = note: a function C calls back takes C values and gives one, or nothing (D0121)
  
  error[E0120]: a `blocking fn` cannot take a function
   --> callback.mori:4:41
    |
  4 |   blocking fn slow_visit(n: CInt, each: (CInt) -> CInt) -> CInt
    |                                         ^^^^^^^^^^^^^^ a function C would call
    |   -------- it runs on the blocking pool
    = note: C calls a function back on the thread the call runs on, and a `blocking fn` runs on a thread of the blocking pool, where no process can run Mori code (D0114, D0121)
  
  [1]

`mori run` and `mori test` call C through a library they compile for the program (D0122),
here linked to zlib. Comptime code and `Mori.eval` cannot call C: each C function such code
would call is E0113, at its declaration, so a plugin cannot reach C whatever it was granted.
`mori check` runs nothing, so it has nothing to report.

  $ cat > crc.mori <<'MORI'
  > extern "C" from "z" {
  >   fn crc32(crc: CULong, buf: Ptr[UInt8], len: CUInt) -> CULong
  >   fn adler32(adler: CULong, buf: Ptr[UInt8], len: CUInt) -> CULong
  > }
  > 
  > fn crc(of data: Bytes) -> Int {
  >   let length = CUInt.from(data.length())
  >   unsafe { crc32(CULong.from(0), buf: data.ptr(), len: length) }.to_int()
  > }
  > 
  > test "the check value" {
  >   assert crc(of: "123456789".to_utf8()) == 0xcbf43926
  > }
  > 
  > print("#{crc(of: "hello".to_utf8())}")
  > MORI
  $ mori check crc.mori
  $ mori run crc.mori
  907060870
  $ mori test crc.mori
  test "the check value" ... ok
  1 passed, 0 failed
  $ cat > comptime.mori <<'MORI'
  > extern "C" {
  >   fn abs(n: CInt) -> CInt
  > }
  > comptime fn absolute(_ n: Int) -> Int {
  >   unsafe { abs(CInt.from(n)) }.to_int()
  > }
  > print("#{absolute(-3)}")
  > MORI
  $ mori check comptime.mori
  error[E0113]: comptime code cannot call the C function `abs`
   --> comptime.mori:2:6
    |
  2 |   fn abs(n: CInt) -> CInt
    |      ^^^ a C function
    = note: only `mori run`, `mori test` and a built program call C: code that runs while compiling, or under `Mori.eval`, cannot, so a plugin cannot reach C whatever it was granted (D0122)
  
  [1]
  $ cat > comptime-read.mori <<'MORI'
  > comptime fn first_byte(_ s: String) -> Int {
  >   unsafe { s.to_utf8().ptr().read() }.to_int()
  > }
  > print("#{first_byte("A")}")
  > MORI
  $ mori check comptime-read.mori
  error[E0113]: comptime code cannot read through a pointer
   --> comptime-read.mori:2:12
    |
  2 |   unsafe { s.to_utf8().ptr().read() }.to_int()
    |            ^^^^^^^^^^^^^^^^^^^^^^^^ a read
    = note: only `mori run`, `mori test` and a built program call C: code that runs while compiling, or under `Mori.eval`, cannot, so a plugin cannot reach C whatever it was granted (D0122)
  
  [1]
  $ cat > host.mori <<'MORI'
  > let dir = env.fs.dir(".").read_only()
  > let budget = Budget { reductions: 100_000, bytes: 16_000_000 }
  > for path in env.args {
  >   match dir.read(path) {
  >     Ok(code) -> print("#{path}: #{Mori.eval[String](code, caps: [], budget)}")
  >     Err(e)   -> print("#{path}: #{e}")
  >   }
  > }
  > MORI
  $ printf 'extern "C" {\n  fn abs(n: CInt) -> CInt\n}\n"#{unsafe { abs(CInt.from(-3)) }.to_int()}"\n' > plugin.mori
  $ mori run host.mori plugin.mori
  plugin.mori: Err(Rejected([Diagnostic { line: 2, message: "evaluated code cannot call the C function `abs`" }]))

A program that declares a C function and never calls it runs.

  $ printf 'extern "C" {\n  fn abs(n: CInt) -> CInt\n}\nprint("no C here")\n' > unused.mori
  $ mori run unused.mori
  no C here
