(* The interpreter's values. A value is immutable, except a closure's code, which is
   filled in once its function has been compiled. Numbers keep their kind, so arithmetic
   checks overflow at the right width and a value shows as its type does. An [Int] has 64
   bits and OCaml's [int] 63, so one that fits 63, as nearly all do, is an [int], which
   needs no box of its own, and only one that does not is an [int64]. Lists and maps
   are persistent: changing one makes a new one that shares most of the old (Pvec,
   Ptree). *)

type t =
  | Unit
  | Bool of bool
  | Int of int  (** an [Int] or an [Int64] that fits in 63 bits *)
  | Wide of int64  (** an [Int] or an [Int64] that does not; made only by [int64] *)
  | Sized of Mori_core.Ir.sized * int64
  | Float of float
  | Decimal of Decimal.t  (** D0072 *)
  | Big of Z.t  (** a [BigInt] *)
  | Str of string
  | Digits of string
      (** a JSON number as it was written, kept after the [Float] in a `json.Value`'s [Float] when
          that has fewer digits (Json_rt). No program sees it *)
  | Bytes of string  (** immutable, so a slice may share its bytes *)
  | Duration of int64  (** nanoseconds *)
  | Instant of int64  (** nanoseconds since the clock's start *)
  | Con of { tag : int; name : string; args : t array }
  | Record of { type_name : string; fields : t array; floats : int list }
      (** [floats] as [Ir.Record] has them, so a comptime result can be written back as one *)
  | Tuple of t array
  | List of t Pvec.t
  | Map of map
  | Range of { start : int64; stop : int64; inclusive : bool }
      (** [start..<stop], or [start..=stop] when [inclusive] (D0032) *)
  | Closure of closure
  | Native of { name : string; arity : int; fn : t array -> t }
      (** a function the runtime provides, such as a capability's method *)
  | Handle of handle  (** a capability *)
  | Regex of regex
  | Match of { regex : regex; text : string; slots : int array }
      (** a match in [text]: its capture slots, as Regex_vm gives them *)
  | Ref of proc_ref  (** an actor, which takes messages (D0041) *)
  | Task of reply  (** a call whose reply is awaited later (D0041) *)
  | Monitor of monitor_ref  (** a monitor (D0047) *)
  | Pointer of pointer  (** a [Ptr[T]], for C (D0054, D0122) *)

(** A pointer for C: an address C gave, or memory Mori made, as [bytes.ptr()] does, which lives as
    long as the pointer. The memory is outside OCaml's heap, so the collector never moves what C
    reads. *)
and pointer = Address of int64 | Memory of memory

and memory = (char, Bigarray.int8_unsigned_elt, Bigarray.c_layout) Bigarray.Array1.t

and proc_ref = { run : int; pid : int; actor : string }
(** An actor, by its run's number and its process's, which the scheduler looks up, and its name for
    reports. Only a simulated run (D0048) has a run of its own. *)

and monitor_ref = {
  made_in : int;  (** the run's number, so another run's monitors are told apart, as refs are *)
  number : int;  (** its number in that run *)
  watcher : int;
      (** the process that watches, by number, whose mailbox a `down` it sent waits in until it is
          handled or the monitor cancelled *)
}
(** A monitor, by the run that made it and its number there. *)

and reply = {
  mutable answer : answer;
  limit : int64;  (** how long the call may take, in nanoseconds *)
  chosen : bool;  (** whether the program chose the limit, with [within] (D0152) *)
  deadline : int64;  (** when the call times out, in nanoseconds on its run's clock *)
  clock : unit -> int64;
      (** reads the clock of the run that sent the call. Whoever answers may be running in another
          run, whose clock is not the deadline's *)
  callee : proc_ref;
  message : string;  (** the handler's name and labels: [get(_:)] *)
}
(** The reply to a call, which the caller waits for. One that comes once the deadline has passed is
    dropped, and the call times out, however late the caller awaits it (D0087). *)

and answer =
  | Pending of (unit -> unit) list  (** and what wakes each process waiting for it *)
  | Replied of t
  | Failed of call_error

(** The prelude's [CallError] and [ExitReason] (D0058). *)
and call_error = Timeout | Ended of exit_reason

and exit_reason = Crashed of string | Stopped | Finished
and regex = Mori_core.Regex_prog.program

and map = { entries : (t * t) option Pvec.t; index : (t, int) Ptree.t; size : int }
(** A map keeps its entries in insertion order, each at a position in [entries], and finds a key's
    position through [index], ordered by Compare.compare (Vmap). A removed entry leaves [None]
    behind until the map is compacted. *)

and closure = {
  arity : int;
  frame_size : int;  (** at least 1, and at least [arity] *)
  captured : t array;
  code : code;
  name : string;
  callee : int;  (** its number in the run's table of callees (Rt) *)
}

and code = { mutable run : frame -> t }
and frame = { locals : t array; free : t array }

(** What a capability reaches (design: Capabilities). A manual clock is std/time's [ManualClock]'s
    time, which its [Clock]s read and only the actor moves. A std/http [Client] is the [Net] it was
    made from, and a [Server] the means to stop one (D0092). *)
and handle =
  | Stdio
  | Clock
  | Manual_clock of manual
  | Random  (** the system's, which nobody can predict *)
  | Seeded_random of Splitmix.t
  | Counter of int ref  (** the prelude's own, which numbers a stream's elements *)
  | Vars
  | Fs
  | Net of net
  | Dir of { path : string; writable : bool }
  | Server of server

and manual = { mutable now : int64  (** nanoseconds since the clock started *) }

and net = {
  hosts : string list option;
      (** the hosts it reaches, in lowercase, after `only`; [None] for every host *)
}

and server = {
  serving : proc_ref;  (** the process that accepts its connections, which tells two apart *)
  port : int;
  stop : unit -> unit;  (** stops it serving; a second call does nothing *)
}

(** {1 Control} *)

exception Return of t
exception Break
exception Continue
exception Jump of int * t array

exception Restart
(** A function's call to itself as the last thing it does: the arguments are already in its
    parameters' slots, and its body starts again in the same frame (D0020). *)

exception Ended of int
(** Ends the program with this exit code, as an error from `main` does. *)

exception Halted
(** The running process belongs to a plugin that has ended (D0085), whose end has ended its life
    already, so it stops where it is. Only the top of a process catches it. *)

(** {1 Crashes} *)

type call = { site : Mori_diag.Span.t option; callee : string; native : bool }
(** A call a crash happened inside: where it was called from, or [None] when the runtime or a
    built-in called it, and what it called. *)

(** [inner] holds the calls a crash had unwound before something caught it and raised it again,
    innermost first, as a failing `forall` case does. *)
exception Crash of { message : string; at : Mori_diag.Span.t; inner : call list }
(** A panic, an overflow or a bad index: the program stops with a trace (design: Errors). *)

let crash at fmt = Printf.ksprintf (fun message -> raise (Crash { message; at; inner = [] })) fmt

(** {1 Views} *)

(** For an impossible kind of value, which the checker rules out. *)
let wrong what (v : t) =
  let kind =
    match v with
    | Unit -> "()"
    | Bool _ -> "a Bool"
    | Int _ | Wide _ -> "an Int"
    | Sized _ -> "a sized integer"
    | Digits _ -> "a JSON number's digits"
    | Float _ -> "a Float"
    | Str _ -> "a String"
    | Decimal _ -> "a Decimal"
    | Big _ -> "a BigInt"
    | Duration _ -> "a Duration"
    | Instant _ -> "an Instant"
    | Con { name; _ } -> name
    | Record { type_name; _ } -> type_name
    | Tuple _ -> "a tuple"
    | List _ -> "a List"
    | Map _ -> "a Map"
    | Range _ -> "a Range"
    | Closure _ | Native _ -> "a function"
    | Handle _ -> "a capability"
    | Bytes _ -> "Bytes"
    | Regex _ -> "a Regex"
    | Match _ -> "a Match"
    | Ref _ -> "a Ref"
    | Task _ -> "a Task"
    | Monitor _ -> "a Monitor"
    | Pointer _ -> "a Ptr"
  in
  Mori_diag.Ice.fail "the interpreter expected %s, found %s" what kind

(* The two Bools, made once, so a comparison allocates nothing. *)
let vtrue = Bool true
let vfalse = Bool false
let bool b = if b then vtrue else vfalse
let to_bool = function Bool b -> b | v -> wrong "a Bool" v

(** An [Int] of any 64-bit value. *)
let int64 n =
  if Int64.compare n (Int64.of_int min_int) >= 0 && Int64.compare n (Int64.of_int max_int) <= 0 then
    Int (Int64.to_int n)
  else Wide n

(** An [Int]'s value, whichever way it is held. *)
let to_int = function Int n -> Int64.of_int n | Wide n -> n | v -> wrong "an Int" v

let to_string = function Str s -> s | v -> wrong "a String" v

(* A list's elements, copied out: for work that visits each of them anyway. *)
let to_list = function List xs -> Pvec.to_array xs | v -> wrong "a List" v
let to_vec = function List xs -> xs | v -> wrong "a List" v
let list items = List (Pvec.of_array items)

(** A range's first and last elements, or [None] when it is empty. Every use of a range reads its
    ends here, so none adds one to an end that may be [Int]'s largest. *)
let range_ends = function
  | Range { start; stop; inclusive = false } ->
      if start < stop then Some (start, Int64.pred stop) else None
  | Range { start; stop; inclusive = true } -> if start <= stop then Some (start, stop) else None
  | v -> wrong "a Range" v

(** The [n] elements of a tuple value; [()] is the tuple of none. *)
let elements n = function
  | Tuple xs when Array.length xs = n -> xs
  | Unit when n = 0 -> [||]
  | v -> wrong (Printf.sprintf "a tuple of %d" n) v

let of_list xs = List (Pvec.of_list xs)
let some v = Con { tag = 0; name = "Some"; args = [| v |] }
let none = Con { tag = 1; name = "None"; args = [||] }
let of_option = function Some v -> some v | None -> none
let ok v = Con { tag = 0; name = "Ok"; args = [| v |] }
let err v = Con { tag = 1; name = "Err"; args = [| v |] }

(** An [ExitReason] as the prelude declares it: [Crashed(String) | Stopped | Finished] (D0058,
    D0168). *)
let exit_reason_value = function
  | Crashed why -> Con { tag = 0; name = "Crashed"; args = [| Str why |] }
  | Stopped -> Con { tag = 1; name = "Stopped"; args = [||] }
  | Finished -> Con { tag = 2; name = "Finished"; args = [||] }

(** An [ExitReason] as the prelude's [Show] writes it. *)
let exit_reason_text = function
  | Crashed why -> "crashed: " ^ why
  | Stopped -> "stopped"
  | Finished -> "finished"

(** A [CallError] as the prelude declares it: [Timeout | Ended(ExitReason)] (D0058). *)
let call_error_value = function
  | Timeout -> Con { tag = 0; name = "Timeout"; args = [||] }
  | Ended reason -> Con { tag = 1; name = "Ended"; args = [| exit_reason_value reason |] }

(** A [CallError] as the prelude's [Show] writes it. *)
let call_error_text = function Timeout -> "timed out" | Ended reason -> exit_reason_text reason

(** A duration in the largest unit that holds it exactly (D0042). *)
let duration_text ns =
  if ns = 0L then "0s"
  else
    let units =
      [
        (3_600_000_000_000L, "h");
        (60_000_000_000L, "m");
        (1_000_000_000L, "s");
        (1_000_000L, "ms");
        (1_000L, "us");
      ]
    in
    match List.find_opt (fun (u, _) -> Int64.rem ns u = 0L) units with
    | Some (u, name) -> Int64.to_string (Int64.div ns u) ^ name
    | None -> Int64.to_string ns ^ "ns"

(** A [Ref] as its [Show] writes it: the actor's name and its process's number. *)
let ref_text (r : proc_ref) = Printf.sprintf "%s#%d" r.actor r.pid

(** A [Monitor] as its [Show] writes it, numbered from 1 in the order its run made them. *)
let monitor_text (m : monitor_ref) = Printf.sprintf "Monitor#%d" m.number
