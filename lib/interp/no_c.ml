(* Comptime code and `Mori.eval` cannot call C (D0122): `mori run`, `mori test` and a built
   program can, but a plugin must not reach C whatever it was granted, and code that runs
   while compiling must not depend on what a machine's libraries do. So before such code
   starts, each C function it calls gets an error, at its name in its `extern` block.
   Declaring a C function the code never calls is no error. *)

open Mori_diag

let why =
  "only `mori run`, `mori test` and a built program call C: code that runs while compiling, or \
   under `Mori.eval`, cannot, so a plugin cannot reach C whatever it was granted (D0122)"

(** An error for each C function and pointer function [program] calls, saying that [who] cannot call
    it. *)
let calls ~who (program : Mori_core.Ir.program) =
  List.map
    (fun (x : Mori_core.Ir.extern_fn) ->
      Diagnostic.error Codes.run_c x.ext_span
        (Printf.sprintf "%s cannot call the C function `%s`" who x.c_name)
        ~label:"a C function" ~notes:[ why ])
    program.externs
  @ List.map
      (fun (f : Mori_core.Ir.pointer_fn) ->
        let message, label =
          match f.op with
          | Copy_struct s ->
              ( Printf.sprintf "%s cannot copy the C struct `%s` for C" who s.struct_name,
                "a C struct" )
          | Read _ -> (Printf.sprintf "%s cannot read through a pointer" who, "a read")
        in
        Diagnostic.error Codes.run_c f.op_span message ~label ~notes:[ why ])
      program.pointer_fns
