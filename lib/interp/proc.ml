(* Processes and the scheduler's state (D0041, M8). The main program and each actor is a
   process: a fiber that runs until it waits, for a reply, a message or time, and is then
   resumed by whatever it waited for. A process waits by performing [Suspend], whose
   handler (Sched) parks the fiber's continuation and runs another process.

   One scheduler runs each program, held in the run's state (Rt), so nothing about it
   lives in a global (CLAUDE.md). *)

module V = Value

(** Stops the running process. The scheduler calls the function with a waker, which puts the process
    back among those ready to run when something calls it; calling it at once yields. *)
type _ Effect.t += Suspend : ((unit -> unit) -> unit) -> unit Effect.t

type envelope = {
  message : string;  (** the handler's name and labels: [get(_:)] *)
  args : V.t array;
  reply : V.reply option;  (** [None] for a cast *)
}
(** A message in a mailbox. *)

type behavior = {
  name : string;
  mutable init : V.t;  (** a function of the header's values that gives the first state *)
  handlers : (string, V.t) Hashtbl.t;
      (** each handler, by its message: a function of the state, the header's values and the
          message's, giving the new state and the result *)
}
(** What an actor does, made from its Core once per run. *)

type life = Alive | Ended of V.exit_reason

type process = {
  pid : int;
  self : V.proc_ref;
  behavior : behavior option;  (** [None] for the main program, which takes no messages *)
  header : V.t array;
  mailbox : envelope Queue.t;  (** first in, first out, so one sender's messages keep their order *)
  mutable life : life;
  mutable receiving : (unit -> unit) option;  (** wakes it when it waits for a message *)
  mutable handling : envelope option;  (** the message it is handling, if any *)
  mutable state : V.t;
  (* The calls it is inside (Rt), kept here while another process runs. *)
  mutable sites : int array;
  mutable callees : int array;
  mutable depth : int;
}

type task = { proc : process; run : unit -> unit }
(** Something a process does next: start, or carry on from where it waited. *)

type timer = { at : float; fire : unit -> unit }
(** What to do when the real clock reaches [at], in seconds since the epoch. *)

type sleeper = {
  clock : V.manual;
  until : int64;
  wake : unit -> unit;
  sleeper : int;  (** the process, by number *)
  at : Mori_diag.Span.t;  (** where it called [sleep] *)
}
(** A process asleep on a manual clock until the clock reaches [until]. *)

type t = {
  mutable next_pid : int;
  procs : (int, process) Hashtbl.t;
  ready : task Queue.t;  (** the processes ready to run, in the order they became ready *)
  mutable timers : timer list;  (** soonest first *)
  mutable sleepers : sleeper list;
      (** processes asleep on a manual clock, in the order they slept *)
  mutable running : process option;  (** the process running now *)
}

let create () =
  {
    next_pid = 1;
    procs = Hashtbl.create 16;
    ready = Queue.create ();
    timers = [];
    sleepers = [];
    running = None;
  }

let process ~pid ~name ?behavior ?(header = [||]) ~sites ~callees ~depth () =
  {
    pid;
    self = { pid; actor = name };
    behavior;
    header;
    mailbox = Queue.create ();
    life = Alive;
    receiving = None;
    handling = None;
    state = V.Unit;
    sites;
    callees;
    depth;
  }

(** Whether another process is ready to run, so yielding would let it. *)
let others_ready s = not (Queue.is_empty s.ready)
