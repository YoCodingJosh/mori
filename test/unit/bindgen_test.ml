(* `mori bindgen` on preprocessed C written here, so no C compiler is needed: which
   declarations are the header's own, the extensions it drops, and what it makes of each C
   type (D0106). The cram test runs it on real headers. *)

let bindgen text =
  print_string (Mori_bindgen.Bindgen.write ~header:"demo.h" ~library:(Some "demo") text)

let%expect_test "only the header's own functions, through typedefs from anywhere" =
  bindgen
    {|# 0 "demo.h"
# 1 "/usr/include/other.h" 1 3 4
typedef unsigned long size_t;
typedef unsigned char Byte;
typedef Byte Bytef;
int other(int x);
# 2 "demo.h" 2
extern __attribute__((visibility("default"))) size_t demo_len(const Bytef *__restrict s) __attribute__((pure));
int demo_count(const unsigned int values[], int n);
|};
  [%expect
    {|
    // Written by `mori bindgen` from demo.h (D0106): the functions it declares whose C types
    // Mori can pass, found in the C library `demo`.

    extern "C" from "demo" {
      /// `size_t demo_len(const Bytef *s)`
      fn demo_len(s: Ptr[UInt8]) -> CSize

      /// `int demo_count(const unsigned int values[], int n)`
      fn demo_count(values: Ptr[CUInt], n: CInt) -> CInt
    }
    |}]

let%expect_test "what it skips, and why" =
  bindgen
    {|# 1 "demo.h"
typedef struct handle handle;
typedef int (*callback)(int);
struct point { int x; int y; };
static inline int twice(int x) { return x * 2; }
int (*demo_handler(int code))(int);
int demo_on(callback f);
handle *demo_open(void);
int demo_after(void) __asm__("" "demo_after64");
int demo_bad(int x y);
int demo_ok(void);
|};
  [%expect
    {|
    // Written by `mori bindgen` from demo.h (D0106): the functions it declares whose C types
    // Mori can pass, found in the C library `demo`.

    extern "C" from "demo" {
      /// `int demo_ok(void)`
      fn demo_ok() -> CInt
    }

    // Not written, and why:
    // - `twice`: the header defines it, so no library has it
    // - `demo_handler`: it returns a function pointer, which Mori cannot call
    // - `demo_on`: its parameter `f` is a function pointer, which C may keep; declare it with a function type by hand if C calls it only during the call (D0121)
    // - `demo_open`: it returns a pointer to the struct `handle`
    // - `demo_after`: its symbol is `demo_after64`, not its name
    // - a declaration bindgen could not read: `int demo_bad(int x y)`
    |}]

let%expect_test "a header with nothing Mori can call" =
  bindgen {|# 1 "demo.h"
struct only { int x; };
|};
  [%expect
    {|
    // Written by `mori bindgen` from demo.h (D0106): the functions it declares whose C types
    // Mori can pass, found in the C library `demo`.

    // It declares no function Mori can call.
    |}]

let%expect_test "C's own library has no `from`" =
  print_string
    (Mori_bindgen.Bindgen.write ~header:"string.h" ~library:None
       {|# 1 "string.h"
typedef unsigned long size_t;
size_t strlen(const char *__s);
|});
  [%expect
    {|
    // Written by `mori bindgen` from string.h (D0106): the functions it declares whose C types
    // Mori can pass, found in C's own library.

    extern "C" {
      /// `size_t strlen(const char *__s)`
      fn strlen(s: Ptr[UInt8]) -> CSize
    }
    |}]
