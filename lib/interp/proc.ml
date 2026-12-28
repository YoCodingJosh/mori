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

type 'a ties = { mutable all : 'a list; mutable count : int; mutable room : int }
(** What a life is tied to, newest first: links, monitors, or the children of a supervisor. Lives at
    the other ends come and go, so once [count] fills [room], those that are over are dropped. *)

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
  takes_down : bool;  (** whether it handles `down` as the runtime sends it (D0047) *)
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
  links : link ties;  (** the links its life has made or been given *)
  mutable supervisor : link option;  (** the supervisor that restarts it, in that one's life *)
  mutable supervision : supervision option;  (** a supervisor's children and restarts *)
  watched_by : int ties;  (** the monitors on its life, by number. A cancelled one leaves *)
  mutable cause : (string * Mori_diag.Span.t option) option;
      (** when a link ended its life: why, as its crash says, and where the link was made *)
  mutable fiber : (unit, unit) Effect.Deep.continuation option;
      (** where it waits, if it does. OCaml frees a fiber's stack only when the fiber ends, so one
          that nothing will wake is stopped, and never just forgotten (Sched.stop_fibers) *)
  mutable receiving : (unit -> unit) option;  (** wakes it when it waits for a message *)
  mutable handling : envelope option;  (** the message it is handling, if any *)
  mutable finishing : bool;  (** whether its life ends once its handler returns (D0168) *)
  mutable state : V.t;
  (* The calls it is inside (Rt), kept here while another process runs. *)
  mutable sites : int array;
  mutable callees : int array;
  mutable depth : int;
  job : job option;
  plugin : plugin option;
      (** the innermost plugin it belongs to (D0085): one `Mori.eval` started it, or a process that
          belongs to one spawned it *)
  mutable evaluating : plugin option;  (** the plugin it waits for in `Mori.eval` *)
  mutable compiling : bool;
      (** whether it is a plugin's process checking and compiling the plugin's code, whose memory is
          the compiler's rather than the plugin's (Sampling) *)
}

and plugin = {
  reductions : int;  (** the calls and loop steps it may make *)
  bytes : int;  (** the memory it may hold, as sampled *)
  mutable spent : int;  (** the calls and loop steps its processes have made *)
  mutable samples : int;
      (** how many of the words sampled while its processes ran are still held (Sampling) *)
  outer : plugin option;  (** the plugin whose code started it, whose budget it counts against *)
  mutable root : process option;
      (** the process that runs its statements, once it is made. A link can end that process, and
          the plugin with it (Life.close) *)
  mutable members : process list;  (** its processes and its inner plugins', newest first *)
  mutable inner : plugin list;  (** the plugins its code started *)
  mutable ended : ending option;  (** how it ended, once it has *)
  mutable waiter : (unit -> unit) option;  (** wakes the process waiting for it in `Mori.eval` *)
  mutable stop : ending -> unit;  (** ends it, and its processes with it *)
}
(** Code that `Mori.eval` runs (D0049, D0085): its processes, at any depth, and its budget. *)

(** How a plugin ended (D0049): its statements' value, the problems that kept it from running, a
    crash's message, or the budget it ran out of. One whose caller stopped waiting for it, or that
    an outer plugin's end ended, has [Stopped_with_caller]. *)
and ending =
  | Gave of V.t
  | Rejected_with of V.t list  (** the prelude's [Diagnostic]s *)
  | Crashed_with of string
  | Out_of_reductions
  | Out_of_bytes
  | Stopped_with_caller
  | Taken
      (** what is left once its caller has its ending (Sandbox.await). Its processes' records
          outlive it, in the run's table and in outer plugins' members, and point back at it, so it
          must not keep the value it gave *)

and job = {
  heading : unit -> string;  (** where an actor's name would go in the report of a crash *)
  over : unit -> unit;
      (** runs as its life ends, however it does, before the sockets it holds close. Whatever ended
          it waits meanwhile, so this must not. *)
}
(** What a process the runtime runs, rather than an actor, has of its own: a server accepting
    connections, or one request it answers (D0092). *)

and link = { other : process; gen : int; site : Mori_diag.Span.t option }
(** A link to [other]'s life [gen] (D0047), made at [site] by a call to `link`, or by a supervisor.
*)

and supervision = {
  strategy : strategy;
  children : process ties;
      (** the last taken first, so they are in the order `Supervisor.start` listed them and
          `Supervisor.add` added them, reversed *)
  mutable restarts : int;  (** how many its life has made *)
  mutable recent : int64 list;  (** when it made the latest ones, on the run's clock, oldest first *)
}

type monitor = {
  watcher : process;
  watcher_gen : int;
  watched : process option;
      (** the actor whose end it waits for, or [None] when that actor is out of reach or has ended,
          so it fires at once *)
}
(** A monitor (D0047): the life that asked for `down`, and the life it watches. *)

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

type socket = {
  fd : Unix.file_descr;
  holder : process;  (** the process whose end closes it, if nothing has closed it before *)
  mutable closed : bool;
}
(** A socket a process holds open (D0092). The record, not the descriptor, names it, since the
    system gives a closed descriptor's number to the next socket it opens. *)

type io_wait = {
  socket : socket;
  writing : bool;  (** whether it waits to write; otherwise to read, or to accept *)
  ready : unit -> unit;  (** wakes the process *)
  waiter : process;
  waiter_gen : int;
}
(** A process waiting until a socket is ready, in life [waiter_gen]. *)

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
  output : Output.t;  (** the program's, which every run in it shares *)
  mutable next_pid : int;
  procs : (int, process) Hashtbl.t;
  ready : task Queue.t;  (** the processes ready to run, in the order they became ready *)
  mutable timers : timer list;  (** soonest first *)
  mutable stale_timers : bool;  (** a process has changed generation since the last sweep *)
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
  mutable stopped : (unit, unit) Effect.Deep.continuation list;
      (** the fibers of lives that ended while they waited, to stop once no process is running *)
  mutable plugins : plugin list;  (** the plugins started in the run, newest first *)
  mutable io : io_wait list;  (** the processes waiting for a socket, newest first *)
  mutable sockets : socket list;  (** the sockets its processes hold open, newest first *)
}

let create ~run ?outer ~output mode =
  {
    run;
    mode;
    outer;
    output;
    next_pid = 1;
    procs = Hashtbl.create 16;
    ready = Queue.create ();
    timers = [];
    stale_timers = false;
    sleepers = [];
    monitors = Hashtbl.create 8;
    next_monitor = 1;
    exits = Queue.create ();
    restarting = false;
    settling = [];
    held = [];
    running = None;
    stopped = [];
    plugins = [];
    io = [];
    sockets = [];
  }

let no_ties () = { all = []; count = 0; room = 8 }

(** Adds [x], newest first, after dropping what is not [live] if there is no more room. Doubling the
    room keeps the cost of each addition the same however many there are. *)
let tie ts ~live x =
  if ts.count >= ts.room then begin
    ts.all <- List.filter live ts.all;
    ts.count <- List.length ts.all;
    ts.room <- max 8 (2 * ts.count)
  end;
  ts.all <- x :: ts.all;
  ts.count <- ts.count + 1

(** Takes all of them, leaving none. *)
let untie ts =
  let all = ts.all in
  ts.all <- [];
  ts.count <- 0;
  all

(** A supervisor's children, in the order it took them. *)
let children (sv : supervision) = List.rev sv.children.all

let process ~run ~pid ~name ?behavior ?(header = [||]) ?job ?plugin ~sites ~callees ~depth () =
  {
    pid;
    self = { run; pid; actor = name };
    behavior;
    header;
    mailbox = Queue.create ();
    life = Alive;
    gen = 0;
    links = no_ties ();
    supervisor = None;
    supervision = None;
    watched_by = no_ties ();
    cause = None;
    fiber = None;
    receiving = None;
    handling = None;
    finishing = false;
    state = V.Unit;
    sites;
    callees;
    depth;
    job;
    plugin;
    evaluating = None;
    compiling = false;
  }

(** Notes that [p]'s fiber, if it waits, will not go on. *)
let give_up_fiber (s : t) (p : process) =
  Option.iter (fun k -> s.stopped <- k :: s.stopped) p.fiber;
  p.fiber <- None

(** {1 Plugins} *)

(** The plugin and those it is inside, innermost first. *)
let rec plugins (p : plugin option) = match p with Some pl -> pl :: plugins pl.outer | None -> []

(** Makes [p] one of [pl]'s processes, and of each plugin [pl] is inside. *)
let join (pl : plugin) (p : process) =
  List.iter (fun (pl : plugin) -> pl.members <- p :: pl.members) (plugins (Some pl))

(** Whether [pl] has used up a budget: one call or loop step more than it may make, or more memory
    than it may hold, given the bytes one sample stands for. *)
let exhausted ~bytes_per_sample (pl : plugin) =
  if pl.spent > pl.reductions then Some Out_of_reductions
  else if Float.of_int pl.samples *. bytes_per_sample > Float.of_int pl.bytes then Some Out_of_bytes
  else None

(** Whether another process is ready to run, so yielding would let it. *)
let others_ready s = not (Queue.is_empty s.ready)

(** {1 Waking}

    Timers and sockets wake the processes waiting for them when the scheduler looks, between
    processes and at the end of a slice (Sched.drive, Rt.yield_slice). *)

(** The run's clock: nanoseconds since the run began. *)
let now (s : t) =
  match s.mode with
  | Plain { started } -> Int64.of_float ((Unix.gettimeofday () -. started) *. 1e9)
  | Simulated { now; _ } -> now

(* Whether [t]'s process still waits for it, in the life that set it. *)
let live_timer (t : timer) = t.owner.gen = t.owner_gen

(* Only a life ending can leave a stale timer. A plugin stopped inside a nested run may
   have members still waiting in an outer run, whose clock will resume when this one ends. *)
let rec timers_ended (s : t) (p : process) =
  if s.run = p.self.run then s.stale_timers <- true
  else Option.iter (fun outer -> timers_ended outer p) s.outer

(* Fires each timer whose time has come, soonest first, after dropping those whose process has
   gone on to another life. *)
let expire (s : t) =
  if s.timers <> [] then begin
    if s.stale_timers then begin
      s.timers <- List.filter live_timer s.timers;
      s.stale_timers <- false
    end;
    let now = now s in
    let rec go () =
      match s.timers with
      | t :: rest when Int64.compare t.at now <= 0 ->
          s.timers <- rest;
          t.fire ();
          go ()
      | _ :: _ | [] -> ()
    in
    go ()
  end

(* A socket wait whose process is still in the life that started it. *)
let live_io (w : io_wait) = w.waiter.gen = w.waiter_gen

(* Wakes each process whose socket is ready, oldest wait first, after waiting up to [timeout]
   seconds for one, or until one is when [timeout] is negative. A wait whose process has gone
   on to another life is dropped first, as a timer is. It may end early, since macOS refuses a wait of
   over three years: after a day the scheduler sees that nothing is due, and waits again. *)
let poll (s : t) timeout =
  let timeout = Float.min timeout 86_400. in
  s.io <- List.filter live_io s.io;
  if s.io <> [] then begin
    let fds writing =
      List.filter_map
        (fun (w : io_wait) -> if w.writing = writing then Some w.socket.fd else None)
        s.io
    in
    match Unix.select (fds false) (fds true) [] timeout with
    | readable, writable, _ ->
        let is_ready (w : io_wait) =
          List.mem w.socket.fd (if w.writing then writable else readable)
        in
        let ready, waiting = List.partition is_ready s.io in
        s.io <- waiting;
        List.iter (fun (w : io_wait) -> w.ready ()) (List.rev ready)
    | exception Unix.Unix_error (EINTR, _, _) -> ()
    | exception Unix.Unix_error (EBADF, _, _) ->
        Mori_diag.Ice.fail "Proc.poll: a process waits on a socket that was closed under it"
  end

(** Wakes, without waiting, each process whose timer is due or whose socket is ready, so that a busy
    process's slice ends by letting them run. *)
let wake_due s =
  expire s;
  if s.io <> [] then poll s 0.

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
