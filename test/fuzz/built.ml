(* Whether a program does the same built as interpreted. It is compiled with the sanitizers and the
   leak check on, so a built program that reads memory it does not own is caught even where its
   output looks right.

   A built program has the real files and network, where the interpreter's are in memory, so one
   that could reach them, or call C, is not built. What is left runs in a sandbox as well where
   `bwrap` is installed. *)

open Mori_driver
module Pipeline = Mori_interp.Pipeline

type t = {
  cc : string list;  (** the C compiler, with its flags *)
  objects : string list;  (** the runtime's *)
  dir : string;  (** where programs are built *)
  sandbox : string list;  (** the command that runs a program apart from the system *)
  mutable builds : int;  (** how many programs have been built and run *)
}

let flags =
  [
    "-std=gnu11"; "-O1"; "-ffp-contract=off"; "-ftrapping-math"; "-pthread"; "-DMORI_CHECK_LEAKS";
    "-fsanitize=address,undefined"; "-fno-sanitize-recover=all"; "-w";
  ]
  [@ocamlformat "disable"]

let command ?(input = "/dev/null") ?(out = "/dev/null") ?(err = "/dev/null") words =
  Sys.command
    (Filename.quote_command (List.hd words) ~stdin:input ~stdout:out ~stderr:err (List.tl words))

let read path = In_channel.with_open_bin path In_channel.input_all
let write path text = Out_channel.with_open_bin path (fun oc -> output_string oc text)

(** Compiles the runtime in the repository at [root], for programs built in [dir]. *)
let make ~root ~dir =
  let runtime = Filename.concat root "runtime" in
  (* Each program is new, so keeping its object would only fill the cache. *)
  Unix.putenv "CCACHE_DISABLE" "1";
  let cc = Option.value (Sys.getenv_opt "CC") ~default:"clang" in
  let cc = (cc :: flags) @ [ "-I"; runtime ] in
  let compile name =
    let object_ = Filename.concat dir (name ^ ".o") in
    let words = cc @ [ "-c"; Filename.concat runtime name; "-o"; object_ ] in
    ( object_,
      Unix.create_process (List.hd words) (Array.of_list words) Unix.stdin Unix.stdout Unix.stderr
    )
  in
  let started =
    Sys.readdir runtime |> Array.to_list
    |> List.filter (fun name -> Filename.check_suffix name ".c")
    |> List.map compile
  in
  let finish (object_, pid) =
    match Unix.waitpid [] pid with
    | _, WEXITED 0 -> object_
    | _, (WEXITED _ | WSIGNALED _ | WSTOPPED _) -> failwith ("cannot compile " ^ object_)
  in
  let bwrap =
    [ "bwrap"; "--unshare-all"; "--die-with-parent"; "--ro-bind"; "/"; "/"; "--dev"; "/dev" ]
    @ [ "--proc"; "/proc"; "--tmpfs"; "/tmp"; "--chdir"; "/tmp" ]
    @ [ "--clearenv"; "--setenv"; "PATH"; Sys.getenv "PATH" ]
  in
  let sandbox = if command (bwrap @ [ "true" ]) = 0 then bwrap else [] in
  { cc; objects = List.map finish started; dir; sandbox; builds = 0 }

let has = Oracle.has

(* What in a program's C reaches outside it. *)
let outside = [ "mori_p_fs_"; "mori_p_dir_"; "mori_p_net_"; "mori_p_http_"; "mori_p_random_" ]

(* What makes two runs of one program differ, so only how they end is compared: time, and which
   process runs next. *)
let varies (program : Mori_core.Ir.program) c =
  program.actors <> [] || List.exists (has c) [ "mori_p_clock_"; "mori_p_manual_clock_" ]

type ran = { code : int; out : string; err : string }

let input = "one\n2\n"

(* Runs [program] in this process, whose output goes to files meanwhile. *)
let interpreted t (c : Pipeline.checked) program =
  let out = Filename.concat t.dir "interpreted.out"
  and err = Filename.concat t.dir "interpreted.err" in
  let redirect fd path =
    let kept = Unix.dup fd in
    let file = Unix.openfile path [ O_WRONLY; O_CREAT; O_TRUNC ] 0o600 in
    Unix.dup2 file fd;
    Unix.close file;
    fun () ->
      Unix.dup2 kept fd;
      Unix.close kept
  in
  flush_all ();
  let back = [ redirect Unix.stdout out; redirect Unix.stderr err ] in
  let code =
    Fun.protect
      ~finally:(fun () ->
        flush_all ();
        List.iter (fun back -> back ()) back)
      (fun () ->
        Running.run ~files:(Mori_interp.Files.in_memory ()) ~offline:"no network" ~input
          ~path:"main.mori" ~args:[] program c.resolved)
  in
  { code; out = read out; err = read err }

let built t c =
  let at name = Filename.concat t.dir name in
  write (at "main.c") c;
  write (at "input") input;
  let link = t.cc @ [ at "main.c" ] @ t.objects @ [ "-lm"; "-o"; at "main" ] in
  match command ~err:(at "cc.err") link with
  | 0 ->
      (* The sandbox hides /tmp, where the program is, so it is bound inside. *)
      let run =
        match t.sandbox with
        | [] -> [ at "main" ]
        | sandbox -> sandbox @ [ "--ro-bind"; at "main"; "/tmp/main"; "/tmp/main" ]
      in
      let code =
        command ~input:(at "input") ~out:(at "out") ~err:(at "err")
          ([ "timeout"; "-s"; "KILL"; "10" ] @ run)
      in
      t.builds <- t.builds + 1;
      Ok { code; out = read (at "out"); err = read (at "err") }
  | _ -> Error (read (at "cc.err"))

(* The first line where [a] and [b] differ. *)
let difference a b =
  let rec go = function
    | x :: xs, y :: ys when x = y -> go (xs, ys)
    | xs, ys ->
        let first = function [] -> "nothing" | line :: _ -> line in
        (first xs, first ys)
  in
  go (String.split_on_char '\n' a, String.split_on_char '\n' b)

(* What each may run out of at a different point. *)
let ran_out r = has r.err "stack overflowed" || has r.err "out of memory"

let broken r =
  r.code >= 128
  || List.exists (has r.err) [ "Sanitizer"; "runtime error:"; "internal error"; "never freed" ]

(* The line of a broken program's report that says most: the sanitizer's own summary, without its
   addresses, or else the first. *)
let telling err =
  let lines = String.split_on_char '\n' err in
  match List.find_opt (String.starts_with ~prefix:"SUMMARY: ") lines with
  | Some line -> (
      match String.index_opt line '(' with Some i -> String.sub line 0 i | None -> line)
  | None -> ( match lines with first :: _ -> first | [] -> "")

(* What the C compiler says first, without the place, which differs in every program. *)
let complaint err =
  let said line =
    match String.split_on_char ':' line with
    | _file :: _line :: _column :: " error" :: rest -> Some (String.trim (String.concat ":" rest))
    | _ -> None
  in
  match List.find_map said (String.split_on_char '\n' err) with Some error -> error | None -> err

(** What building [program] shows to be wrong, if anything. One with nothing to run is not built. *)
let compare t (checked : Pipeline.checked) (program : Mori_core.Ir.program) =
  if Option.is_some (Running.idle checked.resolved.main) then None
  else
    match Views.c ~release:false ~path:"main.mori" program checked.resolved with
    | Error _ -> None
    | Ok c when program.externs <> [] || program.pointer_fns <> [] || List.exists (has c) outside ->
        None
    | Ok c -> (
        match Oracle.briefly ~seconds:0.25 (fun () -> interpreted t checked program) with
        | None -> None
        | Some i when ran_out i -> None
        | Some i -> (
            match built t c with
            | Error message -> Some ("built: the C does not compile: " ^ complaint message)
            | Ok b when ran_out b -> None
            (* What `timeout` exits with differs, though it kills either way. *)
            | Ok { code = 124 | 137; _ } -> Some "built: took too long"
            | Ok b when broken b ->
                Some (Printf.sprintf "built: status %d: %s" b.code (telling b.err))
            | Ok _ when varies program c -> None
            | Ok b when b.code <> i.code ->
                Some
                  (Printf.sprintf "built: status %d, interpreted %d: %s%s" b.code i.code b.err i.err)
            | Ok b when b.out <> i.out ->
                let x, y = difference i.out b.out in
                Some (Printf.sprintf "built: writes %S, interpreted %S" y x)
            | Ok b when b.err <> i.err ->
                let x, y = difference i.err b.err in
                Some (Printf.sprintf "built: reports %S, interpreted %S" y x)
            | Ok _ -> None))
