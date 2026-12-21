(* The C functions a program calls, loaded for `mori run` and `mori test` (D0122). The `mori`
   command compiles the thunks C_calls writes and loads them with the stub in native/, and
   gives the runtime this; the interpreter itself holds no C. *)

type t = {
  call : int -> Bytes.t -> Bytes.t -> unit;
      (** calls the thunk of the program's [n]th C function with the argument slots, eight bytes
          each in the machine's order, filling the result slots *)
  address : Value.memory -> int64;  (** where memory Mori made for C is *)
}
