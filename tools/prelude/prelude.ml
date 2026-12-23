(* Prepare only the compiler's implicit imports. The generated reader takes
   no input: its data is a literal built with the very same compiler types.
   Every check needs its own mutable resolution and type tables. *)
let () =
  let env = Mori_types.Checker.prelude () in
  (* Force the line tables so the snapshot holds data only, no closures. *)
  List.iter
    (fun (m : Mori_resolve.Program.module_) -> ignore (Lazy.force m.src.line_starts))
    env.prog.order;
  Printf.printf "let fresh () : Mori_types.Env.t = Marshal.from_string %S 0\n"
    (Marshal.to_string env [])
