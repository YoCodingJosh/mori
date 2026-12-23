(* What the compiler makes of a checked program: its Core, its Nir and its C, as
   `mori dump core`, `mori dump native` and `mori build --emit-c` print them. *)

(* The files of the standard library, and the derive copies made from them: code the program
   did not write, so E0108 points at where the program reached it instead (D0094). *)
let library_files (r : Mori_resolve.Resolver.result) =
  let ids = Hashtbl.create 16 in
  Hashtbl.iter
    (fun _ (m : Mori_resolve.Program.module_) -> if m.std then Hashtbl.replace ids m.src.id ())
    r.program.modules;
  Hashtbl.iter
    (fun id (c : Mori_resolve.Program.copy) ->
      if Hashtbl.mem ids c.origin.id then Hashtbl.replace ids id ())
    r.program.copies;
  ids

(* How the native backend names a span, and whether the program wrote it: not in the standard
   library, and not an empty one that lowering made for code it derived. *)
let native backend ~path program (r : Mori_resolve.Resolver.result) =
  let library = library_files r in
  let written (at : Mori_diag.Span.t) =
    Mori_diag.Span.length at > 0 && not (Hashtbl.mem library at.file)
  in
  backend ~position:(Running.position r.sources) ~written ~file:(Filename.basename path) program

let core ~path program =
  let here = Filename.remove_extension (Filename.basename path) in
  Mori_core.Core_dump.program ~here program

(** The program's Nir, or why it cannot be compiled (E0108), as the two below give too. *)
let nir ~path program r =
  native
    (fun ~position ~written ~file:_ p -> Mori_native.Native.dump ~position ~written p)
    ~path program r

let c ~release ~path program r = native (Mori_native.Native.compile ~release) ~path program r

(** A line for each loop that could be batched (D0141). *)
let loops ~release ~path program r =
  native (Mori_native.Native.explain_loops ~release) ~path program r
