(* The interpreter cannot call C (D0054): `mori build` links the libraries a program's
   `extern` blocks name, and the binary it makes calls into them. So before code the
   interpreter would run starts, each C function it calls gets an error, at its name in its
   `extern` block. Declaring a C function the code never calls is no error. *)

open Mori_diag

(** An error for each C function [program] calls, saying that [who] cannot call it; [instead] says
    what can run it. *)
let calls ~who ?instead (program : Mori_core.Ir.program) =
  List.map
    (fun (x : Mori_core.Ir.extern_fn) ->
      Diagnostic.error Codes.run_c x.ext_span
        (Printf.sprintf "%s cannot call the C function `%s`" who x.c_name)
        ~label:"a C function"
        ~notes:
          ("the interpreter cannot call C: `mori build` links the library, and the binary it makes \
            calls it (D0054)" :: Option.to_list instead))
    program.externs
