(* The `file:` URIs that name documents, and the paths they stand for. *)

let hex = "0123456789ABCDEF"

let plain = function
  | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '/' | '-' | '_' | '.' | '~' -> true
  | _ -> false

let of_path path =
  let b = Buffer.create (String.length path + 16) in
  Buffer.add_string b "file://";
  String.iter
    (fun c ->
      if plain c then Buffer.add_char b c
      else begin
        Buffer.add_char b '%';
        Buffer.add_char b hex.[Char.code c lsr 4];
        Buffer.add_char b hex.[Char.code c land 15]
      end)
    path;
  Buffer.contents b

let decode text =
  let b = Buffer.create (String.length text) in
  let rec go i =
    if i < String.length text then
      let byte =
        if text.[i] = '%' && i + 2 < String.length text then
          int_of_string_opt ("0x" ^ String.sub text (i + 1) 2)
        else None
      in
      match byte with
      | Some byte ->
          Buffer.add_char b (Char.chr byte);
          go (i + 3)
      | None ->
          Buffer.add_char b text.[i];
          go (i + 1)
  in
  go 0;
  Buffer.contents b

(** The path of a `file:` URI; [None] for any other, such as an editor's unsaved document. *)
let to_path uri =
  let prefix = "file://" in
  if not (String.starts_with ~prefix uri) then None
  else
    let rest = String.sub uri 7 (String.length uri - 7) in
    (* A host, such as `localhost`, may come before the path. *)
    Option.map
      (fun slash -> decode (String.sub rest slash (String.length rest - slash)))
      (String.index_opt rest '/')
