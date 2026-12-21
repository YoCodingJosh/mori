(* `mori run` and `mori test` call C through a library they compile (D0122). The interpreter
   writes a thunk for each C function the program calls (Mori_interp.C_calls); this compiles
   them with the system's C compiler, linked to each library a `from` names, and loads the
   result with the stub in native/. *)

open Mori_diag

let failed ~command span why =
  Diagnostic.error Codes.run_c_build span
    (Printf.sprintf "`mori %s` could not make the C functions this program calls" command)
    ~label:"the first of them"
    ~notes:
      [
        why;
        "it compiles a thunk for each C function with `$CC` and `$CFLAGS`, and loads them with the \
         libraries they come from, which must be shared, as `libz.so` is (D0122)";
      ]

(* Compiles the thunks into a library in [dir] and loads it. *)
let compile ~command ~dir (program : Mori_core.Ir.program) first =
  let externs = program.externs in
  let source = Filename.concat dir "thunks.c" in
  let library = Filename.concat dir "thunks.so" in
  let log = Filename.concat dir "cc.log" in
  C_compiler.write source (Mori_interp.C_calls.source externs program.pointer_fns);
  let cc = C_compiler.cc () in
  let line =
    Filename.quote_command (List.hd cc) ~stdout:log ~stderr:log
      (List.tl cc
      @ [ "-std=gnu11"; "-O2"; "-shared"; "-fPIC" ]
      @ C_compiler.env_words "CFLAGS" [] @ [ source; "-o"; library ]
      @ List.map (fun l -> "-l" ^ l) (Mori_core.C_abi.libraries externs))
  in
  match Sys.command line with
  | 0 -> (
      match Mori_ffi.open_library library with
      | Error why -> Error [ failed ~command first why ]
      | Ok handle ->
          let thunk n =
            match Mori_ffi.symbol handle (Mori_interp.C_calls.thunk n) with
            | 0n -> Ice.fail "Run_c.compile: the library has no thunk %d" n
            | address -> address
          in
          let thunks = Array.init (List.length externs + List.length program.pointer_fns) thunk in
          (match Mori_ffi.symbol handle Mori_interp.C_calls.connect with
          | 0n -> Ice.fail "Run_c.compile: the library has no `%s`" Mori_interp.C_calls.connect
          | address -> Mori_ffi.connect address);
          Ok
            (Some
               {
                 Mori_interp.C_library.call =
                   (fun n input output -> Mori_ffi.call thunks.(n) input output);
                 address = Mori_ffi.address;
                 adopt = Mori_ffi.adopt;
                 serve = Mori_ffi.serve;
               }))
  | status ->
      (* The compiler's own messages say what went wrong, as `mori build` shows them. *)
      prerr_string (In_channel.with_open_bin log In_channel.input_all);
      Error
        [
          failed ~command first
            (Printf.sprintf "`%s` failed with status %d" (String.concat " " cc) status);
        ]

(** The C functions [program] calls, loaded, or [None] when it calls none. A library stays mapped
    after its file is removed, so the directory goes once it is loaded. *)
let load ~command (program : Mori_core.Ir.program) =
  let first =
    match (program.externs, program.pointer_fns) with
    | x :: _, _ -> Some x.ext_span
    | [], f :: _ -> Some f.op_span
    | [], [] -> None
  in
  match first with
  | None -> Ok None
  | Some first -> C_compiler.with_temp_dir (fun dir -> compile ~command ~dir program first)
