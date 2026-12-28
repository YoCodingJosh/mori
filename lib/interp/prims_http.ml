(* std/http's primitives (D0050, D0092), and `Net.only`.

   A server listens on the loopback address, so its `Net` must reach `localhost`. Its own
   process accepts connections, and each connection gets a process of its own, which reads
   one request, calls the handler, sends the answer and closes the connection. A handler
   that crashes ends only its request's process: the crash is reported as an actor's is,
   and the client gets 500 Internal Server Error.

   A client is a record in std/http, of the `Net` it was made from and its headers. Its request runs in the caller's process, which
   waits while others run, and fails with `NotAllowed` before anything is sent to a host the
   `Net` does not reach. A timeout covers the whole exchange, from looking up the host to
   the last byte of the answer.

   The network's timing is real, so a simulated run, which must replay exactly from its seed,
   cannot use it (D0083). *)

open Prim
module V = Value
module W = Http_wire

(** {1 Values} *)

let status code = V.Record { type_name = "Status"; fields = [| V.Int code |]; floats = [] }

let header_list headers =
  V.of_list
    (List.map
       (fun (k, v) -> V.Tuple [| V.Str (Utf8.repaired k); V.Str (Utf8.repaired v) |])
       headers)

let headers_of headers =
  Array.to_list
    (Array.map
       (fun h ->
         match V.elements 2 h with
         | [| k; v |] -> (V.to_string k, V.to_string v)
         | _ -> Mori_diag.Ice.fail "Prims_http: a header is not a pair")
       (V.to_list headers))

let response ~code ~headers body =
  V.Record
    {
      type_name = "Response";
      fields = [| status code; header_list headers; V.Bytes body |];
      floats = [];
    }

let text_type = ("Content-Type", "text/plain; charset=utf-8")
let json_type = ("Content-Type", "application/json")

(* A text answer whose body is its reason phrase, as the runtime's own answers are. *)
let plain code = response ~code ~headers:[ text_type ] (Option.value (W.reason code) ~default:"")

let wire_of_plain code =
  { W.code; fields = [ text_type ]; text = Option.value (W.reason code) ~default:"" }

(* std/http's Error, numbered as std/http declares it. *)
let timed_out ns = V.Con { tag = 0; name = "TimedOut"; args = [| V.Duration ns |] }
let not_allowed host = V.Con { tag = 1; name = "NotAllowed"; args = [| V.Str host |] }
let failed why = V.Con { tag = 2; name = "Failed"; args = [| V.Str why |] }

(* std/http's Method, numbered as std/http declares it. A server receives whatever method a
   client sends; one outside the list is `Other`, in capitals (D0050). *)
let method_value name =
  let name = String.uppercase_ascii name in
  let known = [ "GET"; "POST"; "PUT"; "PATCH"; "DELETE"; "HEAD"; "OPTIONS" ] in
  match List.find_index (String.equal name) known with
  | Some tag ->
      V.Con { tag; name = String.capitalize_ascii (String.lowercase_ascii name); args = [||] }
  | None -> V.Con { tag = 7; name = "Other"; args = [| V.Str name |] }

let request_value (r : W.request) =
  V.Record
    {
      type_name = "Request";
      fields = [| method_value r.meth; V.Str r.path; header_list r.fields; V.Bytes r.body |];
      floats = [];
    }

(* A handler's [Response] as the wire carries it, or why it cannot go. *)
let wire_of_response = function
  | V.Record
      { type_name = "Response"; fields = [| Record { fields = [| code |]; _ }; headers; body |]; _ }
    ->
      let code = Int64.to_int (V.to_int code) in
      let answer = { W.code; fields = headers_of headers; text = Prims_bytes.bytes body } in
      Option.fold (W.unsendable answer) ~none:(Ok answer) ~some:(fun why ->
          Error ("the handler's answer has " ^ why))
  | v -> V.wrong "a Response" v

let response_of_wire (r : W.response) = response ~code:r.code ~headers:r.fields r.text

(** {1 Reach} *)

let net_of = function V.Handle (Net n) -> n | v -> V.wrong "a Net" v

let reaches (n : V.net) host =
  match n.hosts with None -> true | Some hosts -> List.mem (String.lowercase_ascii host) hosts

(* A `Net` that reaches only [hosts], and only those [n] reached already. *)
let only (n : V.net) hosts =
  let hosts = List.map String.lowercase_ascii hosts in
  V.Handle (Net { hosts = Some (List.filter (reaches n) hosts) })

let refuse_simulated (rt : Rt.t) ~at what =
  if Proc.simulated rt.st.sched then
    V.crash at
      "%s cannot run in a simulated run: the network's timing is real, so a seed could not replay \
       it"
      what

(** {1 Serving} *)

(* How long a client has to send its request, and may go without taking any of its answer, in
   nanoseconds (D0163). *)
let patience = 10_000_000_000L

(* How many connections a server holds at once: three quarters of 256, the lowest default limit on
   descriptors among the systems Mori runs on, and well within what `select` can take (D0163). *)
let max_open = 192

(* How long a server with no room for another connection waits before it looks again. *)
let no_room_pause = 10_000_000L

type server = {
  listener : Proc.socket;
  port : int;
  mutable open_ : int;  (** the connections it holds *)
  mutable failure : string option;  (** why it stopped serving, if it was not stopped *)
  mutable waiting : (unit -> unit) list;  (** what wakes the processes in `Server.listen` *)
}

(* One request a server answers. *)
type request = {
  server : server;
  mutable socket : Proc.socket option;  (** none only until its process has been made *)
  mutable asked : W.request option;  (** once all of it has arrived *)
  mutable answering : bool;  (** some of an answer may have gone out *)
}

let request_heading rq =
  match rq.asked with
  | Some r -> Printf.sprintf "crash handling %s %s" r.meth r.path
  | None -> "crash answering a request"

(* The request is over, whether it was answered, crashed, or was ended by a link (D0163). One that a
   link ended before it answered gets 500, as a crash does. This cannot wait for the client, so it
   tries once: the answer is short, and nothing else has been sent, so it fits. *)
let request_ended s rq () =
  rq.server.open_ <- rq.server.open_ - 1;
  Option.iter
    (fun socket ->
      if not rq.answering then Sockets.send_now socket (W.response_text (wire_of_plain 500));
      Sched.close_socket s socket)
    rq.socket

(* The answer to one request, from the handler, or 500 if it crashed, and how that ends the request's
   process. *)
let handle (rt : Rt.t) handler rq (r : W.request) =
  let report message = Life.report rt (Printf.sprintf "%s: %s\n" (request_heading rq) message) in
  match Rt.catching rt (fun () -> Rt.call rt handler [| request_value r |]) with
  | Error c ->
      report (Trace.report ~position:(Rt.where rt.st) ~bottom:Main c);
      (wire_of_plain 500, V.Crashed c.message)
  | Ok v -> (
      match wire_of_response v with
      | Ok w -> (w, Finished)
      | Error why ->
          report why;
          (wire_of_plain 500, Finished))

(* A request's process: reads the request on [socket] and answers it, and has then finished, so it
   leaves alive what its handler linked to (D0178). A client that goes away gets nothing. *)
let answer (rt : Rt.t) handler rq socket =
  let s = rt.st.sched in
  let complete text ~ended:_ =
    match W.read_request text with
    | Ok r -> Ok (Option.map (fun r -> `Request r) r)
    | Error code -> Ok (Some (`Refuse code))
  in
  let send w =
    rq.answering <- true;
    ignore (Sockets.send ~patience s socket (W.response_text w) ~deadline:None)
  in
  let deadline = Some (Int64.add (Sched.now s) patience) in
  match Sockets.receive s socket ~deadline ~complete with
  | Error Timed_out ->
      send (wire_of_plain 408);
      V.Finished
  | Error (Failed _) ->
      rq.answering <- true;
      Finished
  | Ok (`Refuse code) ->
      send (wire_of_plain code);
      Finished
  | Ok (`Request r) ->
      rq.asked <- Some r;
      let w, reason = handle rt handler rq r in
      send w;
      reason

(* The server's process: accepts each connection and starts a process to answer it, until the
   server stops or the system refuses to accept. With no room for another, it leaves the next one
   waiting until there is. *)
let serve (rt : Rt.t) (sv : server) handler =
  let s = rt.st.sched in
  let rec loop () =
    let next = if sv.open_ >= max_open then Ok `No_room else Sockets.accept s sv.listener in
    match next with
    | Ok `Closed -> ()
    | Ok `No_room ->
        Sched.sleep rt no_room_pause;
        if not sv.listener.closed then loop ()
    | Ok (`Connection fd) ->
        let rq = { server = sv; socket = None; asked = None; answering = false } in
        let job : Proc.job =
          { heading = (fun () -> request_heading rq); over = request_ended s rq }
        in
        let p =
          Life.start_process rt ~name:"request" job (fun () ->
              match rq.socket with
              | Some socket -> answer rt handler rq socket
              | None -> Mori_diag.Ice.fail "Prims_http.serve: a request runs before it has a socket")
        in
        rq.socket <- Some (Sched.hold s p fd);
        sv.open_ <- sv.open_ + 1;
        loop ()
    | Error why ->
        sv.failure <-
          Some
            (Printf.sprintf "the server on port %d stopped accepting connections: %s" sv.port why);
        Sched.close_socket s sv.listener
  in
  loop ();
  let waiting = sv.waiting in
  sv.waiting <- [];
  List.iter (fun wake -> wake ()) waiting

(* Starts serving [handler] on [port], or says why it cannot. *)
let start (rt : Rt.t) ~at net port handler =
  refuse_simulated rt ~at "a server";
  let s = rt.st.sched in
  let port = V.to_int port in
  if not (reaches (net_of net) "localhost") then Error (not_allowed "localhost")
  else if Int64.compare port 0L < 0 || Int64.compare port 65535L > 0 then
    Error (failed (Printf.sprintf "%Ld is not a port: ports run from 0 to 65535" port))
  else
    let server = ref None in
    let acceptor =
      Life.start_process rt ~name:"server"
        { heading = (fun () -> "crash serving"); over = ignore }
        (fun () ->
          Option.iter (fun sv -> serve rt sv handler) !server;
          Finished)
    in
    let listening =
      match rt.st.offline with
      | Some why -> Error why
      | None -> Sockets.listen s ~holder:acceptor (Int64.to_int port)
    in
    match listening with
    | Error why -> Error (failed why)
    | Ok (listener, port) ->
        let sv = { listener; port; open_ = 0; failure = None; waiting = [] } in
        server := Some sv;
        let stop () = Sched.close_socket s listener in
        Ok (sv, V.Handle (Server { serving = acceptor.self; port; stop }))

let server_of = function V.Handle (Server sv) -> sv | v -> V.wrong "a Server" v

(* Serves until the server can serve no more, which only the system's refusal causes. *)
let listen (rt : Rt.t) ~at net port handler =
  match start rt ~at net port handler with
  | Error e -> V.err e
  | Ok (sv, _) -> (
      Effect.perform (Proc.Suspend (fun wake -> sv.waiting <- wake :: sv.waiting));
      match sv.failure with Some why -> V.err (failed why) | None -> V.ok V.Unit)

(** {1 Requests} *)

(* Sends one request and reads its answer, within [timeout] nanoseconds if one is given. *)
let fetch (rt : Rt.t) ~at net ~meth url ~headers ~body ~timeout =
  refuse_simulated rt ~at "a request";
  let s = rt.st.sched in
  let url = V.to_string url in
  match W.target url with
  | _ when not (W.valid_url url) ->
      V.err (failed "a URL cannot have a space or a control character")
  | Error why -> V.err (failed (Printf.sprintf "`%s` %s" url why))
  | Ok t when not (reaches (net_of net) t.host) -> V.err (not_allowed t.host)
  | Ok _ when Option.is_some (W.unsendable_headers headers) ->
      V.err (failed ("a request cannot have " ^ Option.get (W.unsendable_headers headers)))
  | Ok t -> (
      let place = Printf.sprintf "%s:%d" t.host t.port in
      let deadline = Option.map (fun ns -> Int64.add (Sched.now s) ns) timeout in
      let exchange socket =
        match Sockets.send s socket (W.request_text ~meth t ~headers ~body) ~deadline with
        | Error (Failed why) ->
            Error (Sockets.Failed (Printf.sprintf "could not send to %s: %s" place why))
        | Error Timed_out -> Error Timed_out
        | Ok () -> (
            match Sockets.receive s socket ~deadline ~complete:W.read_response with
            | Error (Failed why) ->
                Error (Sockets.Failed (Printf.sprintf "the answer from %s %s" place why))
            | (Error Timed_out | Ok _) as r -> r)
      in
      let outcome =
        let connected =
          match rt.st.offline with
          | Some why -> Error (Sockets.Failed why)
          | None -> Sockets.connect s ~host:t.host ~port:t.port ~deadline
        in
        match connected with
        | Error e -> Error e
        | Ok socket ->
            Fun.protect ~finally:(fun () -> Sched.close_socket s socket) (fun () -> exchange socket)
      in
      match (outcome, timeout) with
      | Ok r, _ -> V.ok (response_of_wire r)
      | Error Timed_out, Some ns -> V.err (timed_out ns)
      | Error Timed_out, None -> Mori_diag.Ice.fail "Prims_http.fetch: timed out with no deadline"
      | Error (Failed why), _ -> V.err (failed why))

let duration = function V.Duration ns -> ns | v -> V.wrong "a Duration" v
let result = function Ok v -> V.ok v | Error e -> V.err e

let entries : entry list =
  [
    pure "Net.only(hosts:)"
      (A2 (fun n hosts -> only (net_of n) (Array.to_list (Array.map V.to_string (V.to_list hosts)))));
    pure "http.reason(_:)"
      (A1 (fun code -> V.of_option (Option.map str (W.reason (Int64.to_int (V.to_int code))))));
    (* Responses. *)
    with_rt "http.Response.created(json:)" (fun rt ->
        A2 (fun d v -> response ~code:201 ~headers:[ json_type ] (Prims_json.encode rt d v)));
    pure "http.Response.redirect(_:)"
      (A1 (fun url -> response ~code:302 ~headers:[ ("Location", Prims_sigils.text_of url) ] ""));
    pure "http.Response.not_found()" (A0 (fun () -> plain 404));
    pure "http.Response.text(_:)"
      (A1 (fun body -> response ~code:200 ~headers:[ text_type ] (V.to_string body)));
    at "http.Response.text(_:status:)" (fun at ->
        A2
          (fun body code ->
            let code = V.to_int code in
            if Int64.compare code 100L < 0 || Int64.compare code 599L > 0 then
              V.crash at "%Ld is not an HTTP status: statuses run from 100 to 599" code;
            response ~code:(Int64.to_int code) ~headers:[ text_type ] (V.to_string body)));
    with_rt "http.Response.from_result(_:)" (fun rt ->
        A2
          (fun d r ->
            match (r, d) with
            | V.Con { tag = 0; args = [| ok |]; _ }, _ -> ok
            | V.Con { tag = 1; args = [| e |]; _ }, V.Tuple [| into_response |] ->
                Rt.call rt into_response [| e |]
            | V.Con _, _ -> V.wrong "an IntoResponse dictionary" d
            | _ -> V.wrong "a Result" r));
    (* `derive(IntoResponse)`'s answer, given its text (Derive). *)
    pure "http.bad_request"
      (A1 (fun text -> response ~code:400 ~headers:[ text_type ] (V.to_string text)));
    (* Servers. *)
    rt_at "http.Server.start(_:port:handler:)" (fun rt at ->
        A3 (fun net port handler -> result (Result.map snd (start rt ~at net port handler))));
    rt_at "http.Server.listen(_:port:handler:)" (fun rt at -> A3 (listen rt ~at));
    pure "http.Server.port()" (A1 (fun sv -> int (server_of sv).port));
    pure "http.Server.stop()"
      (A1
         (fun sv ->
           (server_of sv).stop ();
           V.Unit));
    (* Clients. *)
    rt_at "http.request(_:_:_:headers:body:timeout:)" (fun rt at ->
        An
          (function
          | [| net; meth; url; headers; body; timeout |] ->
              let timeout =
                match timeout with
                | V.Con { tag = 0; args = [| d |]; _ } -> Some (duration d)
                | _ -> None
              in
              fetch rt ~at net ~meth:(V.to_string meth) url ~headers:(headers_of headers)
                ~body:(Prims_bytes.bytes body) ~timeout
          | _ -> Mori_diag.Ice.fail "Prims_http: a request has six arguments"));
  ]
