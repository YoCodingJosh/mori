(* HTTP/1.1 as std/http sends and reads it (D0050, D0092): one request per connection, which
   the server closes after its answer, so a message's body runs to its `Content-Length`,
   or, in an answer without one, to the end of the connection. Nothing here touches a
   socket, so it can be tested on text alone.

   Header names keep the case they were sent in; a lookup ignores case. *)

(** The standard reason phrase for a status code (RFC 9110), if it has one. *)
let reason = function
  | 100 -> Some "Continue"
  | 101 -> Some "Switching Protocols"
  | 200 -> Some "OK"
  | 201 -> Some "Created"
  | 202 -> Some "Accepted"
  | 204 -> Some "No Content"
  | 301 -> Some "Moved Permanently"
  | 302 -> Some "Found"
  | 303 -> Some "See Other"
  | 304 -> Some "Not Modified"
  | 307 -> Some "Temporary Redirect"
  | 308 -> Some "Permanent Redirect"
  | 400 -> Some "Bad Request"
  | 401 -> Some "Unauthorized"
  | 403 -> Some "Forbidden"
  | 404 -> Some "Not Found"
  | 405 -> Some "Method Not Allowed"
  | 408 -> Some "Request Timeout"
  | 409 -> Some "Conflict"
  | 410 -> Some "Gone"
  | 411 -> Some "Length Required"
  | 413 -> Some "Content Too Large"
  | 415 -> Some "Unsupported Media Type"
  | 422 -> Some "Unprocessable Content"
  | 429 -> Some "Too Many Requests"
  | 431 -> Some "Request Header Fields Too Large"
  | 500 -> Some "Internal Server Error"
  | 501 -> Some "Not Implemented"
  | 502 -> Some "Bad Gateway"
  | 503 -> Some "Service Unavailable"
  | 504 -> Some "Gateway Timeout"
  | 505 -> Some "HTTP Version Not Supported"
  | _ -> None

(** Whether [code] can go on the wire: three digits, from 100 to 599. *)
let valid_status code = code >= 100 && code <= 599

(** {1 Text that keeps to its line}

    A message's head is lines, so text from a program that held a line break could end its line and
    begin another. It is refused before it is sent (D0162). *)

let control c = c < ' ' || c = '\127'

(** Whether a request line can carry [url]: it has no space and no control character. *)
let valid_url url = not (String.exists (fun c -> c = ' ' || control c) url)

(* RFC 9110's tchar. *)
let token_char = function
  | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' -> true
  | '!' | '#' | '$' | '%' | '&' | '\'' | '*' | '+' | '-' | '.' | '^' | '_' | '`' | '|' | '~' -> true
  | _ -> false

(** Whether a header can be called [name]: an HTTP token. *)
let valid_name name = name <> "" && String.for_all token_char name

(** Whether a header can have [value]: a tab is the only control character it may hold. *)
let valid_value value = not (String.exists (fun c -> control c && c <> '\t') value)

(** {1 URLs} *)

type target = {
  host : string;  (** in lowercase, without an IPv6 address's brackets *)
  port : int;
  path : string;  (** the path and query, which the request line carries; at least [/] *)
}
(** Where a client sends a request. *)

let lowercase_prefix ~prefix s =
  String.length s >= String.length prefix
  && String.lowercase_ascii (String.sub s 0 (String.length prefix)) = prefix

let all_digits s = s <> "" && String.for_all (fun c -> c >= '0' && c <= '9') s

(* The host and port of an authority, [host], [host:port], [[v6]] or [[v6]:port]. *)
let host_and_port authority =
  let port_of text =
    if all_digits text && String.length text <= 5 && int_of_string text <= 65535 then
      Some (int_of_string text)
    else None
  in
  if String.starts_with ~prefix:"[" authority then
    match String.index_opt authority ']' with
    | None -> None
    | Some close -> (
        let host = String.sub authority 1 (close - 1) in
        match String.sub authority (close + 1) (String.length authority - close - 1) with
        | "" -> Some (host, 80)
        | rest when String.starts_with ~prefix:":" rest ->
            Option.map (fun p -> (host, p)) (port_of (String.sub rest 1 (String.length rest - 1)))
        | _ -> None)
  else
    match String.rindex_opt authority ':' with
    | None -> Some (authority, 80)
    | Some i ->
        Option.map
          (fun p -> (String.sub authority 0 i, p))
          (port_of (String.sub authority (i + 1) (String.length authority - i - 1)))

(** Where an [http://] URL points, or why it is not one a client can reach: the reason reads after
    the URL in quotes, as in "`ftp://x` is not an http URL". *)
let target url =
  let not_http = Error "is not an http URL" in
  if lowercase_prefix ~prefix:"https://" url then
    Error "needs TLS, which std/http does not have yet"
  else if not (lowercase_prefix ~prefix:"http://" url) then not_http
  else
    let rest = String.sub url 7 (String.length url - 7) in
    let rest =
      match String.index_opt rest '#' with Some i -> String.sub rest 0 i | None -> rest
    in
    let split =
      match (String.index_opt rest '/', String.index_opt rest '?') with
      | Some a, Some b -> Some (Int.min a b)
      | (Some _ as i), None | None, (Some _ as i) -> i
      | None, None -> None
    in
    let authority, path =
      match split with
      | Some i -> (String.sub rest 0 i, String.sub rest i (String.length rest - i))
      | None -> (rest, "")
    in
    let path = if path = "" || path.[0] = '?' then "/" ^ path else path in
    if String.contains authority '@' then Error "has a user name, which std/http does not send"
    else
      match host_and_port authority with
      | Some (host, port) when host <> "" -> Ok { host = String.lowercase_ascii host; port; path }
      | Some _ | None -> not_http

(** The [Host] header's value for [t]. *)
let host_header (t : target) =
  let host = if String.contains t.host ':' then "[" ^ t.host ^ "]" else t.host in
  if t.port = 80 then host else Printf.sprintf "%s:%d" host t.port

(** {1 Messages} *)

type head = {
  first : string;  (** the request line or the status line *)
  headers : (string * string) list;  (** in order, names as sent, values trimmed *)
  body_start : int;  (** where the body starts in the text read *)
}

(** How long a message's head may be before the server refuses it. *)
let max_head = 65_536

(** How long a request's body may be before the server refuses it. *)
let max_body = 16 * 1024 * 1024

(* Where the blank line that ends a head finishes, after its CRLF or bare LF. *)
let head_end text =
  let n = String.length text in
  let rec go i =
    if i >= n then None
    else if text.[i] = '\n' then
      if i + 1 < n && text.[i + 1] = '\n' then Some (i + 2)
      else if i + 2 < n && text.[i + 1] = '\r' && text.[i + 2] = '\n' then Some (i + 3)
      else go (i + 1)
    else go (i + 1)
  in
  go 0

let trim_cr line =
  if String.ends_with ~suffix:"\r" line then String.sub line 0 (String.length line - 1) else line

(* A header's value without the spaces and tabs around it, which are not part of it. *)
let trim_value value =
  let blank c = c = ' ' || c = '\t' in
  let rec first i = if i < String.length value && blank value.[i] then first (i + 1) else i in
  let rec last i = if i > 0 && blank value.[i - 1] then last (i - 1) else i in
  let from = first 0 in
  String.sub value from (Int.max from (last (String.length value)) - from)

(** The head at the start of [text], once all of it has arrived: [Ok None] until then. *)
let read_head text =
  match head_end text with
  | None -> if String.length text > max_head then Error `Too_large else Ok None
  | Some body_start -> (
      let lines =
        String.split_on_char '\n' (String.sub text 0 body_start)
        |> List.map trim_cr
        |> List.filter (fun l -> l <> "")
      in
      match lines with
      | [] -> Error `Malformed
      | first :: fields ->
          let field line =
            match String.index_opt line ':' with
            | Some i when i > 0 ->
                Some
                  ( String.sub line 0 i,
                    trim_value (String.sub line (i + 1) (String.length line - i - 1)) )
            | Some _ | None -> None
          in
          let headers = List.map field fields in
          if List.mem None headers then Error `Malformed
          else Ok (Some { first; headers = List.filter_map Fun.id headers; body_start }))

(** The value of the first header called [name], in any case. *)
let header headers name =
  let name = String.lowercase_ascii name in
  List.find_map (fun (k, v) -> if String.lowercase_ascii k = name then Some v else None) headers

(** The body's length as [Content-Length] gives it: [Ok None] when the head has none. One that is
    repeated counts once, and two that differ are malformed, since what reads the message next could
    go by the other. *)
let content_length headers =
  let named (name, _) = String.lowercase_ascii name = "content-length" in
  match List.filter named headers with
  | [] -> Ok None
  | (_, v) :: others
    when all_digits v && String.length v <= 15 && List.for_all (fun (_, w) -> w = v) others ->
      Ok (Some (int_of_string v))
  | _ :: _ -> Error `Malformed

(** {1 Requests} *)

type request = { meth : string; path : string; fields : (string * string) list; body : string }

(** What a server makes of the text read so far: a whole request, a request still arriving, or an
    answer to refuse it with. *)
let read_request text =
  match read_head text with
  | Error `Too_large -> Error 431
  | Error `Malformed -> Error 400
  | Ok None -> Ok None
  | Ok (Some h) -> (
      match String.split_on_char ' ' h.first with
      | [ meth; path; version ]
        when valid_name meth && path <> "" && valid_url path && Utf8.valid path
             && List.for_all (fun (k, v) -> valid_name k && valid_value v) h.headers
             && lowercase_prefix ~prefix:"http/1." version -> (
          if Option.is_some (header h.headers "transfer-encoding") then Error 501
          else
            match content_length h.headers with
            | Error `Malformed -> Error 400
            | Ok (Some n) when n > max_body -> Error 413
            | Ok length ->
                let length = Option.value length ~default:0 in
                if String.length text - h.body_start < length then Ok None
                else
                  Ok
                    (Some
                       {
                         meth;
                         path;
                         fields = h.headers;
                         body = String.sub text h.body_start length;
                       }))
      | _ -> Error 400)

(** {1 Responses} *)

type response = { code : int; fields : (string * string) list; text : string }

(* Headers the sender of a message sets itself, which a handler's own are not allowed to
   repeat. *)
let framing = [ "content-length"; "connection"; "transfer-encoding" ]
let is_framing name = List.mem (String.lowercase_ascii name) framing

(* Why [fields] cannot go in a message, besides those that [own] says its sender sets itself. *)
let bad_field ~own fields =
  List.find_map
    (fun (name, value) ->
      if own name then None
      else if not (valid_name name) then Some "a header whose name is not an HTTP token"
      else if not (valid_value value) then
        Some (Printf.sprintf "a control character in its %s header" name)
      else None)
    fields

(* The headers that a client sets itself. *)
let clients_own name = is_framing name || String.lowercase_ascii name = "host"

(** Why a request with [headers] cannot go on the wire, as a clause after "a request cannot have".
*)
let unsendable_headers headers = bad_field ~own:clients_own headers

(** A request as a client sends it, asking the server to close the connection after its answer. *)
let request_text ~meth (t : target) ~headers ~body =
  let b = Buffer.create (256 + String.length body) in
  Printf.bprintf b "%s %s HTTP/1.1\r\nHost: %s\r\n" meth t.path (host_header t);
  List.iter (fun (k, v) -> if not (clients_own k) then Printf.bprintf b "%s: %s\r\n" k v) headers;
  Printf.bprintf b "Content-Length: %d\r\nConnection: close\r\n\r\n" (String.length body);
  Buffer.add_string b body;
  Buffer.contents b

(** Why [r] cannot go on the wire, as a clause that reads after "the handler's answer has", if it
    cannot. *)
let unsendable (r : response) =
  if not (valid_status r.code) then
    Some (Printf.sprintf "status %d, but statuses run from 100 to 599" r.code)
  else bad_field ~own:is_framing r.fields

(** A response as a server sends it, closing the connection after it. *)
let response_text (r : response) =
  let b = Buffer.create (256 + String.length r.text) in
  Printf.bprintf b "HTTP/1.1 %d %s\r\n" r.code (Option.value (reason r.code) ~default:"");
  List.iter (fun (k, v) -> if not (is_framing k) then Printf.bprintf b "%s: %s\r\n" k v) r.fields;
  Printf.bprintf b "Content-Length: %d\r\nConnection: close\r\n\r\n" (String.length r.text);
  Buffer.add_string b r.text;
  Buffer.contents b

(* The status code of a status line, [HTTP/1.1 404 Not Found]. *)
let status_code line =
  match String.split_on_char ' ' line with
  | version :: code :: _ when lowercase_prefix ~prefix:"http/1." version && all_digits code ->
      let code = int_of_string code in
      if String.length (string_of_int code) = 3 then Some code else None
  | _ -> None

(** What a client makes of the text read so far, once [ended] says whether the server has closed the
    connection: a whole response, one still arriving, or why it is not HTTP. *)
let read_response text ~ended =
  let malformed = Error "is not an HTTP response" in
  match read_head text with
  | Error `Too_large -> Error "has a head too long to read"
  | Error `Malformed -> malformed
  | Ok None -> if ended then malformed else Ok None
  | Ok (Some h) -> (
      match status_code h.first with
      | None -> malformed
      | Some code -> (
          if Option.is_some (header h.headers "transfer-encoding") then
            Error "sends its body in chunks, which std/http does not read yet"
          else
            let arrived = String.length text - h.body_start in
            match content_length h.headers with
            | Error `Malformed -> malformed
            | Ok (Some n) when arrived >= n ->
                Ok (Some { code; fields = h.headers; text = String.sub text h.body_start n })
            | Ok (Some _) -> if ended then Error "ended before its body did" else Ok None
            | Ok None ->
                if ended then
                  Ok
                    (Some { code; fields = h.headers; text = String.sub text h.body_start arrived })
                else Ok None))
