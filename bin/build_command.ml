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
}

let words s = String.split_on_char ' ' s |> List.filter (fun w -> w <> "")

let env_words name default =
  match Sys.getenv_opt name with Some v when words v <> [] -> words v | Some _ | None -> default

(* A fresh directory for the C, removed once the binary is made. *)
let with_temp_dir f =
  let dir = Filename.temp_dir "mori-build" "" in
  Fun.protect
    ~finally:(fun () ->
      Array.iter (fun name -> Sys.remove (Filename.concat dir name)) (Sys.readdir dir);
      Sys.rmdir dir)
    (fun () -> f dir)

let write path text = Out_channel.with_open_bin path (fun oc -> Out_channel.output_string oc text)

(* The libraries [program]'s C functions come from, each once, in the order first used: `from "z"`
   links `-lz` (D0054). C's own library needs no flag. *)
let libraries (program : Mori_core.Ir.program) =
  List.fold_left
    (fun seen (x : Mori_core.Ir.extern_fn) ->
      match x.library with
      | Some l when not (List.mem l seen) -> seen @ [ l ]
      | Some _ | None -> seen)
    [] program.externs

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

(* What a release build adds to the C compiler's flags (D0105): it drops the runtime code
   the program never calls, and the symbol table, which only a debugger or a profiler reads.
   A binary of 145 KiB becomes about 25, and runs as fast; crash traces need neither.
   Apple's linker removes dead code its own way, and strips with its own tool, so there
   only the first applies. *)
let release_flags has =
  if has "darwin" || has "apple" then [ "-Wl,-dead_strip" ]
  else [ "-ffunction-sections"; "-fdata-sections"; "-Wl,--gc-sections"; "-s" ]

(* What a program with actors adds on x86-64 (D0107): the runtime switches stacks, which the
   processor's shadow stack would take for an attack, so the binary is not marked as keeping
   one, and the system never turns it on. Indirect branches are still checked. *)
let stack_flags has = if has "x86_64" || has "amd64" then [ "-fcf-protection=branch" ] else []

(* Runs the C compiler on the runtime and [program]'s C, making [output] and linking
   [libraries]. The command's own messages go to standard error only when it fails. *)
let compile_c ~options ~output ~libraries ~actors c =
  with_temp_dir (fun dir ->
      List.iter (fun (name, text) -> write (Filename.concat dir name) text) Runtime_files.all;
      write (Filename.concat dir "program.c") c;
      let sources =
        List.filter_map
          (fun (name, _) ->
            if Filename.check_suffix name ".c" then Some (Filename.concat dir name) else None)
          Runtime_files.all
        @ [ Filename.concat dir "program.c" ]
      in
      let cc = env_words "CC" [ "cc" ] in
      (* -O3 rather than -O2 (D0095): with overflow checked, gcc gets recursion like
         fibonacci's fast only by inlining it into itself. *)
      let has = if options.release || actors then targets ~dir cc else fun _ -> false in
      let flags =
        [ "-std=gnu11"; "-O3"; "-pthread"; "-I"; dir ]
        @ (if options.check_leaks then [ "-DMORI_CHECK_LEAKS" ] else [])
        @ (if options.release then release_flags has else [])
        @ (if actors then stack_flags has else [])
        @ env_words "CFLAGS" []
      in
      let errors = Filename.concat dir "cc.log" in
      let command =
        Filename.quote_command (List.hd cc) ~stderr:errors
          (List.tl cc @ flags @ sources @ [ "-o"; output ]
          @ List.map (fun l -> "-l" ^ l) libraries
          @ [ "-lm" ])
      in
      match Sys.command command with
      | 0 -> 0
      | status ->
          prerr_string (In_channel.with_open_bin errors In_channel.input_all);
          Printf.eprintf "mori build: `%s` failed with status %d\n%!" (String.concat " " cc) status;
          1)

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
  | Ok (_, r) when Option.is_some (Run_command.idle r.main) && not (options.dump || options.emit_c)
    ->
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
        else Mori_native.Native.compile ~release:options.release ~position ~written ~file program
      in
      match compiled with
      | Error diagnostics ->
          Report.print Human ~sources diagnostics;
          1
      | Ok text when options.dump || options.emit_c ->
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
            compile_c ~options ~output ~libraries:(libraries program) ~actors:(program.actors <> [])
              c)
