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
  $ mkdir shared && case $(uname) in Darwin) ext=dylib;; *) ext=so;; esac
  $ share() { ${CC:-cc} -shared -fPIC $1.c -o shared/lib$1.$ext; }
  $ share demo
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
    = note: it compiles a thunk for each C function with `$CC` and `$CFLAGS`, and loads them with the libraries they come from, which must be shared, as `libz.so` is
  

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
  $ share shapes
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
  $ share ptrs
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

A C function's `var` parameter is memory C writes, and the argument's place takes what it
wrote when C returns (D0120): a C value or struct through a pointer, and a buffer's bytes,
which `Bytes.zeroed` makes. Places are stored left to right, so two fields of one record
both keep what C wrote, and a `blocking fn` may take them too. A copy of the buffer kept
before the call does not change. A built program lets C write a buffer in place when
nothing else holds it, so `same` sees one address each time round the loop. Both tiers
agree, but for that address: `mori run` gives C a copy.

  $ cat > fill.c <<'C'
  > #include <stddef.h>
  > #include <stdint.h>
  > #include <string.h>
  > 
  > typedef struct { int x, y; } Pt;
  > static uintptr_t last;
  > 
  > size_t fill(unsigned char *buf, size_t n) {
  >   const char *s = "hello world";
  >   size_t k = strlen(s) < n ? strlen(s) : n;
  >   memcpy(buf, s, k);
  >   return k;
  > }
  > void swap(int *a, int *b) { int t = *a; *a = *b; *b = t; }
  > void move_pt(Pt *p, int by) { p->x += by; p->y -= by; }
  > void bump(int *n) { (*n)++; }
  > double halve(double *d) { *d /= 2; return *d * 10; }
  > size_t slow_fill(unsigned char *buf, size_t n, int *calls) {
  >   (*calls)++;
  >   memset(buf, 'z', n);
  >   return n;
  > }
  > int same(unsigned char *buf) {
  >   int s = (uintptr_t)buf == last;
  >   last = (uintptr_t)buf;
  >   buf[0]++;
  >   return s;
  > }
  > C
  $ ${CC:-cc} -c fill.c -o fill.o && ar rcs libfill.a fill.o
  $ share fill
  $ cat > var.mori <<'MORI'
  > extern "C" from "fill" {
  >   type Pt = { x: CInt, y: CInt }
  >   fn fill(var buf: Bytes, n: CSize) -> CSize
  >   fn swap(var a: CInt, var b: CInt)
  >   fn move_pt(var p: Pt, by: CInt)
  >   fn bump(var n: CInt)
  >   fn halve(var d: Float) -> Float
  >   blocking fn slow_fill(var buf: Bytes, n: CSize, var calls: CInt) -> CSize
  >   fn same(var buf: Bytes) -> CInt
  > }
  > 
  > var buf = Bytes.zeroed(8)
  > let kept = buf
  > let n = unsafe { fill(buf, n: CSize.from(buf.length())) }
  > print("#{buf.take(n.to_int()).to_list()} #{kept.to_list()}")
  > var a = CInt.from(1)
  > var b = CInt.from(2)
  > unsafe { swap(a, b: b) }
  > print("#{a.to_int()} #{b.to_int()}")
  > var pt = Pt { x: CInt.from(10), y: CInt.from(20) }
  > unsafe { move_pt(pt, by: CInt.from(3)) }
  > unsafe { swap(pt.x, b: pt.y) }
  > print("#{pt.x.to_int()} #{pt.y.to_int()}")
  > var counts = [CInt.from(0), CInt.from(5)]
  > unsafe { bump(counts[1]) }
  > print("#{counts.map { it.to_int() }}")
  > var d = 9.0
  > let r = unsafe { halve(d) }
  > print("#{d} #{r}")
  > var big = Bytes.zeroed(3)
  > var calls = CInt.from(0)
  > let m = unsafe { slow_fill(big, n: CSize.from(3), calls: calls) }
  > print("#{big.to_list()} #{m.to_int()} #{calls.to_int()}")
  > var scratch = Bytes.zeroed(64)
  > unsafe { same(scratch) }
  > var hits = 0
  > for _ in 0..<5 {
  >   hits = hits + unsafe { same(scratch) }.to_int()
  > }
  > print("#{hits} #{scratch.to_list().get(0)}")
  > // The loop must keep reading the original bytes when C writes to the variable.
  > var data = "abc".to_utf8()
  > var seen: List[UInt8] = []
  > for byte in data.to_list() {
  >   seen.append(byte)
  >   unsafe { fill(data, n: CSize.from(3)) }
  > }
  > print("#{seen} #{data.to_list()}")
  > MORI
  $ CFLAGS="-L. $CFLAGS" mori build --check-leaks var.mori && ./var
  [104, 101, 108, 108, 111, 32, 119, 111] [0, 0, 0, 0, 0, 0, 0, 0]
  2 1
  17 13
  [0, 6]
  4.5 45.0
  [122, 122, 122] 3 1
  5 Some(6)
  [97, 98, 99] [104, 101, 108]
  $ CFLAGS=-Lshared mori run var.mori
  [104, 101, 108, 108, 111, 32, 119, 111] [0, 0, 0, 0, 0, 0, 0, 0]
  2 1
  17 13
  [0, 6]
  4.5 45.0
  [122, 122, 122] 3 1
  0 Some(6)
  [97, 98, 99] [104, 101, 108]

A C function's parameter may be a Mori function, closures included, which C calls back
through a pointer during the call (D0121). C may call it as often as it likes, from inside
other calls too: `visit` inside a callback of `visit` gets callbacks of its own. A callback
takes and gives structs, and `qsort` sorts a `var` buffer with a comparator that reads
through pointers. A callback runs without yielding, so a long one keeps the process even with
an actor ready.

  $ cat > calls.c <<'C'
  > #include <stdio.h>
  > #include <stdlib.h>
  > 
  > typedef struct { int x, y; } Pt;
  > static int (*kept)(int);
  > 
  > int visit(int count, int (*each)(int)) {
  >   int sum = 0;
  >   for (int i = 0; i < count; i++) {
  >     int r = each(i);
  >     printf("C got %d\n", r);
  >     fflush(stdout);
  >     sum += r;
  >   }
  >   return sum;
  > }
  > double walk(Pt (*step)(Pt, double), int n) {
  >   Pt p = {0, 0};
  >   for (int i = 0; i < n; i++) p = step(p, 0.5);
  >   return p.x + p.y;
  > }
  > void tell(void (*say)(int, int)) { say(1, 2); say(3, 4); }
  > void sort_ints(void *xs, size_t n, int (*cmp)(const void *, const void *)) {
  >   qsort(xs, n, sizeof(int), cmp);
  > }
  > int keep(int (*f)(int)) { kept = f; return f(1); }
  > int call_kept(void) { return kept(2); }
  > C
  $ ${CC:-cc} -c calls.c -o calls.o && ar rcs libcalls.a calls.o
  $ share calls
  $ cat > calls.mori <<'MORI'
  > extern "C" from "calls" {
  >   type Pt = { x: CInt, y: CInt }
  >   fn visit(count: CInt, each: (CInt) -> CInt) -> CInt
  >   fn walk(step: (Pt, Float) -> Pt, n: CInt) -> Float
  >   fn tell(say: (CInt, CInt) -> ())
  >   fn sort_ints(var xs: Bytes, n: CSize, cmp: (Ptr[CInt], Ptr[CInt]) -> CInt)
  > }
  > 
  > actor Echo {
  >   on hi() -> String { "hi from the actor" }
  > }
  > 
  > fn spin(_ i: CInt) -> CInt {
  >   var n = 0
  >   for k in 0..<200_000 {
  >     n = n + k % 3
  >   }
  >   CInt.from(i.to_int() + n % 7)
  > }
  > 
  > fn order(_ a: Ptr[CInt], _ b: Ptr[CInt]) -> CInt {
  >   let x = unsafe { a.read() }.to_int()
  >   let y = unsafe { b.read() }.to_int()
  >   CInt.from(if x < y { -1 } else if x > y { 1 } else { 0 })
  > }
  > 
  > let base = 10
  > let total = unsafe { visit(CInt.from(3), each: { CInt.from(it.to_int() * base) }) }
  > print("#{total.to_int()}")
  > let nested = unsafe {
  >   visit(CInt.from(3), each: { i -> visit(i, each: { CInt.from(it.to_int() + 100) }) })
  > }
  > print("#{nested.to_int()}")
  > let walked = unsafe {
  >   walk({ p, by -> Pt { x: CInt.from(p.x.to_int() + 1), y: CInt.from(p.y.to_int() + 2) } },
  >     n: CInt.from(3))
  > }
  > print("#{walked}")
  > unsafe { tell { a, b -> print("#{a.to_int()} and #{b.to_int()}") } }
  > var xs = Bytes.from_hex("05000000030000000900000001000000") ?? Bytes.zeroed(0)
  > unsafe { sort_ints(xs, n: CSize.from(4), cmp: order) }
  > print(xs.to_hex())
  > let echo = spawn Echo()
  > let pending = async echo.hi()
  > print("#{unsafe { visit(CInt.from(2), each: spin) }.to_int()}")
  > print(pending.await())
  > MORI
  $ CFLAGS="-L. $CFLAGS" mori build --check-leaks calls.mori && ./calls
  C got 0
  C got 10
  C got 20
  30
  C got 0
  C got 100
  C got 100
  C got 100
  C got 101
  C got 201
  301
  9.0
  1 and 2
  3 and 4
  01000000030000000500000009000000
  C got 2
  C got 3
  5
  hi from the actor
  $ CFLAGS=-Lshared mori run calls.mori
  C got 0
  C got 10
  C got 20
  30
  C got 0
  C got 100
  C got 100
  C got 100
  C got 101
  C got 201
  301
  9.0
  1 and 2
  3 and 4
  01000000030000000500000009000000
  C got 2
  C got 3
  5
  hi from the actor

A crash in a callback gives C a zeroed result, and each callback of the call after it the
same without running Mori, so C runs to its end; then the process crashes, with the trace it
had. A crash in a callback inside another call's callback gives the outer call a zeroed result
too, and an actor's crash ends only its life. A callback cannot wait, which would leave C's
frames on the stack: a sleep or a call to an actor crashes. C calling a function after the
call that passed it returned stops the program.

  $ cat > bad.mori <<'MORI'
  > extern "C" from "calls" {
  >   fn visit(count: CInt, each: (CInt) -> CInt) -> CInt
  >   fn keep(f: (CInt) -> CInt) -> CInt
  >   fn call_kept() -> CInt
  > }
  > 
  > actor Counter {
  >   state n: Int = 0
  >   on bump() -> Int {
  >     n = n + 1
  >     n
  >   }
  > }
  > 
  > actor Summer {
  >   on sum(_ n: Int) -> Int {
  >     unsafe {
  >       visit(CInt.from(n), each: { i -> visit(i, each: { CInt.from(100 / (it.to_int() - 1)) }) })
  >     }.to_int()
  >   }
  > }
  > 
  > fn check(_ i: CInt) -> CInt {
  >   panic("bad #{i.to_int()}") if i.to_int() == 1
  >   CInt.from(i.to_int() + 100)
  > }
  > 
  > let which = env.args.get(0) ?? ""
  > if which == "crash" {
  >   print("not here #{unsafe { visit(CInt.from(3), each: check) }.to_int()}")
  > } else if which == "sleep" {
  >   unsafe {
  >     visit(CInt.from(2), each: { i ->
  >       env.clock.sleep(for: 1ms)
  >       i
  >     })
  >   }
  > } else if which == "actor" {
  >   let s = spawn Summer()
  >   print("#{try s.sum(2)}")
  >   print("#{try s.sum(3)}")
  > } else if which == "call" {
  >   let c = spawn Counter()
  >   unsafe { visit(CInt.from(2), each: { CInt.from(c.bump()) }) }
  > } else {
  >   print("#{unsafe { keep { it } }.to_int()}")
  >   print("#{unsafe { call_kept() }.to_int()}")
  > }
  > MORI
  $ CFLAGS="-L. $CFLAGS" mori build bad.mori
  $ for w in crash actor sleep call late; do ./bad $w; echo "[$?]"; done
  C got 100
  C got 0
  C got 0
  crash: bad 1
    at bad.mori:24:3 in check(_:)
    at bad.mori:30:30
  [101]
  C got 0
  C got -100
  C got -100
  Ok(-100)
  C got 0
  C got -100
  C got -100
  C got -100
  C got 0
  C got 0
  crash in Summer#1 handling sum(_:): division by zero
    at bad.mori:18:67 in a block
    at bad.mori:18:40 in a block
    at bad.mori:18:7 in Summer.sum(_:)
  Err(crashed: division by zero)
  [0]
  C got 0
  C got 0
  crash: a callback from C cannot wait
    at bad.mori:34:7 in a block
    at bad.mori:33:5
  [101]
  C got 0
  C got 0
  crash: a callback from C cannot wait
    at bad.mori:44:50 in a block
    at bad.mori:44:12
  [101]
  1
  crash: C called a Mori function after the call that passed it returned, or from a thread of its own
  [101]
  $ for w in crash actor sleep call late; do CFLAGS=-Lshared mori run bad.mori $w; echo "[$?]"; done
  C got 100
  C got 0
  C got 0
  crash: bad 1
    at bad.mori:24:3 in check(_:)
    at bad.mori:30:30
  [101]
  C got 0
  C got -100
  C got -100
  Ok(-100)
  C got 0
  C got -100
  C got -100
  C got -100
  C got 0
  C got 0
  crash in Summer#1 handling sum(_:): division by zero
    at bad.mori:18:67 in a block
    at bad.mori:18:40 in a block
    at bad.mori:18:7 in Summer.sum(_:)
  Err(crashed: division by zero)
  [0]
  C got 0
  C got 0
  crash: a callback from C cannot wait
    at bad.mori:34:7 in a block
    at bad.mori:33:5
  [101]
  C got 0
  C got 0
  crash: a callback from C cannot wait
    at bad.mori:44:50 in a block
    at bad.mori:44:12
  [101]
  1
  crash: C called a Mori function after the call that passed it returned, or from a thread of its own
  [101]

The M19 gate in one C library: `fly` takes a struct and returns one, calls back a Mori
closure for the force on each step, and fills a `var` buffer with the trail. C gets the
start by value, so Mori's copy stays where it was. Both tiers agree.

  $ cat > orbit.c <<'C'
  > #include <stddef.h>
  > #include <stdint.h>
  > 
  > typedef struct { float x, y; } Vec2;
  > typedef struct { Vec2 at, vel; } Body;
  > 
  > /* Moves the body `steps` times, pushed each time by what `force` gives, and writes the
  >    whole part of each x into `trail`, as far as `room` goes. */
  > Body fly(Body b, int steps, Vec2 (*force)(Body, int), uint8_t *trail, size_t room) {
  >   for (int i = 0; i < steps; i++) {
  >     Vec2 push = force(b, i);
  >     b.vel.x += push.x;
  >     b.vel.y += push.y;
  >     b.at.x += b.vel.x;
  >     b.at.y += b.vel.y;
  >     if ((size_t)i < room) trail[i] = (uint8_t)b.at.x;
  >   }
  >   return b;
  > }
  > C
  $ ${CC:-cc} -c orbit.c -o orbit.o && ar rcs liborbit.a orbit.o
  $ share orbit
  $ cat > orbit.mori <<'MORI'
  > extern "C" from "orbit" {
  >   type Vec2 = { x: CFloat, y: CFloat }
  >   type Body = { at: Vec2, vel: Vec2 }
  >   fn fly(b: Body, steps: CInt, force: (Body, CInt) -> Vec2, var trail: Bytes, room: CSize) -> Body
  > }
  > 
  > fn v(_ x: Float, _ y: Float) -> Vec2 {
  >   Vec2 { x: CFloat.from(x), y: CFloat.from(y) }
  > }
  > 
  > fn show(_ p: Vec2) -> String {
  >   "(#{p.x.to_float()}, #{p.y.to_float()})"
  > }
  > 
  > let wind = 0.5
  > let start = Body { at: v(0.0, 10.0), vel: v(1.0, 0.0) }
  > var trail = Bytes.zeroed(8)
  > let end = unsafe {
  >   fly(
  >     start,
  >     steps: CInt.from(6),
  >     force: { body, step -> v(wind, if body.at.y.to_float() > 0.0 { -1.0 } else { step.to_int().to_float() }) },
  >     trail: trail,
  >     room: CSize.from(trail.length()),
  >   )
  > }
  > print("at #{show(end.at)}, moving #{show(end.vel)}, from #{show(start.at)}")
  > print("trail #{trail.to_list()}")
  > MORI
  $ CFLAGS="-L. $CFLAGS" mori build --check-leaks orbit.mori && ./orbit
  at (16.5, 5.0), moving (4.0, 5.0), from (0.0, 10.0)
  trail [1, 3, 6, 9, 12, 16, 0, 0]
  $ CFLAGS=-Lshared mori run orbit.mori
  at (16.5, 5.0), moving (4.0, 5.0), from (0.0, 10.0)
  trail [1, 3, 6, 9, 12, 16, 0, 0]
