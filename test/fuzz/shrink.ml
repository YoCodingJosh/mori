(* Makes a program that raises smaller while it still raises the same way: fewer lines, then fewer
   tokens, taking out ever shorter runs of them. *)

open Mori_diag
open Mori_syntax

(* Takes runs of [parts] out for as long as what is left is still [bad]. *)
let without ~bad ~join parts =
  let rec pass size parts =
    if size = 0 then parts
    else
      let rec at i parts =
        if i >= List.length parts then parts
        else
          let fewer = List.filteri (fun j _ -> j < i || j >= i + size) parts in
          if bad (join fewer) then at i fewer else at (i + size) parts
      in
      let smaller = at 0 parts in
      pass (if List.length smaller < List.length parts && size = 1 then 1 else size / 2) smaller
  in
  pass (max 1 (List.length parts / 2)) parts

(* [text] as pieces that end where its tokens do. *)
let pieces text =
  let { Parser.tokens; _ } = Parser.parse (Source.make ~id:0 ~path:"main.mori" text) in
  let cut (from, found) (t : Token.t) =
    if t.span.stop > from then (t.span.stop, String.sub text from (t.span.stop - from) :: found)
    else (from, found)
  in
  let from, found = List.fold_left cut (0, []) tokens in
  List.rev (String.sub text from (String.length text - from) :: found)

let program ~bad text =
  let lines = without ~bad ~join:(String.concat "\n") (String.split_on_char '\n' text) in
  String.concat "" (without ~bad ~join:(String.concat "") (pieces (String.concat "\n" lines)))
