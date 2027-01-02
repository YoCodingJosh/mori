(* Sockets for std/http (D0092), over the system's, made non-blocking. An operation that
   would block suspends only the process that asked for it, until the scheduler's `select`
   says the socket is ready (Sched.wait_socket), so other processes run meanwhile: blocking
   IO inside cheap processes, with no async functions (design: Explicitly rejected).

   Each socket is held by a process, whose end closes it. A deadline is on the run's clock;
   [None] waits as long as it takes. *)

module V = Value

type failure = Timed_out | Failed of string

let reason = System_error.reason
let would_block = function Unix.EAGAIN | EWOULDBLOCK | EINTR -> true | _ -> false

(** A socket of [domain], non-blocking, held by [holder]. *)
let open_socket (s : Proc.t) ~holder domain =
  (* Writing to a socket whose other end has closed raises SIGPIPE, which would end the whole
     program; ignored, the write fails with EPIPE instead, which ends only that exchange. *)
  Output.ignore_sigpipe s.output;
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

(** Sends all of [text], giving up at [deadline], or once the other end has taken none of it for
    [patience] nanoseconds. *)
let send ?patience (s : Proc.t) (socket : Proc.socket) text ~deadline =
  let until () =
    match patience with Some ns -> Some (Int64.add (Sched.now s) ns) | None -> deadline
  in
  let bytes = Bytes.unsafe_of_string text in
  let rec go off =
    if off >= Bytes.length bytes then Ok ()
    else
      match Unix.write socket.fd bytes off (Bytes.length bytes - off) with
      | n -> go (off + n)
      | exception Unix.Unix_error (e, _, _) when would_block e -> (
          match wait s socket ~writing:true ~deadline:(until ()) with
          | Ok () -> go off
          | Error e -> Error e)
      | exception Unix.Unix_error (e, _, _) -> Error (Failed (reason e))
  in
  if socket.closed then Error (Failed "the connection is closed") else go 0

(** Sends what [socket] takes of [text] at once, for a caller that cannot wait. *)
let send_now (socket : Proc.socket) text =
  if not socket.closed then
    try ignore (Unix.single_write_substring socket.fd text 0 (String.length text))
    with Unix.Unix_error _ -> ()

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

(* What the system says when it has no room for another connection now, but may once others close. *)
let out_of_room = function Unix.EMFILE | ENFILE | ENOBUFS | ENOMEM -> true | _ -> false

(* Whether the system has room for another connection, found by opening a socket and closing it.
   [accept] cannot be what finds out: macOS takes the connection off the queue before it looks for a
   descriptor, and closes the connection when there is none. *)
let has_room () =
  match Unix.socket ~cloexec:true PF_UNIX SOCK_STREAM 0 with
  | fd ->
      Unix.close fd;
      true
  | exception Unix.Unix_error (e, _, _) -> not (out_of_room e)

(** The descriptor of the next connection waiting on the listening [socket], non-blocking, for the
    caller to hold at once: [`Closed] when [socket] has closed, and [`No_room] when the system
    cannot take one now. The connection still waits then, so [socket] stays ready to read, and only
    time can say when to try again. *)
let rec accept (s : Proc.t) (socket : Proc.socket) =
  if socket.closed then Ok `Closed
  else if not (has_room ()) then Ok `No_room
  else
    match Unix.accept ~cloexec:true socket.fd with
    | fd, _ ->
        Unix.set_nonblock fd;
        Ok (`Connection fd)
    | exception Unix.Unix_error (ECONNABORTED, _, _) -> accept s socket
    | exception Unix.Unix_error (e, _, _) when would_block e -> (
        match wait s socket ~writing:false ~deadline:None with
        | Ok () -> accept s socket
        | Error _ -> Mori_diag.Ice.fail "Sockets.accept: a wait with no deadline timed out")
    | exception Unix.Unix_error (e, _, _) when out_of_room e -> Ok `No_room
    | exception Unix.Unix_error (e, _, _) -> Error (reason e)
