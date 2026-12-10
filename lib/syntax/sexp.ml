(* S-expressions, the form `mori parse` prints a syntax tree in. A list that fits in
   the margin prints on one line; otherwise its leading atoms stay on the first line
   and each other element gets a line of its own, indented by two spaces. *)

type t = Atom of string | List of t list

let margin = 100

let rec flat = function
  | Atom s -> s
  | List items -> "(" ^ String.concat " " (List.map flat items) ^ ")"

let rec layout buf ~indent t =
  let one_line = flat t in
  match t with
  | Atom s -> Buffer.add_string buf s
  | List _ when indent + String.length one_line <= margin -> Buffer.add_string buf one_line
  | List items ->
      (* Leading atoms share the first line while they fit in the margin. *)
      let rec leading acc width = function
        | Atom s :: rest when acc = [] || width + 1 + String.length s <= margin ->
            leading (s :: acc) (width + 1 + String.length s) rest
        | rest -> (List.rev acc, rest)
      in
      let heads, rest = leading [] (indent + 1) items in
      Buffer.add_char buf '(';
      Buffer.add_string buf (String.concat " " heads);
      List.iteri
        (fun i child ->
          if i > 0 || heads <> [] then begin
            Buffer.add_char buf '\n';
            Buffer.add_string buf (String.make (indent + 2) ' ')
          end;
          layout buf ~indent:(indent + 2) child)
        rest;
      Buffer.add_char buf ')'

let to_string t =
  let buf = Buffer.create 256 in
  layout buf ~indent:0 t;
  Buffer.contents buf

(** [s] in double quotes, with quotes, backslashes and control characters escaped and other text,
    such as 森, left as it is. *)
let quote s =
  let buf = Buffer.create (String.length s + 2) in
  Buffer.add_char buf '"';
  String.iter
    (function
      | '"' -> Buffer.add_string buf "\\\""
      | '\\' -> Buffer.add_string buf "\\\\"
      | '\n' -> Buffer.add_string buf "\\n"
      | '\t' -> Buffer.add_string buf "\\t"
      | '\r' -> Buffer.add_string buf "\\r"
      | c when Char.code c < 0x20 || Char.code c = 0x7F ->
          Buffer.add_string buf (Printf.sprintf "\\u{%x}" (Char.code c))
      | c -> Buffer.add_char buf c)
    s;
  Buffer.add_char buf '"';
  Buffer.contents buf
