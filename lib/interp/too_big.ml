(* Values larger than the machine can hold. In a browser OCaml's lengths have 31 bits (D0142), so
   a text or a list that keeps growing reaches them long before the memory is full. The library then
   raises an error that blames its argument, and the program that made the value must crash instead,
   as it does where a length is refused before anything is built (Prim.allocation_count). *)

(* Elsewhere lengths have 63 bits. The same errors are only ever bugs there, and must not pass for
   a program's crash. *)
let short_lengths = Sys.int_size < 63

(** Whether [e] says that a value does not fit. *)
let says e =
  match e with
  | Out_of_memory -> true
  | Invalid_argument blamed ->
      short_lengths
      && List.mem blamed
           [
             "Bytes.create";
             "Bytes.extend";
             "Bytes.concat";
             "String.concat";
             "Array.make";
             "Array.concat";
           ]
  | Failure why -> short_lengths && why = "Buffer.add: cannot grow buffer"
  | _ -> false

(** Runs [f], which builds a value for the code at [at], and crashes there if it does not fit. For
    the operators, which do not say where they are called (Rt.building). *)
let crash_at at f = try f () with e when says e -> Value.crash at "out of memory"
