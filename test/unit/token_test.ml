(* docs/grammar.md is the source of truth for syntax, so these tests read its keyword
   and operator lists and compare them with the lexer's tables. *)

open Mori_syntax

let grammar = In_channel.with_open_bin "../../docs/grammar.md" In_channel.input_all

(* The words of the first fenced block after [heading]. *)
let block_words heading =
  let lines = String.split_on_char '\n' grammar in
  let rec find = function
    | [] -> failwith ("no heading " ^ heading)
    | line :: rest when line = heading -> fence rest
    | _ :: rest -> find rest
  and fence = function
    | [] -> failwith "no block"
    | line :: rest when String.starts_with ~prefix:"```" line -> body [] rest
    | _ :: rest -> fence rest
  and body acc = function
    | [] -> failwith "unclosed block"
    | line :: _ when String.starts_with ~prefix:"```" line -> List.rev acc
    | line :: rest -> body (List.rev_append (String.split_on_char ' ' line) acc) rest
  in
  find lines |> List.filter (fun w -> w <> "")

let%expect_test "the lexer's keywords are the grammar's" =
  let ours = List.map Token.keyword_text Token.keywords in
  let theirs = block_words "### Keywords" in
  if List.sort compare ours <> List.sort compare theirs then
    Printf.printf "lexer: %s\ngrammar: %s\n" (String.concat " " ours) (String.concat " " theirs);
  List.iter
    (fun k ->
      if Token.keyword_of_string (Token.keyword_text k) <> Some k then
        print_endline ("no round trip for " ^ Token.keyword_text k))
    Token.keywords;
  [%expect {| |}]

let%expect_test "the lexer's operators are the grammar's" =
  let ours = List.map Token.punct_text Token.puncts_longest_first in
  let theirs = block_words "### Operators and punctuation" in
  if List.sort compare ours <> List.sort compare theirs then
    Printf.printf "lexer: %s\ngrammar: %s\n" (String.concat " " ours) (String.concat " " theirs);
  [%expect {| |}]
