(* The capabilities' primitives (design: Capabilities; D0035, D0063). A directory handle
   reaches only its directory and what is under it: a name that is absolute, or whose `..`
   climbs above the directory, fails with `Outside` before anything is touched, and so does a
   link that leads out, before anything beyond is (D0164). Paths are
   relative to the directory the program runs in. *)

open Prim
module V = Value

(* std/fs's FsError, numbered as std/fs declares it. *)
let not_found name = V.Con { tag = 0; name = "NotFound"; args = [| V.Str name |] }
let outside name dir = V.Con { tag = 1; name = "Outside"; args = [| V.Str name; V.Str dir |] }

let refused name ~dir = function
  | Files.Missing -> not_found name
  | Beyond -> outside name dir
  | Because why -> V.Con { tag = 2; name = "Failed"; args = [| V.Str name; V.Str why |] }

let dir_of = function
  | V.Handle (Dir { path; writable }) -> (path, writable)
  | v -> V.wrong "a directory handle" v

(* The path of a handle that [op] changes the disk through. Only a [Dir[ReadWrite]] has
   those methods (D0063), so the checker keeps a read-only handle from reaching here. *)
let writable_dir op d =
  match dir_of d with
  | path, true -> path
  | path, false -> Mori_diag.Ice.fail "%s reached the read-only handle for %s" op path

(* Whether [name] stays inside the directory it is relative to. *)
let inside name =
  Filename.is_relative name
  &&
  let depth =
    List.fold_left
      (fun depth part ->
        if depth < 0 then depth
        else match part with "" | "." -> depth | ".." -> depth - 1 | _ -> depth + 1)
      0 (String.split_on_char '/' name)
  in
  depth >= 0

(* What [f] makes of the directory's path and [name], as a Result, once [name] is known to stay
   inside. *)
let at_name d name f =
  let path, _ = dir_of d and name = V.to_string name in
  if not (inside name) then V.err (outside name path)
  else
    match f path name with
    | v -> V.ok v
    | exception Files.Refused why -> V.err (refused name ~dir:path why)

(* A method that puts text or bytes in a file: [op], done by the function [how] picks. *)
let changing op how (rt : Rt.t) =
  A3
    (fun d name contents ->
      ignore (writable_dir op d);
      let bytes =
        match contents with V.Str s | Bytes s -> s | v -> V.wrong "a String or Bytes" v
      in
      at_name d name (fun path name ->
          how rt.st.files path name bytes;
          V.Unit))

(* std/fs's Entry, its kind numbered as std/fs declares it. A name that is not text is repaired
   (D0170). *)
let entry_value (name, (kind : Files.kind)) =
  let tag, kind =
    match kind with
    | File -> (0, "File")
    | Directory -> (1, "Directory")
    | Symlink -> (2, "Symlink")
    | Other -> (3, "Other")
  in
  V.Record
    {
      type_name = "Entry";
      fields = [| V.Str (Utf8.repaired name); V.Con { tag; name = kind; args = [||] } |];
      floats = [];
    }

(* `UrlSafe`: the characters a URL carries without escaping (RFC 4648's base64url). *)
let url_safe = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"

(* A duration as a literal writes it: digits, maybe a fraction, then a unit. The match
   must reach the end, since `$` also holds before a final newline. *)
let duration_text =
  Mori_core.Regex_prog.compile
    "^(?<amount>[0-9][0-9_]*(?:\\.[0-9][0-9_]*)?)(?<unit>ns|us|ms|s|m|h)$" ""

let read_duration ~charge text =
  match Regex_vm.find ~charge duration_text text with
  | Some slots when slots.(1) = String.length text ->
      let group g = Option.get (Regex_vm.group_text text slots g) in
      let amount = String.concat "" (String.split_on_char '_' (group 1)) in
      let unit : Mori_syntax.Token.time_unit =
        match group 2 with "ns" -> Ns | "us" -> Us | "ms" -> Ms | "s" -> S | "m" -> M | _ -> H
      in
      Some (Mori_core.Lbasic.nanoseconds amount unit)
  | Some _ | None -> None

(* 64 random bits, from the source [rng]. A program that cannot get them stops, rather than go on with a token that someone
   could guess (D0169). *)
let random_bits (rt : Rt.t) at = function
  | V.Handle (Seeded_random r) -> Splitmix.next r
  | _ -> (
      match Entropy.next rt.st.entropy with
      | Some bits -> bits
      | None -> V.crash at "the system gave no random bytes")

(* A number from [range]. What is drawn is cut to as many bits as the range's size has, and drawn
   again while it is past the end, so that no number is likelier than another. A seeded source must
   give a built program's numbers, so this and the runtime's `mori_p_random_int` change together. *)
let random_int rt at rng range =
  match V.range_ends range with
  | None -> V.crash at "there is no number to draw from an empty range"
  | Some (first, last) ->
      let most = Int64.sub last first in
      let mask =
        List.fold_left
          (fun m by -> Int64.logor m (Int64.shift_right_logical m by))
          most [ 1; 2; 4; 8; 16; 32 ]
      in
      let rec draw () =
        let n = Int64.logand (random_bits rt at rng) mask in
        if Int64.unsigned_compare n most > 0 then draw () else Int64.add first n
      in
      draw ()

let entries : entry list =
  [
    (* A clock other than a manual one reads the run's clock, so in a simulated run it reads
       simulated time (D0048). *)
    with_rt "Clock.now()" (fun rt ->
        A1
          (function
          | V.Handle (Manual_clock m) -> V.Instant m.now
          | _ -> V.Instant (Sched.now rt.st.sched)));
    (* Only the sleeping process waits; the others run meanwhile. *)
    rt_at "Clock.sleep(for:)" (fun rt at ->
        A2
          (fun clock d ->
            (match (clock, d) with
            | V.Handle (Manual_clock m), V.Duration ns ->
                Sched.no_wait rt ~at;
                Sched.sleep_manual rt ~at m (Num.add at m.now (Int64.max ns 0L))
            | _, V.Duration ns ->
                if Int64.compare ns 0L > 0 then Sched.no_wait rt ~at;
                Sched.sleep rt ns
            | _, v -> V.wrong "a Duration" v);
            V.Unit));
    with_rt "String.to_duration()" (fun rt ->
        A1
          (fun s ->
            V.of_option
              (Option.map
                 (fun ns -> V.Duration ns)
                 (read_duration ~charge:(Rt.work rt.st) (V.to_string s)))));
    pure "random.Random.seeded(_:)"
      (A1 (fun seed -> V.Handle (Seeded_random (Splitmix.make (V.to_int seed)))));
    rt_at "random.Random.int(in:)" (fun rt at ->
        A2 (fun rng range -> V.int64 (random_int rt at rng range)));
    (* A Float holds 53 bits. *)
    rt_at "random.Random.float()" (fun rt at ->
        A1
          (fun rng ->
            let bits = Int64.shift_right_logical (random_bits rt at rng) 11 in
            V.Float (Int64.to_float bits *. 0x1p-53)));
    rt_at "random.Random.string(length:from:)" (fun rt at ->
        A3
          (fun rng length _ ->
            let length =
              allocation_count rt at ~limit:Sys.max_string_length ~bytes:1.0 (V.to_int length)
            in
            (* A character takes 6 bits, so each draw makes ten. *)
            let bits = ref 0L in
            str
              (String.init length (fun i ->
                   if i mod 10 = 0 then bits := random_bits rt at rng;
                   let c = url_safe.[Int64.to_int !bits land 63] in
                   bits := Int64.shift_right_logical !bits 6;
                   c))));
    pure "Fs.dir(_:)"
      (A2 (fun _ path -> V.Handle (Dir { path = V.to_string path; writable = true })));
    with_rt "fs.Dir[ReadWrite].create()" (fun rt ->
        A1
          (fun d ->
            let path = writable_dir "create" d in
            match rt.st.files.make_dir path with
            | () -> V.ok V.Unit
            | exception Files.Refused why -> V.err (refused path ~dir:path why)));
    pure "fs.Dir.read_only()"
      (A1
         (fun d ->
           let path, _ = dir_of d in
           V.Handle (Dir { path; writable = false })));
    with_rt "fs.Dir.read(_:)" (fun rt ->
        A2
          (fun d name ->
            at_name d name (fun path name ->
                let text = rt.st.files.read path name in
                if Utf8.valid text then V.Str text
                else raise (Files.Refused (Because "it is not UTF-8 text")))));
    with_rt "fs.Dir.read_bytes(_:)" (fun rt ->
        A2 (fun d name -> at_name d name (fun path name -> V.Bytes (rt.st.files.read path name))));
    with_rt "fs.Dir.list(_:)" (fun rt ->
        A2
          (fun d name ->
            at_name d name (fun path name ->
                V.of_list (List.map entry_value (rt.st.files.list path name)))));
    with_rt "fs.Dir[ReadWrite].write(_:text:)"
      (changing "write" (fun (files : Files.t) -> files.write));
    with_rt "fs.Dir[ReadWrite].write(_:bytes:)"
      (changing "write" (fun (files : Files.t) -> files.write));
    with_rt "fs.Dir[ReadWrite].append(_:text:)"
      (changing "append" (fun (files : Files.t) -> files.append));
    pure "Vars.get(_:)"
      (A2
         (fun _ name ->
           V.of_option
             (Option.map (fun v -> str (Utf8.repaired v)) (Sys.getenv_opt (V.to_string name)))));
  ]
