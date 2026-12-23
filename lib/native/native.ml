(* `mori build`'s compiler: a Core program to C, through Nir (Lower), blocks given to a list's
   methods made loops (Walk), fields read back from what was just made (Forward), how each variable holds
   its value (Rep), small rewrites (Simplify), the parameters each function only borrows
   (Params), reference counting (Rc), elements changed in place (Vacate), borrowed reads (Borrow), memory reuse (Reuse) and C
   (Emit). The C links against the runtime in runtime/ (D0093 to D0096, D0128, D0132). *)

let counted nir =
  Walk.program nir |> Forward.program |> Rep.program |> Simplify.program |> Params.program
  |> Rc.program |> Vacate.program |> Borrow.program |> Reuse.program

let emit ?release ~position ~written ~file program =
  match Lower.program ?release ~position ~written program with
  | Error diagnostics -> Error diagnostics
  | Ok nir -> Ok (Emit.program ~file (counted nir))

(** The C for [program], whose source is [file], or why it cannot be compiled yet (E0108).
    [position] writes a span as a crash shows it, [file.mori:3:5], and [written] says whether a span
    is in the program's own text, where a diagnostic can point. With [release], each `dbg` gives its
    value and writes nothing (D0105). *)
let compile ?release ~position ~written ~file program =
  Result.map fst (emit ?release ~position ~written ~file program)

(** A line for each loop in [program] that adds up Float searches, or seems meant to: whether they
    are batched, and if not, why (D0141). It is what Emit did, so it cannot say otherwise. *)
let explain_loops ?release ~position ~written ~file program =
  let line (f : Float_search.finding) =
    let what =
      match f.outcome with
      | Ok _ -> Printf.sprintf "batched: `%s` runs %d at a time" f.callee Emit.search_lanes
      | Error why -> "not batched: " ^ why
    in
    Printf.sprintf "%s: %s\n" f.at what
  in
  Result.map
    (fun (_, found) ->
      (* A loop Bounds writes twice is found twice. *)
      let seen = Hashtbl.create 8 in
      let fresh l =
        (not (Hashtbl.mem seen l))
        &&
        (Hashtbl.replace seen l ();
         true)
      in
      match List.filter fresh (List.map line found) with
      | [] -> "no loop adds up Float searches\n"
      | lines -> String.concat "" lines)
    (emit ?release ~position ~written ~file program)

(** The program's Nir once its reference counting is explicit, for `mori dump native`. *)
let dump ~position ~written program =
  match Lower.program ~position ~written program with
  | Error diagnostics -> Error diagnostics
  | Ok nir -> Ok (Nir.program_text (counted nir))
