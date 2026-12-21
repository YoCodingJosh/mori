`mori bindgen` writes an `extern "C"` block for the functions a header declares whose C
types Mori can pass, and lists the others after it with why (D0106). The C compiler's
preprocessor reads the header, so macros such as `DEMO_API` and the typedefs from
`stdint.h` are the ones a build sees. Only the header's own functions are written. A C name
that is not Mori's snake case becomes one, with its symbol, and `float` is `CFloat` (D0119).

  $ cat > demo.h <<'C'
  > #include <stddef.h>
  > #include <stdint.h>
  > #define DEMO_API extern __attribute__((visibility("default")))
  > 
  > typedef const uint8_t *demo_bytes;
  > typedef struct demo_state demo_state;
  > typedef int (*demo_callback)(void *context);
  > 
  > DEMO_API uint32_t demo_sum(demo_bytes data, size_t length);
  > DEMO_API int demo_is_odd(long n);
  > DEMO_API const char *demo_name(int code);
  > DEMO_API void demo_reset(void);
  > DEMO_API int demo_match(int type, int match);
  > DEMO_API int64_t demo_clamp_between_bounds(int64_t lowest, int64_t highest, int64_t value, uint32_t tolerance);
  > DEMO_API void demo_fill(uint8_t *out, size_t length);
  > DEMO_API demo_state *demo_open(const char *name);
  > DEMO_API int demo_each(demo_callback each, void *context);
  > DEMO_API int demo_log(const char *format, ...);
  > DEMO_API float demo_half(float x);
  > DEMO_API int Demo_Old(int x);
  > static inline int demo_twice(int x) { return 2 * x; }
  > C
  $ mori bindgen demo.h | tee demo.mori
  // Written by `mori bindgen` from demo.h (D0106): the functions it declares whose C types
  // Mori can pass, found in the C library `demo`, and the structs they use.
  
  extern "C" from "demo" {
    /// `uint32_t demo_sum(demo_bytes data, size_t length)`
    fn demo_sum(data: Ptr[UInt8], length: CSize) -> UInt32
  
    /// `int demo_is_odd(long n)`
    fn demo_is_odd(n: CLong) -> CInt
  
    /// `const char *demo_name(int code)`
    fn demo_name(code: CInt) -> Ptr[UInt8]
  
    /// `void demo_reset(void)`
    fn demo_reset()
  
    /// `int demo_match(int type, int match)`
    fn demo_match(type_: CInt, match_: CInt) -> CInt
  
    /// `int64_t demo_clamp_between_bounds(int64_t lowest, int64_t highest, int64_t value, uint32_t tolerance)`
    fn demo_clamp_between_bounds(
      lowest: Int64,
      highest: Int64,
      value: Int64,
      tolerance: UInt32,
    ) -> Int64
  
    /// `float demo_half(float x)`
    fn demo_half(x: CFloat) -> CFloat
  
    /// `int Demo_Old(int x)`
    fn demo_old(x: CInt) -> CInt = "Demo_Old"
  }
  
  // Not written, and why:
  // - `demo_fill`: its parameter `out` is a pointer C may write through; declare it `var` by hand if C writes one value there (D0120)
  // - `demo_open`: it returns a pointer to the struct `demo_state`, which the header does not define
  // - `demo_each`: its parameter `each` is a function pointer, which C may keep; declare it with a function type by hand if C calls it only during the call (D0121)
  // - `demo_log`: it takes a variable number of arguments
  // - `demo_twice`: the header defines it, so no library has it

The output is formatted Mori, and checks. Since a C function is private to the module that
declares it, the block goes in the module whose safe functions wrap it, as zlib-crc's does.
Here a program pastes it in and calls a library built from C.

  $ mori fmt --check demo.mori && mori check demo.mori
  $ cat > demo.c <<'C'
  > #include "demo.h"
  > uint32_t demo_sum(demo_bytes data, size_t length) {
  >   uint32_t total = 0;
  >   for (size_t i = 0; i < length; i++) total += data[i];
  >   return total;
  > }
  > int demo_is_odd(long n) { return n % 2 != 0; }
  > C
  $ ${CC:-cc} -c demo.c -o demo.o && ar rcs libdemo.a demo.o
  $ cat demo.mori - > use.mori <<'MORI'
  > 
  > let data = "hello".to_utf8()
  > let sum = unsafe { demo_sum(data.ptr(), length: CSize.from(data.length())) }
  > let odd = unsafe { demo_is_odd(CLong.from(7)) }
  > print("#{sum} #{odd.to_int()}")
  > MORI
  $ CFLAGS="-L. $CFLAGS" mori build use.mori && ./use
  532 1

`--from` names the library, as `-l` does; `c` is C's own library, which an `extern` block
without `from` means.

  $ mori bindgen demo.h --from demolib | grep '^extern'
  extern "C" from "demolib" {
  $ mori bindgen demo.h --from c | grep '^extern'
  extern "C" {

The M16 gate: on zlib's header, bindgen writes the declaration zlib-crc uses. The header is
wherever the C compiler finds it.

  $ zlib=$(printf '#include <zlib.h>\n' | ${CC:-cc} -E -x c - | sed -n 's|^# [0-9]* "\(.*/zlib\.h\)".*|\1|p' | head -1)
  $ mori bindgen "$zlib" --from z | grep -E '^extern|^  fn crc32\('
  extern "C" from "z" {
    fn crc32(crc: CULong, buf: Ptr[UInt8], len: CUInt) -> CULong

A header that is missing, a library name `-l` would not take, and a header the preprocessor
rejects each stop bindgen before it writes anything.

  $ mori bindgen missing.h
  mori bindgen: missing.h: no such file
  [1]
  $ mori bindgen demo.h --from 'z"'
  mori bindgen: `z"` is not a library's link name, as `-l` takes it: `z` links `libz`
  [1]
  $ printf '#error not this one\n' > bad.h
  $ mori bindgen bad.h 2> errors.txt
  [1]
  $ grep -q 'not this one' errors.txt && echo "the compiler's message is shown"
  the compiler's message is shown
  $ tail -1 errors.txt | sed 's/`.* -E`/`CC -E`/'
  mori bindgen: `CC -E` failed with status 1
