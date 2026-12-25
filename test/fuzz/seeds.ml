(* The programs that Mutate changes: the examples, and those the cram tests and the error pages
   show, which between them use every feature. *)

let read path = In_channel.with_open_bin path In_channel.input_all

let files dir suffix =
  Sys.readdir dir |> Array.to_list
  |> List.filter (fun name -> Filename.check_suffix name suffix)
  |> List.sort compare
  |> List.map (fun name -> read (Filename.concat dir name))

(* The texts between a line that [opens] and the next that [closes], each line through [strip]. *)
let blocks ~opens ~closes ~strip text =
  let finish lines = String.concat "\n" (List.rev lines) ^ "\n" in
  let step (found, inside) line =
    match inside with
    | None -> (found, if opens line then Some [] else None)
    | Some lines when closes line -> (finish lines :: found, None)
    | Some lines -> (found, Some (strip line :: lines))
  in
  let found, _ = List.fold_left step ([], None) (String.split_on_char '\n' text) in
  List.rev found

let in_cram =
  let strip line =
    let n = String.length line in
    if n >= 4 then String.sub line 4 (n - 4) else ""
  in
  blocks ~strip
    ~opens:(fun line ->
      String.starts_with ~prefix:"  $ cat >" line && String.ends_with ~suffix:".mori <<'MORI'" line)
    ~closes:(( = ) "  > MORI")

let in_page = blocks ~strip:Fun.id ~opens:(( = ) "```mori") ~closes:(( = ) "```")

type t = { programs : string array; fns : Typed.fn array  (** the prelude's *) }

let prelude ~root =
  let text = read (Filename.concat root "stdlib/prelude.mori") in
  let src = Mori_diag.Source.make ~id:0 ~path:"prelude.mori" text in
  Typed.functions (Mori_syntax.Parser.parse src).file

(** Every program, given the repository's root. *)
let all ~root =
  let at = Filename.concat root in
  files (at "examples") ".mori"
  @ List.concat_map in_cram (files (at "test/cram") ".t")
  @ List.concat_map in_page (files (at "docs/errors") ".md")
  |> List.sort_uniq compare |> Array.of_list
  |> fun programs -> { programs; fns = prelude ~root }
