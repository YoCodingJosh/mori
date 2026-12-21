C interop (D0054). An `extern` block declares C functions, which only code inside `unsafe`
may call, and only call: a function value could carry one out of the block. Their
parameters and results are C types. The interpreter cannot call C, so code it would run
that calls a C function is an error there; `mori build` links the library (build-ffi.t).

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
    = note: C takes the sized integers, `Float`, `Bool`, `CInt`, `CUInt`, `CLong`, `CULong`, `CSize`, `CFloat` and `Ptr[T]` (D0054, D0119)
    = note: C reads bytes through a `Ptr[UInt8]`, which `bytes.ptr()` gives
  
  error[E0112]: a C function cannot take a result of type `Int`
   --> types.mori:2:27
    |
  2 |   fn strlen(s: String) -> Int
    |                           ^^^ not a C type
    = note: C takes the sized integers, `Float`, `Bool`, `CInt`, `CUInt`, `CLong`, `CULong`, `CSize`, `CFloat` and `Ptr[T]` (D0054, D0119)
    = note: an `Int` becomes a C integer with `CLong.from(n)` or a sibling such as `CUInt.from(n)`
  
  error[E0112]: a C function cannot take a parameter of type `Bytes`
   --> types.mori:4:21
    |
  4 |   fn rows(of table: Bytes) -> List[Int]
    |                     ^^^^^ not a C type
    = note: C takes the sized integers, `Float`, `Bool`, `CInt`, `CUInt`, `CLong`, `CULong`, `CSize`, `CFloat` and `Ptr[T]` (D0054, D0119)
    = note: C reads bytes through a `Ptr[UInt8]`, which `bytes.ptr()` gives
  
  error[E0112]: a C function cannot take a result of type `List[Int]`
   --> types.mori:4:31
    |
  4 |   fn rows(of table: Bytes) -> List[Int]
    |                               ^^^^^^^^^ not a C type
    = note: C takes the sized integers, `Float`, `Bool`, `CInt`, `CUInt`, `CLong`, `CULong`, `CSize`, `CFloat` and `Ptr[T]` (D0054, D0119)
  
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

The interpreter refuses each C function the code it runs would call, at its declaration:
`mori run`, `mori test`, comptime code and `Mori.eval`, which rejects a plugin that calls C
whatever it was granted. `mori check` runs nothing, so it has nothing to report.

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
  error[E0113]: `mori run` cannot call the C function `crc32`
   --> crc.mori:2:6
    |
  2 |   fn crc32(crc: CULong, buf: Ptr[UInt8], len: CUInt) -> CULong
    |      ^^^^^ a C function
    = note: the interpreter cannot call C: `mori build` links the library, and the binary it makes calls it (D0054)
    = note: build it with `mori build crc.mori`, then run the binary
  
  [1]
  $ mori test crc.mori
  error[E0113]: `mori test` cannot call the C function `crc32`
   --> crc.mori:2:6
    |
  2 |   fn crc32(crc: CULong, buf: Ptr[UInt8], len: CUInt) -> CULong
    |      ^^^^^ a C function
    = note: the interpreter cannot call C: `mori build` links the library, and the binary it makes calls it (D0054)
    = note: build it with `mori build crc.mori`, then run the binary
  
  [1]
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
    = note: the interpreter cannot call C: `mori build` links the library, and the binary it makes calls it (D0054)
  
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
