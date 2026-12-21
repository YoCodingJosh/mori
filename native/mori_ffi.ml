(* Loading and calling the thunks `mori run` compiles for a program's C functions (D0122). A
   thunk takes its arguments as 64-bit slots and writes its result to others, so one OCaml
   signature calls every C function, and the C compiler that built the thunk handles the
   platform's calling convention. *)

type memory = (char, Bigarray.int8_unsigned_elt, Bigarray.c_layout) Bigarray.Array1.t

external open_library : string -> (nativeint, string) result = "mori_ffi_open"
(** Loads the shared library at the path, with every symbol bound now, or gives the loader's
    message. *)

external symbol : nativeint -> string -> nativeint = "mori_ffi_symbol"
(** The address of the named symbol in a loaded library, or 0. *)

external call : nativeint -> Bytes.t -> Bytes.t -> unit = "mori_ffi_call"
(** Calls the thunk at the address with the argument slots, eight bytes each in the machine's order,
    and fills the result slots. *)

external adopt : int64 -> int -> memory = "mori_ffi_adopt"
(** The [size] bytes a thunk allocated with malloc at the address, which the collector frees once
    nothing holds them. *)

external address : memory -> int64 = "mori_ffi_address"
(** Where [memory]'s bytes are: outside OCaml's heap, so the collector never moves them. *)

external connect : nativeint -> unit = "mori_ffi_connect"
(** Gives the thunks' library, through its function at the address, what C's callbacks call, which
    runs the function [serve] registered (D0121). *)

(** Makes C's callbacks run [f], which takes the thunk whose call C is inside, the parameter whose
    function C calls, and the argument slots, and gives the result slots. *)
let serve (f : int -> int -> Bytes.t -> Bytes.t) = Callback.register "mori_ffi_callback" f
