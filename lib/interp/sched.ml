(* The scheduler (D0041, M8). One thread runs every process in turn: the program's main
   process, and one per actor. A process runs until it waits, for a reply, a message or
   time, or until it has made its slice of calls and loop steps, and then the process that
   became ready first runs next. Every choice of what runs goes through [pick].

   A simulated run (D0048) has a scheduler of its own, nested in the one that started it. It
   draws each choice from its seed, both which ready process runs and how long its slice
   is, and keeps time of its own, which moves only when every process waits. So nothing in
   it depends on the real clock, and its seed replays it exactly. Its crash reports are
   held, and shown only if the run fails.

   What an actor's process does, and how its lives start and end, is Life's. Here a call
   sent to an actor that has ended fails with [Ended(Stopped)], and a cast to it is dropped
   (D0081).

   The program ends when its main process does, and the actors still running stop. *)

open Mori_diag
module V = Value

(** {1 Choosing what runs} *)

(* The one place a scheduling choice is made: the process that became ready first, or in a
   simulated run one drawn from the seed. Turning the queue round to it keeps the others in
   the order they wait, and costs a step for each process passed over. *)
let pick (s : Proc.t) =
  match s.mode with
  | Plain _ -> Queue.take_opt s.ready
  | Simulated { choices; _ } ->
      for _ = 1 to Splitmix.below choices (Queue.length s.ready) do
        Queue.push (Queue.take s.ready) s.ready
      done;
      Queue.take_opt s.ready

let ready (s : Proc.t) (task : Proc.task) = Queue.push task s.ready

(* The run's record of the calls the program is inside (Rt) is the running process's. *)
let load (st : Rt.state) (p : Proc.process) =
  st.sites <- p.sites;
  st.callees <- p.callees;
  st.depth <- p.depth

let save (st : Rt.state) (p : Proc.process) =
  p.sites <- st.sites;
  p.callees <- st.callees;
  p.depth <- st.depth

(* Makes [body] process [p]'s fiber, ready to start. When the fiber performs [Suspend], its
   continuation waits until the waker it gives is called. A process whose plugin has ended
   stops where it is (D0085). *)
let start (s : Proc.t) (p : Proc.process) body =
  let body () = try body () with V.Halted -> () in
  let open Effect.Deep in
  let handler : (unit, unit) handler =
    {
      retc = Fun.id;
      exnc = raise;
      effc =
        (fun (type a) (eff : a Effect.t) ->
          match eff with
          | Proc.Suspend register ->
              Some
                (fun (k : (a, unit) continuation) ->
                  let gen = p.gen in
                  p.fiber <- Some k;
                  let run () =
                    p.fiber <- None;
                    continue k ()
                  in
                  register (fun () -> ready s { proc = p; gen; run }))
          | _ -> None);
    }
  in
  ready s { proc = p; gen = p.gen; run = (fun () -> match_with body () handler) }

(* Stops the fibers whose lives have ended, each where it waits, which frees its stack. Nothing they
   pass on the way out waits. No process may be running, since the calls noted in Rt are its own. *)
let rec stop_fibers (s : Proc.t) =
  match s.stopped with
  | [] -> ()
  | fibers ->
      s.stopped <- [];
      List.iter (fun k -> Effect.Deep.discontinue k V.Halted) fibers;
      stop_fibers s

(** {1 Time} *)

(** The run's clock: nanoseconds since the run began (Proc.now). *)
let now = Proc.now

(** Sends what the program has printed, as it does before a process waits for input, a clock or a
    socket, and before every process waits (D0169). Output that cannot be sent does not end the
    wait: it stays in the buffer, and the end of the program reports it, as without a wait. *)
let send_output () = try flush stdout with Sys_error _ -> ()

(* Lets the run's clock reach [at]: real time passes, or simulated time jumps there. *)
let wait_until (s : Proc.t) at =
  match s.mode with
  | Plain _ ->
      send_output ();
      let wait = Int64.sub at (now s) in
      if Int64.compare wait 0L > 0 then Unix.sleepf (Int64.to_float wait /. 1e9)
  | Simulated sim -> if Int64.compare at sim.now > 0 then sim.now <- at

(* The process running now. *)
let running (s : Proc.t) =
  match s.running with Some p -> p | None -> Ice.fail "Sched.running: no process is running"

(* A timer for the running process, which waits for it. *)
let add_timer (s : Proc.t) at fire =
  let owner = running s in
  let timer : Proc.timer = { at; fire; owner; owner_gen = owner.gen } in
  let[@tail_mod_cons] rec insert = function
    | [] -> [ timer ]
    | (t : Proc.timer) :: rest when t.at <= at -> t :: insert rest
    | later -> timer :: later
  in
  s.timers <- insert s.timers;
  timer

(* A timer that has already fired is absent. Stop at its deadline either way, leaving
   later sleepers alone. *)
let cancel (s : Proc.t) (timer : Proc.timer) =
  let[@tail_mod_cons] rec remove = function
    | [] -> []
    | t :: rest when t == timer -> rest
    | t :: rest when t.at <= timer.at -> t :: remove rest
    | later -> later
  in
  s.timers <- remove s.timers

(** {1 Sockets} *)

(** What a socket wait ended with. *)
type readiness = Ready | Timed_out

(** Waits until [socket] can be read, or written when [writing], while other processes run, or until
    the run's clock reaches [deadline]. A socket closed while its process waits wakes it as ready,
    so the next read or write says it is closed. *)
let wait_socket (s : Proc.t) (socket : Proc.socket) ~writing ~deadline =
  send_output ();
  let p = running s in
  let outcome = ref None and waker = ref ignore in
  let settle result () =
    if Option.is_none !outcome then begin
      outcome := Some result;
      !waker ()
    end
  in
  let w : Proc.io_wait =
    { socket; writing; ready = settle Ready; waiter = p; waiter_gen = p.gen }
  in
  s.io <- w :: s.io;
  let timer = Option.map (fun at -> add_timer s at (settle Timed_out)) deadline in
  Effect.perform (Proc.Suspend (fun wake -> waker := wake));
  s.io <- List.filter (fun x -> x != w) s.io;
  Option.iter (cancel s) timer;
  match !outcome with
  | Some result -> result
  | None -> Ice.fail "Sched.wait_socket: woken before its socket was ready or its time was up"

(** Whether a read of standard input would not wait. It is said to be so where nothing can tell or
    this process cannot wait apart from the others, and then the read holds them all up: in the
    playground, in a simulated run, whose clock is not the real one, and in a callback from C
    (D0121). *)
let input_ready (rt : Rt.t) =
  Proc.simulated rt.st.sched || rt.st.callbacks > 0
  ||
  match Unix.select [ Unix.stdin ] [] [] 0. with
  | readable, _, _ -> readable <> []
  | exception Unix.Unix_error (EINTR, _, _) -> false
  | exception _ -> true

(** Waits until standard input can be read or has ended, while other processes run. Another process
    that waited too may read it first. *)
let wait_input (rt : Rt.t) =
  let s = rt.st.sched in
  (* Not among the sockets the process holds, whose end would close it. *)
  let input : Proc.socket = { fd = Unix.stdin; holder = running s; closed = false } in
  ignore (wait_socket s input ~writing:false ~deadline:None)

(** Keeps [fd] open for [holder], whose end closes it unless something closes it first. *)
let hold (s : Proc.t) holder fd =
  let socket : Proc.socket = { fd; holder; closed = false } in
  s.sockets <- socket :: s.sockets;
  socket

(** Closes [socket], waking any process waiting on it. Closing it twice does nothing. *)
let close_socket (s : Proc.t) (socket : Proc.socket) =
  if not socket.closed then begin
    socket.closed <- true;
    s.sockets <- List.filter (fun x -> x != socket) s.sockets;
    let waiting, others = List.partition (fun (w : Proc.io_wait) -> w.socket == socket) s.io in
    s.io <- others;
    (try Unix.close socket.fd with Unix.Unix_error _ -> ());
    List.iter (fun (w : Proc.io_wait) -> if Proc.live_io w then w.ready ()) waiting
  end

(** Closes the sockets [p] holds, as its life ends. *)
let close_held (s : Proc.t) (p : Proc.process) =
  List.iter (fun (x : Proc.socket) -> if x.holder == p then close_socket s x) s.sockets

(** {1 Running} *)

(* What a plugin that can never finish fails with (D0085). *)
let never_finishes =
  "it waits for something that will never happen: every process that could wake it is waiting too"

(* Runs ready processes until [finished] holds. When none is ready, the run's clock moves on
   to the next timer, and when no timer is left either, the processes waiting in [settle()]
   wake, since every other process is idle. When nothing else can happen, the newest plugin
   still running fails, so that its caller can go on. [Error ()] when nothing is ready and
   nothing will be: every process waits for something only another process could do. *)
let rec drive (st : Rt.state) (s : Proc.t) ~finished =
  if finished () then Ok ()
  else begin
    stop_fibers s;
    (* A process whose time has come or whose socket is ready takes its turn among the others. *)
    Proc.wake_due s;
    match pick s with
    | Some task when task.gen <> task.proc.gen -> drive st s ~finished
    | Some task ->
        load st task.proc;
        s.running <- Some task.proc;
        Rt.start_slice st (Proc.next_slice s);
        task.run ();
        Rt.end_slice st;
        Option.iter (fun ((pl : Proc.plugin), why) -> pl.stop why) (Rt.exhausted st);
        s.running <- None;
        save st task.proc;
        drive st s ~finished
    | None -> (
        s.plugins <- List.filter (fun (pl : Proc.plugin) -> Option.is_none pl.ended) s.plugins;
        s.io <- List.filter Proc.live_io s.io;
        match (s.timers, s.settling, s.plugins) with
        | timers, _, _ when s.io <> [] ->
            (* Only a plain run uses sockets (D0092), so its clock is the real one. *)
            let timeout =
              match timers with
              | t :: _ -> Float.max 0. (Int64.to_float (Int64.sub t.at (now s)) /. 1e9)
              | [] -> -1.
            in
            send_output ();
            Proc.poll s timeout;
            drive st s ~finished
        | t :: _, _, _ ->
            wait_until s t.at;
            drive st s ~finished
        | [], (_ :: _ as settling), _ ->
            s.settling <- [];
            List.iter (fun wake -> wake ()) settling;
            drive st s ~finished
        | [], [], pl :: _ ->
            pl.stop (Crashed_with never_finishes);
            drive st s ~finished
        | [], [], [] -> Error ())
  end

(* Why the main process [p] can never go on, as a crash where it waits. Waiting on a reply
   has a deadline, and [settle()] ends once the others are idle, so only a sleep on a manual
   clock waits forever. *)
let stuck (s : Proc.t) (p : Proc.process) =
  match List.find_opt (fun (z : Proc.sleeper) -> z.sleeper = p.pid) s.sleepers with
  | Some z ->
      V.Crash
        {
          message =
            "this sleep never ends: it waits for a manual clock to move, and every process that \
             could move it is waiting too";
          at = z.at;
          inner = [];
        }
  | None -> Ice.fail "Sched.stuck: every process waits, and the main process on no clock"

(* The crash of the main process [p], which a link ended (D0084). *)
let linked (s : Proc.t) (p : Proc.process) =
  match p.cause with
  | Some (message, Some at) -> V.Crash { message; at; inner = [] }
  | Some (_, None) | None ->
      Ice.fail "Sched.linked: run %d's main process ended with no link that ended it" s.run

(** Runs [f] as the main process of a new run in [mode], with the actors it spawns, inside the run
    going on now, and gives how [f] ended, and the run. The actors still running when [f] returns
    are stopped. After a crash in [f], the run's record of calls is as it was when [f] crashed, so
    its trace is [f]'s. *)
let run_main (rt : Rt.t) mode (f : unit -> V.t) =
  let st = rt.st in
  (* The steps the running process has made count now, so the run's slices see only what its
     plugins have left. It starts a new slice when the run ends, against what is left then. *)
  Rt.end_slice st;
  let outer = st.sched and budget = st.budget in
  st.last_run <- st.last_run + 1;
  let s = Proc.create ~run:st.last_run ~outer mode in
  (* A run a plugin's code starts belongs to the plugin (D0085). *)
  let plugin = Option.bind outer.running (fun (p : Proc.process) -> p.plugin) in
  let p =
    Proc.process ~run:s.run ~pid:0 ~name:"main" ?plugin ~sites:st.sites ~callees:st.callees
      ~depth:st.depth ()
  in
  Option.iter (fun pl -> Proc.join pl p) plugin;
  let result = ref None in
  start s p (fun () ->
      result :=
        Some (match f () with v -> Ok v | exception e -> Error (e, Printexc.get_raw_backtrace ())));
  st.sched <- s;
  let depth = st.depth in
  let finished () =
    Option.is_some !result || match p.life with Alive -> false | Ended _ -> true
  in
  (* What [f] gave is read before the fibers still waiting are stopped, [f]'s among them. *)
  let ended, outcome =
    Fun.protect
      ~finally:(fun () ->
        (* The run's processes stop with it, and so their sockets close. *)
        List.iter (close_socket s) s.sockets;
        Hashtbl.iter (fun _ q -> Proc.give_up_fiber s q) s.procs;
        Proc.give_up_fiber s p;
        List.iter (fun (pl : Proc.plugin) -> Option.iter (Proc.give_up_fiber s) pl.root) s.plugins;
        stop_fibers s;
        st.sched <- outer;
        Rt.start_slice st budget)
      (fun () ->
        let outcome = drive st s ~finished in
        (!result, outcome))
  in
  load st p;
  let halted =
    List.exists (fun (pl : Proc.plugin) -> Option.is_some pl.ended) (Proc.plugins plugin)
  in
  match (ended, p.life, outcome) with
  | Some r, _, _ -> (r, s)
  | None, Ended _, _ when halted ->
      (* Its plugin ended, and the process that started the run stops too. *)
      (Error (V.Halted, Printexc.get_callstack 0), s)
  | None, Ended _, _ ->
      (* A link ended it while it waited: its crash is where the link was made, below the calls
         the run was started in. *)
      st.depth <- depth;
      (Error (linked s p, Printexc.get_callstack 0), s)
  | None, Alive, Error () -> (Error (stuck s p, Printexc.get_callstack 0), s)
  | None, Alive, Ok () -> Ice.fail "Sched.run_main: the main process stopped without finishing"

(** Runs [f] as a program's main process, with the actors it spawns, and gives what it gives. A
    crash in [f] is raised again here, with [f]'s trace. *)
let main (rt : Rt.t) (f : unit -> V.t) =
  match run_main rt (Plain { started = rt.st.started }) f with
  | Ok v, _ -> v
  | Error (e, trace), _ -> Printexc.raise_with_backtrace e trace

(** Waits until every other process in the run is idle: none is ready and none waits for time. *)
let settle (rt : Rt.t) =
  let s = rt.st.sched in
  Effect.perform (Proc.Suspend (fun wake -> s.settling <- s.settling @ [ wake ]))

(** {1 Messages} *)

(* Whether [r]'s deadline has passed. At the deadline itself the call has timed out, as the
   timer an awaiting caller sets would have said. *)
let late (r : V.reply) = Int64.compare (r.clock ()) r.deadline >= 0

(* Gives the caller its answer, unless the call has failed or timed out already. An answer
   that comes once the deadline has passed is dropped, and the call times out, so whether a
   reply counts never depends on when the caller awaits it (D0087). *)
let answer (reply : V.reply option) outcome =
  match reply with
  | None -> ()
  | Some r -> (
      match r.answer with
      | Pending wakers ->
          r.answer <- (if late r then Failed Timeout else outcome);
          List.iter (fun wake -> wake ()) wakers
      | Replied _ | Failed _ -> ())

let deliver (p : Proc.process) (env : Proc.envelope) =
  Queue.push env p.mailbox;
  match p.receiving with
  | Some wake ->
      p.receiving <- None;
      wake ()
  | None -> ()

(* The next message in [p]'s mailbox, waiting for one if it is empty. *)
let rec receive (p : Proc.process) =
  match Queue.take_opt p.mailbox with
  | Some env -> env
  | None ->
      Effect.perform (Proc.Suspend (fun wake -> p.receiving <- Some wake));
      receive p

type target =
  | Here of Proc.process
  | Gone of V.exit_reason
      (** it finished and its record is gone, or its run is over and it stopped with it *)

(* The process [ref_] names. An actor of a run this one is inside cannot be reached, since its run
   waits for this one to finish. *)
let target (s : Proc.t) ~at = function
  | V.Ref r when r.run = s.run -> (
      match Hashtbl.find_opt s.procs r.pid with Some p -> (r, Here p) | None -> (r, Gone Finished))
  | V.Ref r when Proc.inside s r.run ->
      V.crash at "%s was spawned outside this simulated run, so nothing in the run can reach it"
        (V.ref_text r)
  | V.Ref r -> (r, Gone Stopped)
  | v -> V.wrong "a Ref" v

(** Sends a cast, which nothing answers. One to an actor that has ended is dropped. *)
let cast (rt : Rt.t) ~at ref_ message args =
  match target rt.st.sched ~at ref_ with
  | _, Here ({ life = Alive; _ } as p) -> deliver p { message; args; reply = None }
  | _, (Here { life = Ended _; _ } | Gone _) -> ()

(* [ns] nanoseconds after [now], or the last moment there is. *)
let after now ns =
  if Int64.compare ns (Int64.sub Int64.max_int now) > 0 then Int64.max_int else Int64.add now ns

(** Sends a call, whose reply [await] waits for, until its deadline, [limit] from now. One to an
    actor that has ended fails at once with [Ended(Stopped)] (D0041), or [Ended(Finished)] if it
    finished (D0168). *)
let call (rt : Rt.t) ~at ?limit ref_ message args : V.reply =
  let s = rt.st.sched in
  let wait = Option.value limit ~default:(Int64.of_float (rt.st.call_timeout *. 1e9)) in
  let r, p = target s ~at ref_ in
  let reply : V.reply =
    {
      answer = Pending [];
      limit = wait;
      chosen = Option.is_some limit;
      deadline = after (now s) wait;
      clock = (fun () -> now s);
      callee = r;
      message;
    }
  in
  (match p with
  | Here ({ life = Alive; _ } as p) -> deliver p { message; args; reply = Some reply }
  | Here { life = Ended _; _ } -> reply.answer <- Failed (Ended Stopped)
  | Gone reason -> reply.answer <- Failed (Ended reason));
  reply

(** Crashes at [at] in a callback from C, which cannot wait, since C's frames lie under it (D0121).
*)
let no_wait (rt : Rt.t) ~at = if rt.st.callbacks > 0 then V.crash at "a callback from C cannot wait"

(** Waits for [reply]: the handler's result, or why the call failed. A reply from a run this one is
    inside cannot come until this run ends, so waiting for one crashes, as sending to that run's
    actors does (D0083). A reply from a run that has ended never comes: its actors stopped. *)
let await (rt : Rt.t) ~at (reply : V.reply) =
  no_wait rt ~at;
  let s = rt.st.sched in
  (match reply.answer with
  | Pending _ when reply.callee.run <> s.run ->
      if Proc.inside s reply.callee.run then
        V.crash at
          "%s's %s was called outside this simulated run, so its reply cannot come until the run \
           ends"
          (V.ref_text reply.callee) reply.message
      else answer (Some reply) (Failed (Ended Stopped))
  | Pending _ ->
      let timer = add_timer s reply.deadline (fun () -> answer (Some reply) (Failed Timeout)) in
      Effect.perform
        (Proc.Suspend
           (fun wake ->
             match reply.answer with
             | Pending wakers -> reply.answer <- Pending (wake :: wakers)
             | Replied _ | Failed _ -> wake ()));
      cancel s timer
  | Replied _ | Failed _ -> ());
  match reply.answer with
  | Replied v -> Ok v
  | Failed e -> Error e
  | Pending _ -> Ice.fail "Sched.await: woken before the reply"

(** What a crash says when a call it waited for failed: the actor, the message and why. A limit the
    program did not choose is explained, since nothing in the program shows it (D0152). *)
let failure (reply : V.reply) (e : V.call_error) =
  let call = Printf.sprintf "the call to %s's %s" (V.ref_text reply.callee) reply.message in
  match e with
  | Timeout ->
      Printf.sprintf "%s timed out after %s%s" call (V.duration_text reply.limit)
        (if reply.chosen then "" else "; `within` after a call sets another limit")
  | Ended _ -> Printf.sprintf "%s failed: %s" call (V.call_error_text e)

(** {1 Sleeping} *)

(** Waits [ns] nanoseconds on the run's clock, while other processes run. *)
let sleep (rt : Rt.t) ns =
  if Int64.compare ns 0L > 0 then begin
    let s = rt.st.sched in
    if not (Proc.simulated s) then send_output ();
    let at = Int64.add (now s) ns in
    Effect.perform (Proc.Suspend (fun wake -> ignore (add_timer s at wake)))
  end

(** Waits, at [at], until the manual clock [m] reaches [until], which only another process can make
    it do. *)
let sleep_manual (rt : Rt.t) ~at (m : V.manual) until =
  if Int64.compare m.now until < 0 then begin
    let s = rt.st.sched in
    let sleeper =
      match s.running with
      | Some p -> p.pid
      | None -> Ice.fail "Sched.sleep_manual: a sleep outside any process"
    in
    Effect.perform
      (Proc.Suspend
         (fun wake -> s.sleepers <- s.sleepers @ [ { clock = m; until; wake; sleeper; at } ]))
  end

(** Wakes the processes asleep on [m] until a time it has now reached, in the order they slept. *)
let advanced (rt : Rt.t) (m : V.manual) =
  let s = rt.st.sched in
  let due, later =
    List.partition
      (fun (z : Proc.sleeper) -> z.clock == m && Int64.compare z.until m.now <= 0)
      s.sleepers
  in
  s.sleepers <- later;
  List.iter (fun (z : Proc.sleeper) -> z.wake ()) due
