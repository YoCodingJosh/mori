(* The C functions a program calls, loaded for `mori run` and `mori test` (D0122). The `mori`
   command compiles the thunks C_calls writes and loads them with the stub in native/, and
   gives the runtime this; the interpreter itself holds no C. *)

type t = {
  call : int -> Bytes.t -> Bytes.t -> unit;
      (** calls the program's [n]th thunk, for its C functions and then its pointer functions, with
          the argument slots, eight bytes each in the machine's order, filling the result slots *)
  address : Value.memory -> int64;  (** where memory Mori made for C is *)
  adopt : int64 -> int -> Value.memory;
      (** the bytes a thunk allocated at the address, which the collector frees once nothing holds
          them *)
  serve : (int -> int -> Bytes.t -> Bytes.t) -> unit;
      (** makes C's callbacks run the function, which takes the thunk whose call C is inside, the
          parameter whose function C calls, and the argument slots, and gives the result slots
          (D0121) *)
}
