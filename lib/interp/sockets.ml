(* Sockets for std/http (D0092), over the system's, made non-blocking. An operation that
   would block suspends only the process that asked for it, until the scheduler's `select`
   says the socket is ready (Sched.wait_socket), so other processes run meanwhile: blocking
   IO inside cheap processes, with no async functions (design: Explicitly rejected).

   Each socket is held by a process, whose end closes it. A deadline is on the run's clock;
   [None] waits as long as it takes. *)

module V = Value

type failure = Timed_out | Failed of string

(* What the system's message says, as a clause: "connection refused". *)
let reason (e : Unix.error) =
  let text = Unix.error_message e in
  if text = "" then text else String.uncapitalize_ascii text

(* Writing to a socket whose other end has closed raises SIGPIPE, which would end the whole
   program; ignored, the write fails with EPIPE instead, which ends only that exchange. *)
let ignore_sigpipe () = Sys.set_signal Sys.sigpipe Sys.Signal_ignore
let would_block = function Unix.EAGAIN | EWOULDBLOCK | EINTR -> true | _ -> false

(** A socket of [domain], non-blocking, held by [holder]. *)
let open_socket (s : Proc.t) ~holder domain =
  ignore_sigpipe ();
  let fd = Unix.socket ~cloexec:true domain SOCK_STREAM 0 in
  Unix.set_nonblock fd;
  Sched.hold s holder fd

(* Waits for [socket], unless the deadline passes first. *)
let wait (s : Proc.t) socket ~writing ~deadline =
  match Sched.wait_socket s socket ~writing ~deadline with
  | Ready -> Ok ()
  | Timed_out -> Error Timed_out

(** Connects to the first of [host]'s addresses that answers on [port], with a socket the running
    process holds. *)
let connect (s : Proc.t) ~host ~port ~deadline =
  let place = Printf.sprintf "%s:%d" host port in
  let addresses =
    match Unix.getaddrinfo host (string_of_int port) [ AI_SOCKTYPE SOCK_STREAM ] with
    | addresses -> addresses
    | exception Unix.Unix_error _ -> []
  in
  let rec attempt last = function
    | [] -> Error (Failed (Printf.sprintf "could not connect to %s: %s" place last))
    | (a : Unix.addr_info) :: rest -> (
        let socket = open_socket s ~holder:(Sched.running s) a.ai_family in
        let give_up e =
          Sched.close_socket s socket;
          attempt (reason e) rest
        in
        match Unix.connect socket.fd a.ai_addr with
        | () -> Ok socket
        | exception Unix.Unix_error ((EINPROGRESS | EWOULDBLOCK | EAGAIN | EINTR), _, _) -> (
            match wait s socket ~writing:true ~deadline with
            | Error e ->
                Sched.close_socket s socket;
                Error e
            | Ok () -> (
                match Unix.getsockopt_error socket.fd with None -> Ok socket | Some e -> give_up e))
        | exception Unix.Unix_error (e, _, _) -> give_up e)
  in
  if addresses = [] then Error (Failed (Printf.sprintf "could not find the host %s" host))
  else attempt "no address answered" addresses

(** Sends all of [text]. *)
let send (s : Proc.t) (socket : Proc.socket) text ~deadline =
  let bytes = Bytes.unsafe_of_string text in
  let rec go off =
    if off >= Bytes.length bytes then Ok ()
    else
      match Unix.write socket.fd bytes off (Bytes.length bytes - off) with
      | n -> go (off + n)
      | exception Unix.Unix_error (e, _, _) when would_block e -> (
          match wait s socket ~writing:true ~deadline with Ok () -> go off | Error e -> Error e)
      | exception Unix.Unix_error (e, _, _) -> Error (Failed (reason e))
  in
  if socket.closed then Error (Failed "the connection is closed") else go 0

(** Reads until [complete] makes something of what has arrived, which it is given each time more
    does, with whether the other end has closed the connection. *)
let receive (s : Proc.t) (socket : Proc.socket) ~deadline ~complete =
  let buffer = Buffer.create 4096 and chunk = Bytes.create 65_536 in
  let rec go () =
    if socket.closed then Error (Failed "the connection is closed")
    else
      match Unix.read socket.fd chunk 0 (Bytes.length chunk) with
      | n -> (
          Buffer.add_subbytes buffer chunk 0 n;
          match complete (Buffer.contents buffer) ~ended:(n = 0) with
          | Ok (Some v) -> Ok v
          | Ok None when n = 0 -> Error (Failed "the connection closed early")
          | Ok None -> go ()
          | Error why -> Error (Failed why))
      | exception Unix.Unix_error (e, _, _) when would_block e -> (
          match wait s socket ~writing:false ~deadline with Ok () -> go () | Error e -> Error e)
      | exception Unix.Unix_error (e, _, _) -> Error (Failed (reason e))
  in
  go ()

(** A socket listening on the loopback address at [port], held by [holder], and the port it listens
    on, which the system picks when [port] is 0. *)
let listen (s : Proc.t) ~holder port =
  let socket = open_socket s ~holder PF_INET in
  match
    Unix.setsockopt socket.fd SO_REUSEADDR true;
    Unix.bind socket.fd (ADDR_INET (Unix.inet_addr_loopback, port));
    Unix.listen socket.fd 128;
    Unix.getsockname socket.fd
  with
  | ADDR_INET (_, port) -> Ok (socket, port)
  | ADDR_UNIX _ -> Mori_diag.Ice.fail "Sockets.listen: an internet socket has a Unix address"
  | exception Unix.Unix_error (e, _, _) ->
      Sched.close_socket s socket;
      Error (Printf.sprintf "could not listen on port %d: %s" port (reason e))

(** The descriptor of the next connection waiting on the listening [socket], non-blocking, for the
    caller to hold at once: [None] when [socket] has closed. *)
let rec accept (s : Proc.t) (socket : Proc.socket) =
  if socket.closed then Ok None
  else
    match Unix.accept ~cloexec:true socket.fd with
    | fd, _ ->
        Unix.set_nonblock fd;
        Ok (Some fd)
    | exception Unix.Unix_error (ECONNABORTED, _, _) -> accept s socket
    | exception Unix.Unix_error (e, _, _) when would_block e -> (
        match wait s socket ~writing:false ~deadline:None with
        | Ok () -> accept s socket
        | Error _ -> Mori_diag.Ice.fail "Sockets.accept: a wait with no deadline timed out")
    | exception Unix.Unix_error (e, _, _) -> Error (reason e)
