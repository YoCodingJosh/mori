(* `mori build FILE` checks a program, lowers it to Core, compiles that to C (Mori_native)
   and has the system's C compiler make a binary of it. The runtime's C travels inside
   `mori` (Runtime_files), so building needs nothing but a C compiler: `$CC`, or `cc`, with
   `$CFLAGS` added after Mori's own flags. A program using something the backend cannot
   compile yet gets E0108 before any C is written (D0094). *)

type options = {
  output : string option;  (** the binary's path; the source's name without `.mori` by default *)
  emit_c : bool;  (** print the C instead of compiling it *)
  dump : bool;  (** print the Nir instead, for golden tests *)
  check_leaks : bool;  (** make a binary that fails if any block outlives the program *)
  release : bool;
      (** make a binary to ship: no `dbg`, and no unused runtime code or symbol table (D0105) *)
  explain_loops : bool;  (** print which loops are batched, and why not, instead (D0141) *)
  cpu : string option;  (** the processor to build for, as the C compiler names it (D0140) *)
}

open C_compiler

(* Whether the target of [cc], the compiler's command, names [part], as in
   `x86_64-linux-gnu`. *)
let targets ~dir cc =
  let machine = Filename.concat dir "machine.txt" in
  let target =
    match
      Sys.command
        (Filename.quote_command (List.hd cc) ~stdout:machine ~stderr:Filename.null
           (List.tl cc @ [ "-dumpmachine" ]))
    with
    | 0 -> In_channel.with_open_bin machine In_channel.input_all
    | _ -> ""
  in
  fun part ->
    let n = String.length part in
    let rec at i = i + n <= String.length target && (String.sub target i n = part || at (i + 1)) in
    at 0

(* What a release build adds to the C compiler's flags as it compiles, and as it links (D0105):
   it drops the runtime code the program never calls, and the symbol table, which only a
   debugger or a profiler reads. A binary of 145 KiB becomes about 25, and runs as fast; crash
   traces need neither. Apple's linker removes dead code its own way, and strips with its own
   tool, so there only the first applies. *)
let release_flags has =
  if has "darwin" || has "apple" then ([], [ "-Wl,-dead_strip" ])
  else ([ "-ffunction-sections"; "-fdata-sections" ], [ "-Wl,--gc-sections"; "-s" ])

(* What a program with actors adds on x86-64 (D0107): the runtime switches stacks, which the
   processor's shadow stack would take for an attack, so the binary is not marked as keeping
   one, and the system never turns it on. Indirect branches are still checked. *)
let stack_flags has = if has "x86_64" || has "amd64" then [ "-fcf-protection=branch" ] else []

(* How the C compiler is told which processor to build for (D0140). On Arm `-mcpu` names one, where
   `-march` names a version of the architecture. *)
let cpu_flag has cpu = (if has "aarch64" || has "arm64" then "-mcpu=" else "-march=") ^ cpu

(* Whether [cc] can build with [flag]. *)
let accepts ~in_dir cc flag =
  write (in_dir "empty.c") "";
  Sys.command
    (Filename.quote_command (List.hd cc) ~stdout:Filename.null ~stderr:Filename.null
       (List.tl cc @ [ flag; "-c"; in_dir "empty.c"; "-o"; in_dir "empty.o" ]))
  = 0

(* What decides an object file beside its source and the command line: the macros [compiler]
   predefines, which give its version, its target and what its flags turn on, even what
   `-march=native` means on this machine, and the variables that add header directories.
   [None] when the compiler cannot say, as a `$CC` that is not one cannot. *)
let compiler_identity ~in_dir compiler =
  let macros = in_dir "macros.txt" in
  write (in_dir "empty.c") "";
  match
    Sys.command
      (Filename.quote_command (List.hd compiler) ~stdout:macros ~stderr:Filename.null
         (List.tl compiler @ [ "-dM"; "-E"; in_dir "empty.c" ]))
  with
  | 0 ->
      let paths = [ "CPATH"; "C_INCLUDE_PATH" ] in
      Some
        (In_channel.with_open_bin macros In_channel.input_all
        :: List.map (fun v -> Option.value ~default:"" (Sys.getenv_opt v)) paths)
  | _ -> None

(* Runs the C compiler on the runtime and [program]'s C, making [output] and linking
   [libraries]. Each file is compiled by a compiler of its own, several at once, since the
   runtime's twenty files take ten times as long one after another, and the runtime's objects
   are kept for the next build (Runtime_cache). The compiler's own messages go to standard
   error only when it fails. *)
let compile_c ~options ~output ~libraries ~actors c =
  with_temp_dir (fun dir ->
      let in_dir = Filename.concat dir in
      List.iter (fun (name, text) -> write (in_dir name) text) Runtime_files.all;
      write (in_dir "program.c") c;
      let runtime =
        List.filter (fun name -> Filename.check_suffix name ".c") (List.map fst Runtime_files.all)
      in
      let cc = cc () in
      let has =
        if options.release || actors || options.cpu <> None then targets ~dir cc else fun _ -> false
      in
      let compiling, linking = if options.release then release_flags has else ([], []) in
      (* -O3 rather than -O2 (D0095): with overflow checked, gcc gets recursion like
         fibonacci's fast only by inlining it into itself. Without -ffp-contract=off it may
         fuse a Float's `*` and `+` into one rounding, which prints other digits than
         `mori run`. Without -ftrapping-math, which gcc has by default, clang computes `0.0 /
         0.0` itself, as a NaN of the other sign than x86-64's (D0123). *)
      let base =
        cc
        @ [ "-std=gnu11"; "-O3"; "-ffp-contract=off"; "-ftrapping-math"; "-pthread" ]
        @ (if actors then stack_flags has else [])
        @ Option.to_list (Option.map (cpu_flag has) options.cpu)
      in
      match options.cpu with
      | Some cpu when not (accepts ~in_dir cc (cpu_flag has cpu)) ->
          Printf.eprintf "mori build: `%s` cannot build for the processor `%s`\n%!"
            (String.concat " " cc) cpu;
          1
      | Some _ | None -> (
          let cflags = env_words "CFLAGS" [] in
          let command ~log words =
            Filename.quote_command (List.hd words) ~stderr:(in_dir log) (List.tl words)
          in
          let compiler =
            base
            @ (if options.check_leaks then [ "-DMORI_CHECK_LEAKS" ] else [])
            @ compiling @ cflags
          in
          let log name = name ^ ".log" and obj name = name ^ ".o" in
          let failed log status =
            prerr_string (In_channel.with_open_bin (in_dir log) In_channel.input_all);
            Printf.eprintf "mori build: `%s` failed with status %d\n%!" (String.concat " " cc)
              status;
            Error 1
          in
          (* The first failure is enough: a compiler that fails on one file often does on all. *)
          let compile names =
            let one name =
              command ~log:(log name)
                (compiler @ [ "-I"; dir; "-c"; in_dir name; "-o"; in_dir (obj name) ])
            in
            match
              List.find_opt
                (fun (_, status) -> status <> 0)
                (List.combine names (run_all (List.map one names)))
            with
            | Some (name, status) -> failed (log name) status
            | None -> Ok ()
          in
          let link ~runtime_in =
            command ~log:"link.log"
              (base @ linking @ cflags
              @ in_dir (obj "program.c")
                :: List.map (fun name -> Filename.concat runtime_in (obj name)) runtime
              @ [ "-o"; output ]
              @ List.map (fun l -> "-l" ^ l) libraries
              @ [ "-lm" ])
            |> Sys.command
          in
          let key =
            match Runtime_cache.dir () with
            | None -> None
            | Some _ ->
                Option.map
                  (fun identity ->
                    Runtime_cache.key
                      (identity @ compiler
                      @ List.concat_map (fun (n, t) -> [ n; t ]) Runtime_files.all))
                  (compiler_identity ~in_dir compiler)
          in
          let objects = List.map obj runtime in
          let ( let* ) = Result.bind in
          let fresh ~also =
            let* () = compile (also @ runtime) in
            Option.iter (fun key -> Runtime_cache.store key ~from:dir objects) key;
            match link ~runtime_in:dir with 0 -> Ok () | status -> failed "link.log" status
          in
          let built =
            match Option.bind key (fun key -> Runtime_cache.find key objects) with
            | None -> fresh ~also:[ "program.c" ]
            | Some entry -> (
                let* () = compile [ "program.c" ] in
                match link ~runtime_in:entry with
                | 0 -> Ok ()
                | _ ->
                    (* The program may be at fault, for a library it lacks, or the entry, if
                   something damaged it: making the entry again settles which. *)
                    Option.iter Runtime_cache.forget key;
                    fresh ~also:[])
          in
          match built with Ok () -> 0 | Error code -> code))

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

let run options path =
  match Run_command.checked ~command:"build" path with
  | Error code -> code
  | Ok (_, r)
    when Option.is_some (Run_command.idle r.main)
         && not (options.dump || options.emit_c || options.explain_loops) ->
      Printf.eprintf
        "mori build: %s has no `main` and no statements, so there is nothing to build\n%!"
        (Filename.basename path);
      1
  | Ok (program, r) -> (
      let sources = r.sources in
      let position = Run_command.position sources in
      (* A span the program wrote: not in the standard library, and not an empty one that
         lowering made for code it derived. *)
      let library = library_files r in
      let written (at : Mori_diag.Span.t) =
        Mori_diag.Span.length at > 0 && not (Hashtbl.mem library at.file)
      in
      let file = Filename.basename path in
      let compiled =
        if options.dump then Mori_native.Native.dump ~position ~written program
        else if options.explain_loops then
          Mori_native.Native.explain_loops ~release:options.release ~position ~written ~file program
        else Mori_native.Native.compile ~release:options.release ~position ~written ~file program
      in
      match compiled with
      | Error diagnostics ->
          Report.print Human ~sources diagnostics;
          1
      | Ok text when options.dump || options.emit_c || options.explain_loops ->
          print_string text;
          0
      | Ok c ->
          let output =
            match options.output with
            | Some o -> o
            | None -> Filename.remove_extension (Filename.basename path)
          in
          if output = path then begin
            Printf.eprintf "mori build: the binary would replace %s; name it with -o\n%!" path;
            1
          end
          else
            compile_c ~options ~output
              ~libraries:(Mori_core.C_abi.libraries program.externs)
              ~actors:(program.actors <> []) c)
