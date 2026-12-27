(* The mori command line. Every subcommand existed from M0 on, as a stub naming its
   milestone until that milestone landed; `mori test`, in M7, was the last. *)

open Cmdliner

(* Paths are plain strings, not cmdliner's [file] converter: a missing file is a
   user error, and user errors are Mori diagnostics, not cmdliner usage errors. *)
let files ~doc = Arg.(value & pos_all string [] & info [] ~docv:"FILE" ~doc)

(* Exit code when a file has errors. *)
let exit_errors = 1

let parse_exits =
  Cmd.Exit.info exit_errors ~doc:"when a file has errors or cannot be read, or none is given."
  :: Cmd.Exit.defaults

let parse_cmd name =
  let doc = "Print a file's syntax tree, its tokens, or its diagnostics as JSON." in
  let tokens =
    Arg.(
      value & flag & info [ "tokens" ] ~doc:"Print each file's tokens instead of its syntax tree.")
  in
  let json =
    Arg.(
      value & flag
      & info [ "json" ] ~doc:"Print only the diagnostics, as a JSON array on standard output.")
  in
  let paths = files ~doc:"The Mori source files to parse." in
  let run tokens json paths =
    Parse_command.run (if json then Json else if tokens then Tokens else Tree) paths
  in
  Cmd.v (Cmd.info name ~doc ~exits:parse_exits) Term.(const run $ tokens $ json $ paths)

(* Checking reads the syntax, resolves every name and checks types. *)
let check_cmd name =
  let doc = "Check files and report diagnostics." in
  let json =
    Arg.(
      value & flag
      & info [ "json" ] ~doc:"Print the diagnostics as a JSON array on standard output.")
  in
  let plugin =
    Arg.(
      value & flag
      & info [ "plugin" ]
          ~doc:
            "Check each file as $(b,Mori.eval) checks code: a script whose $(b,env) holds only the \
             capabilities $(b,--grant) names, which imports no project module.")
  in
  let grant =
    let names =
      List.map
        (fun (c : Mori_resolve.Plugin.capability) -> c.grant)
        Mori_resolve.Plugin.capabilities
    in
    Arg.(
      value
      & opt_all (enum (List.map (fun n -> (n, n)) names)) []
      & info [ "grant" ] ~docv:"CAPABILITY"
          ~doc:
            (Printf.sprintf
               "With $(b,--plugin), grant the capability, one of %s. Repeat it to grant several."
               (String.concat ", " (List.map (Printf.sprintf "$(b,%s)") names))))
  in
  let returns =
    Arg.(
      value
      & opt (some string) None
      & info [ "returns" ] ~docv:"TYPE"
          ~doc:"With $(b,--plugin), the type each file's last statement must have.")
  in
  let paths = files ~doc:"The Mori source files to check." in
  let run json plugin grants returns paths =
    let as_plugin returns = Check_command.run ~json ~plugin:{ grants; returns } paths in
    match returns with
    | _ when not (plugin || grants <> [] || Option.is_some returns) -> Check_command.run ~json paths
    | None -> as_plugin None
    | Some text -> (
        match Check_command.returns_type text with
        | Ok t -> as_plugin (Some t)
        | Error message ->
            Printf.eprintf "mori check: --returns %s: %s\n" text message;
            exit_errors)
  in
  Cmd.v
    (Cmd.info name ~doc ~exits:parse_exits)
    Term.(const run $ json $ plugin $ grant $ returns $ paths)

let query_cmd name =
  let doc = "Answer questions about a program, as a language server would." in
  let def_cmd =
    let doc = "Print where the name at FILE:LINE:COL is defined." in
    let position =
      Arg.(
        required
        & pos 0 (some string) None
        & info [] ~docv:"FILE:LINE:COL"
            ~doc:"The position of the name, with line and column from 1.")
    in
    let def_exits =
      Cmd.Exit.info exit_errors ~doc:"when the position holds no name or the file cannot be read."
      :: Cmd.Exit.defaults
    in
    Cmd.v (Cmd.info "def" ~doc ~exits:def_exits) Term.(const Query_command.def $ position)
  in
  let type_cmd =
    let doc = "Print the type of the expression or pattern at FILE:LINE:COL." in
    let position =
      Arg.(
        required
        & pos 0 (some string) None
        & info [] ~docv:"FILE:LINE:COL"
            ~doc:"A position inside the expression, with line and column from 1.")
    in
    let type_exits =
      Cmd.Exit.info exit_errors
        ~doc:"when the position holds no expression, or the file cannot be read or has errors."
      :: Cmd.Exit.defaults
    in
    Cmd.v (Cmd.info "type" ~doc ~exits:type_exits) Term.(const Query_command.type_ $ position)
  in
  let by_name command ~doc ~docv ~about run =
    let asked = Arg.(required & pos 0 (some string) None & info [] ~docv ~doc:about) in
    let paths =
      Arg.(
        value & pos_right 0 string [ "." ]
        & info [] ~docv:"PATH" ~doc:"The files and directories to look in.")
    in
    let exits =
      Cmd.Exit.info exit_errors ~doc:"when nothing has that name or a path cannot be read."
      :: Cmd.Exit.defaults
    in
    Cmd.v (Cmd.info command ~doc ~exits) Term.(const run $ asked $ paths)
  in
  let callers_cmd =
    by_name "callers" ~doc:"Print each use of the function NAME, and what it is used in."
      ~docv:"NAME"
      ~about:
        "The function, method, message, constructor or actor, as $(b,parse), $(b,Store.resolve) or \
         $(b,json.parse). With labels, as $(b,parse(_:base:)), only that overload."
      Query_command.callers
  in
  let impls_cmd =
    by_name "impls" ~doc:"Print what implements PROTOCOL." ~docv:"PROTOCOL"
      ~about:"The protocol, such as $(b,Show)." Query_command.impls
  in
  Cmd.group (Cmd.info name ~doc) [ def_cmd; type_cmd; callers_cmd; impls_cmd ]

let lsp_cmd name =
  let doc = "Run the language server, which an editor starts and talks to." in
  let stdio =
    Arg.(
      value & flag
      & info [ "stdio" ]
          ~doc:"Talk over standard input and output. It always does; some editors pass this.")
  in
  Cmd.v (Cmd.info name ~doc) Term.(const (fun _ -> Lsp_command.run ()) $ stdio)

let fmt_cmd name =
  let doc = "Format files in Mori's canonical style." in
  let check =
    Arg.(
      value & flag
      & info [ "check" ]
          ~doc:"Change nothing; list the files that are not formatted, and exit with 1 if any are.")
  in
  let paths =
    Arg.(
      value & pos_all string []
      & info [] ~docv:"PATH"
          ~doc:"The Mori source files to format. A directory stands for every .mori file in it.")
  in
  let fmt_exits =
    Cmd.Exit.info exit_errors
      ~doc:
        "when a file has syntax errors or cannot be read, or with $(b,--check) when one is not \
         formatted."
    :: Cmd.Exit.defaults
  in
  let run check paths = Fmt_command.run ~check paths in
  Cmd.v (Cmd.info name ~doc ~exits:fmt_exits) Term.(const run $ check $ paths)

(* A seed as a failing simulated run prints it: 16 hex digits, maybe after 0x (D0083). *)
let seed_conv =
  let parse text =
    match Mori_driver.Running.seed_of_string text with
    | Some seed -> Ok seed
    | None -> Error (`Msg (Printf.sprintf "`%s` is not a seed: give up to 16 hex digits" text))
  in
  Arg.conv (parse, fun ppf seed -> Format.fprintf ppf "%016Lx" seed)

let seed =
  Arg.(
    value
    & opt (some seed_conv) None
    & info [ "seed" ] ~docv:"SEED"
        ~doc:"Run each $(b,simulate) once, with the seed a failing run printed, to replay that run.")

let run_cmd name =
  let doc = "Run a program or script." in
  let run_exits =
    Cmd.Exit.info exit_errors ~doc:"when the program has errors, or its $(b,main) returns an error."
    :: Cmd.Exit.info Mori_driver.Running.exit_crash ~doc:"when the program crashes."
    :: Cmd.Exit.defaults
  in
  let args =
    Arg.(
      value & pos_all string []
      & info [] ~docv:"FILE"
          ~doc:
            "The program to run, then its arguments. In a project, arguments alone are for its \
             $(b,src/main.mori).")
  in
  Cmd.v
    (Cmd.info name ~doc ~exits:run_exits)
    Term.(const (fun replay args -> Run_command.run ?replay args) $ seed $ args)

let build_cmd name =
  let doc = "Compile a program to a native binary, through C." in
  let man =
    [
      `S Manpage.s_description;
      `P
        "Checks the program, compiles it to C, and has the system's C compiler make a binary of \
         it. $(b,CC) names the compiler, $(b,cc) by default, and $(b,CFLAGS) adds flags after \
         Mori's own. A program that uses something $(b,mori build) cannot compile yet gets E0108; \
         $(b,mori run) runs every program.";
      `P
        "The first build with a C compiler and its flags compiles Mori's runtime too, and keeps it \
         for later builds in $(b,MORI_CACHE_DIR), by default $(b,mori) in $(b,XDG_CACHE_HOME) or \
         $(b,~/.cache). What no build has used for 30 days is removed. An empty \
         $(b,MORI_CACHE_DIR) keeps nothing.";
    ]
  in
  let build_exits =
    Cmd.Exit.info exit_errors
      ~doc:
        "when the program has errors, uses something that cannot be compiled yet, or the C \
         compiler fails."
    :: Cmd.Exit.defaults
  in
  let path =
    Arg.(
      value
      & pos 0 (some string) None
      & info [] ~docv:"FILE" ~doc:"The program: by default, the project's $(b,src/main.mori).")
  in
  let output =
    Arg.(
      value
      & opt (some string) None
      & info [ "o"; "output" ] ~docv:"PATH"
          ~doc:
            "Where to write the binary: by default, the program's name without $(b,.mori), or the \
             project's.")
  in
  let emit_c = Arg.(value & flag & info [ "emit-c" ] ~doc:"Print the C instead of compiling it.") in
  let check_leaks =
    Arg.(
      value & flag
      & info [ "check-leaks" ]
          ~doc:
            "Make a binary that frees everything it made when it ends, and exits with 102 if \
             anything was left: a test of the compiler's reference counting.")
  in
  let release =
    Arg.(
      value & flag
      & info [ "release" ]
          ~doc:
            "Make a binary to ship: each $(b,dbg) call gives its value and writes nothing. \
             Overflow, bounds and the other checks stay, as do crash traces.")
  in
  let explain_loops =
    Arg.(
      value & flag
      & info [ "explain-loops" ]
          ~doc:
            "Instead of building, print each loop that adds up searches over Floats, and whether \
             the binary would run them several at a time. If not, say why.")
  in
  let cpu =
    Arg.(
      value
      & opt (some string) None
      & info [ "cpu" ] ~docv:"CPU"
          ~doc:
            "Build for processor $(docv), as the C compiler names it: $(b,native) for this \
             machine's, or $(b,x86-64-v3), say. The binary may be faster, and may crash on a \
             processor that lacks what $(docv) has.")
  in
  let run output emit_c check_leaks release explain_loops cpu path =
    Build_command.run
      { output; emit_c; dump = false; check_leaks; release; explain_loops; cpu }
      path
  in
  Cmd.v
    (Cmd.info name ~doc ~man ~exits:build_exits)
    Term.(const run $ output $ emit_c $ check_leaks $ release $ explain_loops $ cpu $ path)

let bindgen_cmd name =
  let doc = "Write Mori declarations for the functions a C header declares." in
  let man =
    [
      `S Manpage.s_description;
      `P
        "Prints an $(b,extern \"C\") block for each function $(i,HEADER) itself declares whose C \
         types Mori can pass, and lists the others after it with why. The C compiler's \
         preprocessor reads the header ($(b,\\$CC -E) with $(b,\\$CFLAGS)), so its macros are the \
         ones $(b,mori build) sees.";
    ]
  in
  let header =
    Arg.(required & pos 0 (some string) None & info [] ~docv:"HEADER" ~doc:"The C header.")
  in
  let from =
    Arg.(
      value
      & opt (some string) None
      & info [ "from" ] ~docv:"LIBRARY"
          ~doc:
            "The library the functions are in, as $(b,-l) names it: $(b,z) for zlib. By default, \
             the header's name; $(b,c) is C's own library.")
  in
  let run from header = Bindgen_command.run ~from header in
  Cmd.v (Cmd.info name ~doc ~man) Term.(const run $ from $ header)

let dump_cmd name =
  let doc = "Print what the compiler makes of a program, for tests." in
  let core_cmd =
    let doc = "Print the program's Core IR." in
    let path =
      Arg.(required & pos 0 (some string) None & info [] ~docv:"FILE" ~doc:"The program.")
    in
    Cmd.v (Cmd.info "core" ~doc ~exits:parse_exits) Term.(const Run_command.dump_core $ path)
  in
  let native_cmd =
    let doc = "Print the program as the native backend's Nir, with its reference counting." in
    let path =
      Arg.(required & pos 0 (some string) None & info [] ~docv:"FILE" ~doc:"The program.")
    in
    let run path =
      Build_command.run
        {
          output = None;
          emit_c = false;
          dump = true;
          check_leaks = false;
          release = false;
          explain_loops = false;
          cpu = None;
        }
        (Some path)
    in
    Cmd.v (Cmd.info "native" ~doc ~exits:parse_exits) Term.(const run $ path)
  in
  Cmd.group (Cmd.info name ~doc) [ core_cmd; native_cmd ]

(* A time as Mori writes a `Duration` (D0172). *)
let explore =
  let parse text =
    match Mori_driver.Running.time_of_string text with
    | Some time -> Ok time
    | None ->
        Error (`Msg (Printf.sprintf "`%s` is not a time: write one as `30s`, `10m` or `1h`" text))
  in
  let time = Arg.conv (parse, fun ppf time -> Format.fprintf ppf "%Ldns" time) in
  Arg.(
    value
    & opt (some time) None
    & info [ "explore" ] ~docv:"TIME"
        ~doc:
          "Once every test has passed, run those that call $(b,simulate) again with new seeds, for \
           $(docv), such as $(b,10m), or until one fails.")

let test_cmd name =
  let doc = "Run test blocks, property tests and doc examples." in
  let test_exits =
    Cmd.Exit.info exit_errors ~doc:"when a test fails or a file has errors." :: Cmd.Exit.defaults
  in
  Cmd.v
    (Cmd.info name ~doc ~exits:test_exits)
    Term.(
      ret
        (const (fun replay explore paths ->
             match (replay, explore) with
             | Some _, Some _ ->
                 `Error (true, "--seed replays one run and --explore looks for new ones: give one")
             | _, _ -> `Ok (Run_command.test ?replay ?explore paths))
        $ seed $ explore
        $ files ~doc:"The Mori source files to test: by default, the project's."))

let explain_cmd name =
  let doc = "Explain an error code, such as E0005, in long form." in
  let codes = Arg.(value & pos_all string [] & info [] ~docv:"CODE" ~doc:"The error code.") in
  let explain_exits = Cmd.Exit.info 1 ~doc:"when a code does not exist." :: Cmd.Exit.defaults in
  Cmd.v (Cmd.info name ~doc ~exits:explain_exits) Term.(const Explain_command.run $ codes)

let doc_cmd name =
  let doc = "Write the reference of what the project offers, from its doc comments." in
  let man =
    [
      `S Manpage.s_description;
      `P
        "Writes a folder of HTML pages about the project's $(b,pub) types, functions, protocols \
         and actors, with what their $(b,///) comments say. Open its $(b,index.html); the pages \
         need no server and no network.";
      `P
        "Running it again replaces the pages. It never writes into a folder that has anything else \
         in it.";
    ]
  in
  let output =
    Arg.(
      value
      & opt (some string) None
      & info [ "o"; "output" ] ~docv:"DIR"
          ~doc:
            "The folder to write: by default, $(b,doc) in the project, which git ignores, or \
             $(b,std-doc) here with $(b,--std).")
  in
  let json =
    Arg.(
      value & flag
      & info [ "json" ] ~doc:"Print the reference as JSON on standard output, and write no pages.")
  in
  let std =
    Arg.(
      value & flag
      & info [ "std" ] ~doc:"Document the standard library that this $(b,mori) has, instead.")
  in
  let exits =
    Cmd.Exit.info exit_errors
      ~doc:"when the project has errors or nothing $(b,pub), or the folder is not free."
    :: Cmd.Exit.defaults
  in
  Cmd.v (Cmd.info name ~doc ~man ~exits)
    Term.(const (fun json std output -> Doc_command.run ~json ~std output) $ json $ std $ output)

let new_cmd name =
  let doc = "Make a project: a directory with a $(b,mori.toml) and a first program." in
  let package =
    Arg.(
      required
      & pos 0 (some string) None
      & info [] ~docv:"NAME" ~doc:"The package's name, such as $(b,tree_house).")
  in
  let exits =
    Cmd.Exit.info exit_errors ~doc:"when the name cannot be a package's or is taken here."
    :: Cmd.Exit.defaults
  in
  Cmd.v (Cmd.info name ~doc ~exits) Term.(const Project_command.new_ $ package)

let add_cmd name =
  let doc = "Add a package to the project, or install those it lists." in
  let man =
    [
      `S Manpage.s_description;
      `P
        "Adds the package in $(i,SOURCE) to $(b,mori.toml), and writes exactly what was installed \
         to $(b,mori.lock). Without $(i,SOURCE), installs what those two files say, as after \
         cloning a project or editing $(b,mori.toml).";
      `P
        "A folder is used where it is. A repository is read with $(b,git), and its versions are \
         its tags, such as $(b,v1.2.0). When packages need different versions of another, all get \
         the lowest that suits each.";
      `P
        "Asks before installing a package that calls C or has $(b,unsafe) code. No other command \
         downloads anything.";
    ]
  in
  let source =
    Arg.(
      value
      & pos 0 (some string) None
      & info [] ~docv:"SOURCE" ~doc:"A project's folder, or the address of a git repository.")
  in
  let version =
    Arg.(
      value
      & pos 1 (some string) None
      & info [] ~docv:"VERSION" ~doc:"The version to use: by default, the newest.")
  in
  let exits =
    Cmd.Exit.info exit_errors ~doc:"when a package cannot be added, which changes nothing."
    :: Cmd.Exit.defaults
  in
  let run source version = Add_command.run (Option.map (fun s -> (s, version)) source) in
  Cmd.v (Cmd.info name ~doc ~man ~exits) Term.(const run $ source $ version)

let version_cmd name =
  let doc = "Print the version of mori." in
  let run () =
    print_endline ("mori " ^ Build_info.version);
    0
  in
  Cmd.v (Cmd.info name ~doc) Term.(const run $ const ())

let main_cmd =
  let doc = "the Mori compiler and interpreter" in
  let man =
    [
      `S Manpage.s_description;
      `P
        "Mori is a statically typed, actor-based language. This is its bootstrap compiler and \
         interpreter. Subcommands that are not implemented yet exit with code 2.";
    ]
  in
  let info = Cmd.info "mori" ~version:Build_info.version ~doc ~man ~exits:Cmd.Exit.defaults in
  (* With no subcommand, show the help instead of a usage error. *)
  let default = Term.(ret (const (`Help (`Auto, None)))) in
  (* With an exact subcommand Cmdliner only needs its option terms.
     Keep the entire group for top-level help, abbreviations and errors. *)
  let commands =
    [
      ("parse", parse_cmd);
      ("check", check_cmd);
      ("fmt", fmt_cmd);
      ("query", query_cmd);
      ("new", new_cmd);
      ("add", add_cmd);
      ("doc", doc_cmd);
      ("lsp", lsp_cmd);
      ("run", run_cmd);
      ("build", build_cmd);
      ("bindgen", bindgen_cmd);
      ("test", test_cmd);
      ("dump", dump_cmd);
      ("explain", explain_cmd);
      ("version", version_cmd);
    ]
  in
  let selected = if Array.length Sys.argv < 2 then None else List.assoc_opt Sys.argv.(1) commands in
  let terms =
    match selected with
    | Some make -> [ make Sys.argv.(1) ]
    | None -> List.map (fun (name, make) -> make name) commands
  in
  Cmd.group info ~default terms

(* A closed standard stream leaves its descriptor to the next file opened, which would then get what
   is printed. So one that is closed is held, open the wrong way round, and using it still fails.
   Gives the streams that were closed. *)
let hold_closed_streams () =
  List.filter
    (fun (stream, mode) ->
      match Unix.fstat stream with
      | _ -> false
      | exception Unix.Unix_error (EBADF, _, _) ->
          (try ignore (Unix.openfile "/dev/null" [ mode ] 0) with Unix.Unix_error _ -> ());
          true)
    [ (Unix.stdin, Unix.O_WRONLY); (Unix.stdout, O_RDONLY); (Unix.stderr, O_RDONLY) ]
  |> List.map fst

(* A command writes as it goes, so any of its writes may be the one that fails. That is no bug in
   Mori, which is what Cmdliner would call it (D0176). *)
let run_command output ~closed =
  (* A failed flush keeps its text and so fails again, except where the stream was closed. *)
  let broken channel =
    List.mem (Unix.descr_of_out_channel channel) closed
    || match flush channel with () -> false | exception Sys_error _ -> true
  in
  match Cmd.eval' ~catch:false main_cmd with
  | code -> code
  | exception Sys_error why when broken stdout ->
      if Option.is_none output.Mori_interp.Output.failure then output.failure <- Some why;
      1
  | exception Sys_error _ when broken stderr -> 1
  | exception e ->
      let trace = Printexc.get_backtrace () in
      Printf.eprintf "mori: internal error, uncaught exception:\n      %s\n%s%!"
        (Printexc.to_string e) trace;
      Cmd.Exit.internal_error

let () =
  let closed = hold_closed_streams () in
  let output = Mori_interp.Output.make () in
  let code = Mori_interp.Output.finish output ~prefix:"mori" (run_command output ~closed) in
  (* What standard error could not take would fail once more as the process exits. *)
  (try flush stderr with Sys_error _ -> close_out_noerr stderr);
  exit code
