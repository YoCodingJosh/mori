The C integer types (D0054) are as wide as the platform's C types. `from` crashes when the
number does not fit, as overflow does, and `to_int()` converts back. Both tiers agree.

  $ cat > convert.mori <<'MORI'
  > let a = CInt.from(-2147483648)
  > let b = CUInt.from(4294967295)
  > let c = CLong.from(-9223372036854775807)
  > let d = CULong.from(9223372036854775807)
  > let e = CSize.from(12)
  > print("#{a.to_int()} #{b.to_int()} #{c.to_int()} #{d.to_int()} #{e.to_int()}")
  > let bytes = "hi".to_utf8()
  > let p = bytes.ptr()
  > print("#{CUInt.from(-1).to_int()}")
  > MORI
  $ mori run convert.mori
  -2147483648 4294967295 -9223372036854775807 9223372036854775807 12
  crash: integer overflow
    at convert.mori:9:10
  [101]
  $ mori build --check-leaks convert.mori && ./convert
  -2147483648 4294967295 -9223372036854775807 9223372036854775807 12
  crash: integer overflow
    at convert.mori:9:10
  [101]
  $ printf 'print("#{CInt.from(2147483648).to_int()}")\n' > wide.mori
  $ mori run wide.mori
  crash: integer overflow
    at wide.mori:1:10
  [101]
  $ mori build wide.mori && ./wide
  crash: integer overflow
    at wide.mori:1:10
  [101]

`mori build` calls a C function through a wrapper that converts each argument to its C
type and the result back, and links the library `from` names: here a static `libdemo.a`
the test makes, found through `-L.` in `CFLAGS`. A function from C's own library needs no
`from`. Each C function is declared under a name of its own bound to its symbol, so
`strlen` and `sqrt` do not clash with the headers the generated C includes. A pointer C
returns can be passed back to C, and a C result past `Int`'s largest crashes at
`to_int()`.

`mori run` calls the same functions through a library it compiles for the program
(D0122), which links the shared `libdemo.so` the test makes too. Its `CFLAGS` name only
that library's directory, since the sanitizers CI adds would make a library the `mori`
command cannot load, and `LD_LIBRARY_PATH` finds `libdemo.so` when the library loads.

  $ cat > demo.c <<'C'
  > #include <stdbool.h>
  > #include <stddef.h>
  > #include <stdint.h>
  > 
  > static int calls;
  > 
  > bool is_even(int64_t n) { return n % 2 == 0; }
  > uint8_t low_byte(uint32_t n) { return (uint8_t)n; }
  > int8_t negate8(int8_t n) { return (int8_t)-n; }
  > double half(double x) { return x / 2; }
  > void bump(void) { calls++; }
  > int count(void) { return calls; }
  > size_t sum(const unsigned char *bytes, size_t length) {
  >   size_t total = 0;
  >   for (size_t i = 0; i < length; i++) total += bytes[i];
  >   return total;
  > }
  > const char *greeting(void) { return "hello"; }
  > unsigned long largest(void) { return (unsigned long)-1; }
  > float scale(float x, float by) { return x * by; }
  > C
  $ ${CC:-cc} -c demo.c -o demo.o && ar rcs libdemo.a demo.o
  $ mkdir shared && ${CC:-cc} -shared -fPIC demo.c -o shared/libdemo.so
  $ export LD_LIBRARY_PATH=shared
  $ cat > ffi.mori <<'MORI'
  > extern "C" from "demo" {
  >   fn is_even(n: Int64) -> Bool
  >   fn low_byte(n: UInt32) -> UInt8
  >   fn negate8(n: Int8) -> Int8
  >   fn half(x: Float) -> Float
  >   fn bump()
  >   fn count() -> CInt
  >   fn sum(bytes: Ptr[UInt8], length: CSize) -> CSize
  >   fn greeting() -> Ptr[UInt8]
  >   fn largest() -> CULong
  > }
  > 
  > extern "C" {
  >   fn abs(n: CInt) -> CInt
  >   fn labs(n: CLong) -> CLong
  >   fn strlen(s: Ptr[UInt8]) -> CSize
  >   fn sqrt(x: Float) -> Float
  > }
  > 
  > fn total(of bytes: Bytes) -> Int {
  >   unsafe { sum(bytes.ptr(), length: CSize.from(bytes.length())) }.to_int()
  > }
  > 
  > unsafe {
  >   print("#{is_even(4)} #{is_even(7)} #{low_byte(258)} #{negate8(-5)} #{half(3.0)}")
  >   bump()
  >   bump()
  >   print("#{count().to_int()} #{abs(CInt.from(-3)).to_int()} #{labs(CLong.from(-4)).to_int()}")
  >   print("#{strlen(greeting()).to_int()} #{sqrt(2.0)} #{total(of: "abc".to_utf8())}")
  > }
  > print("#{unsafe { largest() }.to_int()}")
  > MORI
  $ CFLAGS="-L. $CFLAGS" mori build --check-leaks ffi.mori && ./ffi
  true false 2 5 1.5
  2 3 4
  5 1.4142135623730951 294
  crash: integer overflow
    at ffi.mori:31:10
  [101]
  $ CFLAGS=-Lshared mori run ffi.mori
  true false 2 5 1.5
  2 3 4
  5 1.4142135623730951 294
  crash: integer overflow
    at ffi.mori:31:10
  [101]
  $ mori build --emit-c ffi.mori | grep -A3 '^/\* `sum`' | sed 's/mori_c[0-9][0-9]*_/mori_cN_/g'
  /* `sum`, from the library `demo` (D0054). */
  size_t mori_cN_sum_symbol(void *, size_t) __asm__(MORI_C_SYMBOL("sum"));
  static mv mori_cN_sum(mv a0, mv a1) {
    return mori_c_size(mori_cN_sum_symbol(mori_c_pointer(a0), (size_t)mori_c_integer(a1)));


A module's `pub extern "C"` block gives its functions to the modules that import it
(D0109). The program links each library a module it imports names, here `demo`, in both
tiers. When `mori run` cannot compile or load its library, as when the linker cannot find
`libdemo`, the program does not start (E0116), and the error points at the first C
function it calls.

  $ mkdir lib
  $ cat > lib/demo.mori <<'MORI'
  > module Demo
  > 
  > pub extern "C" from "demo" {
  >   fn is_even(n: Int64) -> Bool
  >   fn half(x: Float) -> Float
  > }
  > MORI
  $ cat > imported.mori <<'MORI'
  > import lib/demo
  > 
  > unsafe { print("#{demo.is_even(10)} #{demo.half(5.0)}") }
  > MORI
  $ CFLAGS="-L. $CFLAGS" mori build --check-leaks imported.mori && ./imported
  true 2.5
  $ CFLAGS=-Lshared mori run imported.mori
  true 2.5
  $ CC=cc CFLAGS= mori run imported.mori 2>&1 | sed -n '/^error/,$p'
  error[E0116]: `mori run` could not make the C functions this program calls
   --> lib/demo.mori:4:6
    |
  4 |   fn is_even(n: Int64) -> Bool
    |      ^^^^^^^ the first of them
    = note: `cc` failed with status 1
    = note: it compiles a thunk for each C function with `$CC` and `$CFLAGS`, and loads them with the libraries they come from, which must be shared, as `libz.so` is (D0122)
  

A C function declared with `= "symbol"` binds that symbol under its Mori name (D0119), so
a library's capitalized names, as raylib's are, can be called.

  $ cat > symbols.mori <<'MORI'
  > extern "C" {
  >   fn absolute(n: CInt) -> CInt = "abs"
  > }
  > 
  > extern "C" from "demo" {
  >   fn halve(x: Float) -> Float = "half"
  > }
  > 
  > unsafe { print("#{absolute(CInt.from(-7)).to_int()} #{halve(9.0)}") }
  > MORI
  $ CFLAGS="-L. $CFLAGS" mori build --check-leaks symbols.mori && ./symbols
  7 4.5
  $ CFLAGS=-Lshared mori run symbols.mori
  7 4.5
  $ mori build --emit-c symbols.mori | grep '__asm__' | sed 's/mori_c[0-9][0-9]*_/mori_cN_/g'
  int mori_cN_absolute_symbol(int) __asm__(MORI_C_SYMBOL("abs"));
  double mori_cN_halve_symbol(double) __asm__(MORI_C_SYMBOL("half"));

`CFloat` is C's `float` (D0119). `from` rounds to the nearest one, and a number past its
range becomes an infinity of the same sign, in both tiers. A C function takes and gives
one as a `float`.

  $ cat > cfloat.mori <<'MORI'
  > extern "C" from "demo" {
  >   fn scale(x: CFloat, by: CFloat) -> CFloat
  > }
  > 
  > let tenth = CFloat.from(0.1).to_float()
  > let big = CFloat.from(1.0e39).to_float()
  > let largest = CFloat.from(3.4028235e38).to_float()
  > print("#{tenth} #{big} #{CFloat.from(-1.0e39).to_float()} #{largest}")
  > print("#{unsafe { scale(CFloat.from(1.5), by: CFloat.from(0.1)) }.to_float()}")
  > MORI
  $ CFLAGS="-L. $CFLAGS" mori build --check-leaks cfloat.mori && ./cfloat
  0.10000000149011612 Infinity -Infinity 3.4028234663852886e+38
  0.15000000596046448
  $ CFLAGS=-Lshared mori run cfloat.mori
  0.10000000149011612 Infinity -Infinity 3.4028234663852886e+38
  0.15000000596046448

C takes and returns an `extern` block's structs by value, nested ones too (D0118). Each
struct is a C `typedef` of the fields' C types in their order, and a struct C returns is a
new record, which derives as any record does. Both tiers agree.

  $ cat > shapes.c <<'C'
  > #include <stdint.h>
  > 
  > typedef struct { float x, y; } Vec2;
  > typedef struct { uint8_t r, g, b, a; } Color;
  > typedef struct { Vec2 at; float radius; Color color; int id; } Dot;
  > 
  > Vec2 vec_add(Vec2 a, Vec2 b) { return (Vec2){a.x + b.x, a.y + b.y}; }
  > Color fade(Color c, float alpha) { c.a = (uint8_t)(c.a * alpha); return c; }
  > Dot grow(Dot d, float by) { d.radius *= by; d.at.x += 1; d.id++; return d; }
  > double area(Dot d) { return 3.0 * d.radius * d.radius; }
  > C
  $ ${CC:-cc} -c shapes.c -o shapes.o && ar rcs libshapes.a shapes.o
  $ ${CC:-cc} -shared -fPIC shapes.c -o shared/libshapes.so
  $ cat > structs.mori <<'MORI'
  > extern "C" from "shapes" {
  >   type Vec2 = { x: CFloat, y: CFloat }
  >   type Color = { r: UInt8, g: UInt8, b: UInt8, a: UInt8 } derive(Eq, Show)
  >   type Dot = { at: Vec2, radius: CFloat, color: Color, id: CInt }
  >   fn vec_add(a: Vec2, b: Vec2) -> Vec2
  >   fn fade(c: Color, alpha: CFloat) -> Color
  >   fn grow(d: Dot, by: CFloat) -> Dot
  >   fn area(d: Dot) -> Float
  > }
  > 
  > fn v(_ x: Float, _ y: Float) -> Vec2 {
  >   Vec2 { x: CFloat.from(x), y: CFloat.from(y) }
  > }
  > 
  > let sum = unsafe { vec_add(v(1.5, 2.0), b: v(0.25, -4.0)) }
  > print("#{sum.x.to_float()} #{sum.y.to_float()}")
  > let red = Color { r: 230, g: 41, b: 55, a: 255 }
  > let faded = unsafe { fade(red, alpha: CFloat.from(0.5)) }
  > print("#{faded} #{faded == red} #{{ ..faded, a: 255 } == red}")
  > let dot = Dot { at: v(3.0, 4.0), radius: CFloat.from(2.0), color: red, id: CInt.from(7) }
  > let bigger = unsafe { grow(dot, by: CFloat.from(1.5)) }
  > print("#{bigger.at.x.to_float()} #{bigger.radius.to_float()} #{bigger.color} #{bigger.id.to_int()}")
  > print("#{unsafe { area(bigger) }} #{dot.radius.to_float()}")
  > MORI
  $ CFLAGS="-L. $CFLAGS" mori build --check-leaks structs.mori && ./structs
  1.75 -2.0
  Color { r: 230, g: 41, b: 55, a: 127 } false true
  4.0 3.0 Color { r: 230, g: 41, b: 55, a: 255 } 8
  27.0 2.0
  $ CFLAGS=-Lshared mori run structs.mori
  1.75 -2.0
  Color { r: 230, g: 41, b: 55, a: 127 } false true
  4.0 3.0 Color { r: 230, g: 41, b: 55, a: 255 } 8
  27.0 2.0
  $ mori build --emit-c structs.mori | sed -n '/`Color`/,/^}/p' | sed 's/mori_s[0-9]*/mori_sN/g'
  /* `Color` (D0118). */
  typedef struct {
    uint8_t f0; /* r */
    uint8_t f1; /* g */
    uint8_t f2; /* b */
    uint8_t f3; /* a */
  } mori_sN;

A C struct's `s.ptr()` gives C a pointer to a copy of it, which lives as long as the pointer
does, for a function that takes `const S *` (D0118). `p.read()` copies what a pointer points
to into Mori, inside `unsafe`, and crashes on a null pointer, which `p.is_null()` tests for.
Both tiers agree; `mori run` frees its copies as the collector finds them unused.

  $ cat > ptrs.c <<'C'
  > #include <stddef.h>
  > #include <stdint.h>
  > 
  > typedef struct { float x, y; } Vec2;
  > typedef struct { uint8_t r, g, b, a; } Color;
  > typedef struct { Vec2 at; float radius; Color color; int id; } Dot;
  > 
  > static Dot last = {{1.5f, 2.5f}, 3.0f, {1, 2, 3, 4}, 42};
  > static int counter = 7;
  > 
  > float dot_radius(const Dot *d) { return d->radius; }
  > int dot_id(const Dot *d) { return d->id + 1; }
  > const Dot *last_dot(void) { return &last; }
  > const Dot *no_dot(void) { return NULL; }
  > int *count_ptr(void) { return &counter; }
  > C
  $ ${CC:-cc} -c ptrs.c -o ptrs.o && ar rcs libptrs.a ptrs.o
  $ ${CC:-cc} -shared -fPIC ptrs.c -o shared/libptrs.so
  $ cat > ptrs.mori <<'MORI'
  > extern "C" from "ptrs" {
  >   type Vec2 = { x: CFloat, y: CFloat }
  >   type Color = { r: UInt8, g: UInt8, b: UInt8, a: UInt8 } derive(Eq, Show)
  >   type Dot = { at: Vec2, radius: CFloat, color: Color, id: CInt }
  >   fn dot_radius(d: Ptr[Dot]) -> CFloat
  >   fn dot_id(d: Ptr[Dot]) -> CInt
  >   fn last_dot() -> Ptr[Dot]
  >   fn no_dot() -> Ptr[Dot]
  >   fn count_ptr() -> Ptr[CInt]
  > }
  > 
  > let dot = Dot {
  >   at: Vec2 { x: CFloat.from(0.5), y: CFloat.from(1.0) },
  >   radius: CFloat.from(9.25),
  >   color: Color { r: 9, g: 8, b: 7, a: 6 },
  >   id: CInt.from(99),
  > }
  > let p = dot.ptr()
  > print("#{p.is_null()} #{unsafe { dot_radius(p) }.to_float()} #{unsafe { dot_id(p) }.to_int()}")
  > let back = unsafe { p.read() }
  > print("#{back.color} #{back.id.to_int()} #{back.at.y.to_float()}")
  > let last = unsafe { last_dot().read() }
  > print("#{last.color} #{last.id.to_int()} #{last.at.x.to_float()} #{last.radius.to_float()}")
  > print("#{unsafe { count_ptr().read() }.to_int()}")
  > let copy = Dot.ptr
  > print("#{unsafe { dot_id(copy(dot)) }.to_int()}")
  > let null = unsafe { no_dot() }
  > print("#{null.is_null()}")
  > print("#{unsafe { null.read() }.id.to_int()}")
  > MORI
  $ CFLAGS="-L. $CFLAGS" mori build --check-leaks ptrs.mori && ./ptrs
  false 9.25 100
  Color { r: 9, g: 8, b: 7, a: 6 } 99 1.0
  Color { r: 1, g: 2, b: 3, a: 4 } 42 1.5 3.0
  7
  100
  true
  crash: read through a null pointer
    at ptrs.mori:29:19
  [101]
  $ CFLAGS=-Lshared mori run ptrs.mori
  false 9.25 100
  Color { r: 9, g: 8, b: 7, a: 6 } 99 1.0
  Color { r: 1, g: 2, b: 3, a: 4 } 42 1.5 3.0
  7
  100
  true
  crash: read through a null pointer
    at ptrs.mori:29:19
  [101]
