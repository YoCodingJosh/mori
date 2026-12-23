(* Messages as the protocol frames them: a `Content-Length` header, a blank line, and that many
   bytes of JSON. *)

type input = { fd : Unix.file_descr; mutable held : string  (** read, but not yet used *) }

exception Broken of string
(** The stream does not hold messages, and there is no telling where the next one starts. *)

let input fd = { fd; held = "" }

(* Reads what has come, waiting for something. False at the end of the stream. *)
let fill input =
  let buffer = Bytes.create 65536 in
  match Unix.read input.fd buffer 0 (Bytes.length buffer) with
  | 0 -> false
  | n ->
      input.held <- input.held ^ Bytes.sub_string buffer 0 n;
      true
  | exception Unix.Unix_error (EINTR, _, _) -> true

(** Whether a message, or part of one, has already come. *)
let pending input =
  input.held <> ""
  ||
  match Unix.select [ input.fd ] [] [] 0. with
  | [], _, _ -> false
  | _ :: _, _, _ -> true
  | exception Unix.Unix_error (EINTR, _, _) -> false

let find_blank_line text =
  let rec search i =
    match String.index_from_opt text i '\r' with
    | Some i when i + 4 <= String.length text ->
        if String.sub text i 4 = "\r\n\r\n" then Some i else search (i + 1)
    | Some _ | None -> None
  in
  search 0

let content_length header =
  let length line =
    match String.index_opt line ':' with
    | Some colon when String.lowercase_ascii (String.sub line 0 colon) = "content-length" ->
        int_of_string_opt
          (String.trim (String.sub line (colon + 1) (String.length line - colon - 1)))
    | Some _ | None -> None
  in
  match List.find_map length (String.split_on_char '\n' header) with
  | Some n when n >= 0 -> n
  | Some _ | None -> raise (Broken "a message has no Content-Length")

(** The next message's JSON text, or [None] at the end of the stream. *)
let rec read input =
  match find_blank_line input.held with
  | None -> if fill input then read input else None
  | Some blank ->
      let length = content_length (String.sub input.held 0 blank) in
      let start = blank + 4 in
      let rec body () =
        if String.length input.held >= start + length then begin
          let text = String.sub input.held start length in
          let rest = start + length in
          input.held <- String.sub input.held rest (String.length input.held - rest);
          Some text
        end
        else if fill input then body ()
        else None
      in
      body ()

let write channel message =
  let text = Yojson.Safe.to_string message in
  Printf.fprintf channel "Content-Length: %d\r\n\r\n%s%!" (String.length text) text
