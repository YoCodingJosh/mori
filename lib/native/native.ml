(* `mori build`'s compiler: a Core program to C, through Nir (Lower), blocks given to a list's
   methods made loops (Walk), fields read back from what was just made (Forward), how each variable holds
   its value (Rep), small rewrites (Simplify), the parameters each function only borrows
   (Params), reference counting (Rc), elements changed in place (Vacate), borrowed reads (Borrow), memory reuse (Reuse) and C
   (Emit). The C links against the runtime in runtime/ (D0093 to D0096, D0128, D0132). *)

let counted nir =
  Walk.program nir |> Forward.program |> Rep.program |> Simplify.program |> Params.program
  |> Rc.program |> Vacate.program |> Borrow.program |> Reuse.program

(** The C for [program], whose source is [file], or why it cannot be compiled yet (E0108).
    [position] writes a span as a crash shows it, [file.mori:3:5], and [written] says whether a span
    is in the program's own text, where a diagnostic can point. With [release], each `dbg` gives its
    value and writes nothing (D0105). *)
let compile ?release ~position ~written ~file program =
  match Lower.program ?release ~position ~written program with
  | Error diagnostics -> Error diagnostics
  | Ok nir -> Ok (Emit.program ~file (counted nir))

(** The program's Nir once its reference counting is explicit, for `mori dump native`. *)
let dump ~position ~written program =
  match Lower.program ~position ~written program with
  | Error diagnostics -> Error diagnostics
  | Ok nir -> Ok (Nir.program_text (counted nir))
