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
    // Mori can pass, found in the C library `demo`, and the structs they use.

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
    // Mori can pass, found in the C library `demo`, and the structs they use.

    extern "C" from "demo" {
      /// `int demo_ok(void)`
      fn demo_ok() -> CInt
    }

    // Not written, and why:
    // - `twice`: the header defines it, so no library has it
    // - `demo_handler`: it returns a function pointer, which Mori cannot call
    // - `demo_on`: its parameter `f` is a function pointer, which C may keep; declare it with a function type by hand if C calls it only during the call (D0121)
    // - `demo_open`: it returns a pointer to the struct `handle`, which the header does not define
    // - `demo_after`: its symbol is `demo_after64`, not its name
    // - a declaration bindgen could not read: `int demo_bad(int x y)`
    |}]

let%expect_test "structs, and C names in Mori's snake case" =
  bindgen
    {|# 1 "demo.h"
typedef struct Vector2 { float x; float y; } Vector2;
typedef struct { Vector2 at; unsigned char tint; struct node *next; } Sprite;
struct node { int value; struct node *next; };
typedef struct { int cells[4]; } Grid;
typedef struct { int flag : 1; } Flags;
typedef union { int i; float f; } Either;
typedef struct { Either e; } Holder;
typedef struct opaque opaque;
typedef struct { opaque *o; } WithOpaque;
Vector2 Vector2Add(Vector2 a, Vector2 b);
void DrawSprite(const Sprite *s);
int CountNodes(const struct node *n);
void ClearGrid(Grid g);
int ReadFlags(Flags f);
int HoldIt(Holder h);
int UseOpaque(WithOpaque w);
void MoveSprite(Sprite *s);
int type(int x);
int GetFPS(void);
int get_fps(void);
float GetFrameTime(void);
|};
  [%expect
    {|
    // Written by `mori bindgen` from demo.h (D0106): the functions it declares whose C types
    // Mori can pass, found in the C library `demo`, and the structs they use.

    extern "C" from "demo" {
      /// `struct Vector2 { float x; float y; }`
      type Vector2 = { x: CFloat, y: CFloat }

      /// `struct node { int value; struct node *next; }`
      type Node = { value: CInt, next: Ptr[Node] }

      /// `struct { Vector2 at; unsigned char tint; struct node *next; }`
      type Sprite = { at: Vector2, tint: UInt8, next: Ptr[Node] }

      /// `Vector2 Vector2Add(Vector2 a, Vector2 b)`
      fn vector2_add(a: Vector2, b: Vector2) -> Vector2 = "Vector2Add"

      /// `void DrawSprite(const Sprite *s)`
      fn draw_sprite(s: Ptr[Sprite]) = "DrawSprite"

      /// `int CountNodes(const struct node *n)`
      fn count_nodes(n: Ptr[Node]) -> CInt = "CountNodes"

      /// `int type(int x)`
      fn type_(x: CInt) -> CInt = "type"

      /// `int GetFPS(void)`
      fn get_fps() -> CInt = "GetFPS"

      /// `float GetFrameTime(void)`
      fn get_frame_time() -> CFloat = "GetFrameTime"
    }

    // Not written, and why:
    // - `ClearGrid`: its parameter `g` is the struct `Grid`, whose field `cells` is an array
    // - `ReadFlags`: its parameter `f` is the struct `Flags`, whose field `flag` is a bitfield
    // - `HoldIt`: its parameter `h` is the struct `Holder`, whose field `e` is the union with no name, passed by value
    // - `UseOpaque`: its parameter `w` is the struct `WithOpaque`, whose field `o` is a pointer to the struct `opaque`, which the header does not define
    // - `MoveSprite`: its parameter `s` is a pointer C may write through; declare it `var` by hand if C writes one value there (D0120)
    // - `get_fps`: its Mori name `get_fps` is `GetFPS`'s already
    |}]

let%expect_test "a header with nothing Mori can call" =
  bindgen {|# 1 "demo.h"
struct only { int x; };
|};
  [%expect
    {|
    // Written by `mori bindgen` from demo.h (D0106): the functions it declares whose C types
    // Mori can pass, found in the C library `demo`, and the structs they use.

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
    // Mori can pass, found in C's own library, and the structs they use.

    extern "C" {
      /// `size_t strlen(const char *__s)`
      fn strlen(s: Ptr[UInt8]) -> CSize
    }
    |}]
