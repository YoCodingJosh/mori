(* Processes and the scheduler's state (D0041, M8). The main program and each actor is a
   process: a fiber that runs until it waits, for a reply, a message or time, and is then
   resumed by whatever it waited for. A process waits by performing [Suspend], whose
   handler (Sched) parks the fiber's continuation and runs another process.

   One scheduler runs each program, held in the run's state (Rt), so nothing about it
   lives in a global (CLAUDE.md). A simulated run (D0048) has a scheduler of its own, which
   draws its choices from a seed and keeps a clock of its own. *)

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

type life = Alive | Ended of V.exit_reason

(** std/supervisor's [Strategy] (D0047): which children a supervisor restarts when one crashes. *)
type strategy =
  | One_for_one  (** the crashed child *)
  | One_for_all  (** every child *)
  | Rest_for_one  (** the crashed child and those listed after it *)

type behavior = {
  name : string;
  mutable init : V.t;  (** a function of the header's values that gives the first state *)
  at_once : (process -> V.t array -> V.t) option;
      (** for a supervisor, whose state is the runtime's and runs no program code: makes the first
          state in the process that starts the actor, before it returns, rather than in the actor's
          own (D0084). It replaces [init]. *)
  handlers : (string, V.t) Hashtbl.t;
      (** each handler, by its message: a function of the state, the header's values and the
          message's, giving the new state and the result *)
}
(** What an actor does, made from its Core once per run, or by the runtime for a supervisor. *)

and process = {
  pid : int;
  self : V.proc_ref;
  behavior : behavior option;  (** [None] for the main program, which takes no messages *)
  header : V.t array;
  mailbox : envelope Queue.t;  (** first in, first out, so one sender's messages keep their order *)
  mutable life : life;
  mutable gen : int;
      (** which life it is in. Each end of a life counts one, so what an earlier life left waiting,
          a continuation or a timer, is dropped rather than run *)
  mutable links : link list;  (** the links its life has made or been given, newest first *)
  mutable supervisor : link option;  (** the supervisor that restarts it, in that one's life *)
  mutable supervision : supervision option;  (** a supervisor's children and restarts *)
  mutable watched_by : int list;  (** the monitors on its life, by number, oldest first *)
  mutable cause : (string * Mori_diag.Span.t option) option;
      (** when a link ended its life: why, as its crash says, and where the link was made *)
  mutable receiving : (unit -> unit) option;  (** wakes it when it waits for a message *)
  mutable handling : envelope option;  (** the message it is handling, if any *)
  mutable state : V.t;
  (* The calls it is inside (Rt), kept here while another process runs. *)
  mutable sites : int array;
  mutable callees : int array;
  mutable depth : int;
}

and link = { other : process; gen : int; site : Mori_diag.Span.t option }
(** A link to [other]'s life [gen] (D0047), made at [site] by a call to `link`, or by a supervisor.
*)

and supervision = {
  strategy : strategy;
  mutable children : process list;  (** in the order `Supervisor.start` listed them *)
  mutable restarts : int;  (** how many its life has made *)
  mutable recent : int64 list;  (** when it made the latest ones, on the run's clock, oldest first *)
}

type monitor = { watcher : process; watcher_gen : int }
(** A monitor (D0047): the life that asked for `down`. *)

type exit = { sup : process; sup_gen : int; child : process; gen : int; reason : V.exit_reason }
(** The end of [child]'s life [gen], which the life [sup_gen] of its supervisor [sup] has yet to act
    on. *)

type task = { proc : process; gen : int; run : unit -> unit }
(** Something a process does next, in life [gen]: start, or carry on from where it waited. *)

type timer = { at : int64; fire : unit -> unit; owner : process; owner_gen : int }
(** What to do when the run's clock reaches [at], in nanoseconds since the run began, for the life
    [owner_gen] of [owner], which waits for it. *)

type sleeper = {
  clock : V.manual;
  until : int64;
  wake : unit -> unit;
  sleeper : int;  (** the process, by number *)
  at : Mori_diag.Span.t;  (** where it called [sleep] *)
}
(** A process asleep on a manual clock until the clock reaches [until]. *)

(** How a run chooses and keeps time. *)
type mode =
  | Plain of { started : float }
      (** M8's: the process that became ready first runs next, and time is the real clock's, counted
          from [started], in seconds since the epoch *)
  | Simulated of { choices : Splitmix.t; mutable now : int64 }
      (** a simulated run's (D0048): each choice is drawn from [choices], and time is nanoseconds
          since the run began, which move only when every process waits *)

type t = {
  run : int;  (** the run's number, which its refs carry, so another run's are told apart *)
  mode : mode;
  outer : t option;  (** the run this one was started inside, whose processes wait for it *)
  mutable next_pid : int;
  procs : (int, process) Hashtbl.t;
  ready : task Queue.t;  (** the processes ready to run, in the order they became ready *)
  mutable timers : timer list;  (** soonest first *)
  mutable sleepers : sleeper list;
      (** processes asleep on a manual clock, in the order they slept *)
  monitors : (int, monitor) Hashtbl.t;  (** the monitors not yet fired or cancelled, by number *)
  mutable next_monitor : int;
  exits : exit Queue.t;  (** children's ends their supervisors have yet to act on, oldest first *)
  mutable restarting : bool;  (** whether a supervisor is acting on [exits] now *)
  mutable settling : (unit -> unit) list;
      (** what wakes each process waiting in [settle()] until every other is idle *)
  mutable held : string list;
      (** a simulated run's crash reports, newest first, shown only if the run fails *)
  mutable running : process option;  (** the process running now *)
}

let create ~run ?outer mode =
  {
    run;
    mode;
    outer;
    next_pid = 1;
    procs = Hashtbl.create 16;
    ready = Queue.create ();
    timers = [];
    sleepers = [];
    monitors = Hashtbl.create 8;
    next_monitor = 1;
    exits = Queue.create ();
    restarting = false;
    settling = [];
    held = [];
    running = None;
  }

let process ~run ~pid ~name ?behavior ?(header = [||]) ~sites ~callees ~depth () =
  {
    pid;
    self = { run; pid; actor = name };
    behavior;
    header;
    mailbox = Queue.create ();
    life = Alive;
    gen = 0;
    links = [];
    supervisor = None;
    supervision = None;
    watched_by = [];
    cause = None;
    receiving = None;
    handling = None;
    state = V.Unit;
    sites;
    callees;
    depth;
  }

(** Whether another process is ready to run, so yielding would let it. *)
let others_ready s = not (Queue.is_empty s.ready)

(** How many calls and loop steps a process makes before it lets others run, so a busy actor cannot
    starve the rest (design: Scheduling). *)
let slice = 2000

(** How many calls and loop steps the process about to run may make. A simulated run draws it, half
    the time from a few steps, so a slice can end between any two steps of a handler and let another
    process's message in there. *)
let next_slice s =
  match s.mode with
  | Plain _ -> slice
  | Simulated { choices; _ } ->
      1 + Splitmix.below choices (if Splitmix.below choices 2 = 0 then 8 else slice)

(** Whether the run is simulated. *)
let simulated s = match s.mode with Simulated _ -> true | Plain _ -> false

(** Whether run number [run] is one of those [s] was started inside. *)
let rec inside s run = match s.outer with Some o -> o.run = run || inside o run | None -> false
