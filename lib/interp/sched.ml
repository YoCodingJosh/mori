(* The scheduler (D0041, M8). One thread runs every process in turn: the program's main
   process, and one per actor. A process runs until it waits, for a reply, a message or
   time, or until it has made [Rt.slice] calls and loop steps, and then the process that
   became ready first runs next. Every choice of what runs goes through [pick], so Phase 2
   can make it from a seed (D0048).

   An actor's process starts its state, then handles one message at a time from its
   mailbox, each to completion, as D0041 says. A crash in a handler ends the actor: its
   report goes to standard error, and the call it was handling fails with
   [Ended(Crashed(reason))], as do the calls still in its mailbox. A call sent after it
   ended fails with [Ended(Stopped)], and a cast to it is dropped (D0081).

   The program ends when its main process does, and the actors still running stop. *)

open Mori_diag
module V = Value

(** {1 Choosing what runs} *)

(* The one place a scheduling choice is made: the process that became ready first. *)
let pick (s : Proc.t) = Queue.take_opt s.ready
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
   continuation waits until the waker it gives is called. *)
let start (s : Proc.t) (p : Proc.process) body =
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
                  register (fun () -> ready s { proc = p; run = (fun () -> continue k ()) }))
          | _ -> None);
    }
  in
  ready s { proc = p; run = (fun () -> match_with body () handler) }

(** {1 Timers} *)

let add_timer (s : Proc.t) at fire =
  let timer : Proc.timer = { at; fire } in
  let rec insert = function
    | [] -> [ timer ]
    | (t : Proc.timer) :: rest when t.at <= at -> t :: insert rest
    | later -> timer :: later
  in
  s.timers <- insert s.timers;
  timer

let cancel (s : Proc.t) timer = s.timers <- List.filter (fun t -> t != timer) s.timers

(* Fires each timer whose time has come, soonest first. *)
let expire (s : Proc.t) =
  if s.timers <> [] then begin
    let now = Unix.gettimeofday () in
    let rec go () =
      match s.timers with
      | t :: rest when t.at <= now ->
          s.timers <- rest;
          t.fire ();
          go ()
      | _ :: _ | [] -> ()
    in
    go ()
  end

(** {1 Running} *)

(* Runs ready processes until [finished] holds, waiting for the next timer when none is
   ready. [Error ()] when nothing is ready and nothing will be: every process waits for
   something only another process could do. *)
let rec drive (st : Rt.state) (s : Proc.t) ~finished =
  if finished () then Ok ()
  else begin
    expire s;
    match pick s with
    | Some task ->
        load st task.proc;
        s.running <- Some task.proc;
        st.budget <- Rt.slice;
        task.run ();
        s.running <- None;
        save st task.proc;
        drive st s ~finished
    | None -> (
        match s.timers with
        | t :: _ ->
            let wait = t.at -. Unix.gettimeofday () in
            if wait > 0. then Unix.sleepf wait;
            drive st s ~finished
        | [] -> Error ())
  end

(** Runs [f] as a program's main process, with the actors it spawns, and gives what it gives. The
    actors still running when it returns are stopped. A crash in [f] is raised again here, with the
    run's record of calls as it was when [f] crashed, so its trace is [f]'s. *)
let main (rt : Rt.t) (f : unit -> V.t) =
  let st = rt.st in
  let outer = st.sched in
  let s = Proc.create () in
  st.sched <- s;
  let p = Proc.process ~pid:0 ~name:"main" ~sites:st.sites ~callees:st.callees ~depth:st.depth () in
  let result = ref None in
  start s p (fun () ->
      result :=
        Some (match f () with v -> Ok v | exception e -> Error (e, Printexc.get_raw_backtrace ())));
  let outcome = drive st s ~finished:(fun () -> Option.is_some !result) in
  load st p;
  st.sched <- outer;
  match (!result, outcome) with
  | Some (Ok v), _ -> v
  | Some (Error (e, trace)), _ -> Printexc.raise_with_backtrace e trace
  | None, Error () -> (
      (* Waiting on a reply has a deadline, so only a sleep on a manual clock waits forever. *)
      match List.find_opt (fun (z : Proc.sleeper) -> z.sleeper = p.pid) s.sleepers with
      | Some z ->
          V.crash z.at
            "this sleep never ends: it waits for a manual clock to move, and every process that \
             could move it is waiting too"
      | None -> Ice.fail "Sched.main: every process waits, and the main process on no clock")
  | None, Ok () -> Ice.fail "Sched.main: the main process stopped without finishing"

(** {1 Messages} *)

(* Gives the waiting caller its answer, unless it has stopped waiting. *)
let answer (reply : V.reply option) outcome =
  match reply with
  | None -> ()
  | Some r -> (
      match r.answer with
      | Pending wakers ->
          r.answer <- outcome;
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

(* [p] crashed: its report goes to standard error, and every call waiting on it fails with
   the reason. *)
let crashed (rt : Rt.t) (p : Proc.process) (c : Rt.crashed) =
  let doing = match p.handling with Some env -> "handling " ^ env.message | None -> "starting" in
  flush stdout;
  Printf.eprintf "crash in %s %s: %s\n%!" (V.ref_text p.self) doing
    (Trace.report ~position:rt.st.position ~bottom:Main c);
  let reason = V.Crashed c.message in
  p.life <- Ended reason;
  let fail (env : Proc.envelope) = answer env.reply (V.Failed (Ended reason)) in
  Option.iter fail p.handling;
  p.handling <- None;
  Queue.iter fail p.mailbox;
  Queue.clear p.mailbox

(* An actor's process: its state, then each message in turn, until a handler crashes. *)
let serve (rt : Rt.t) (p : Proc.process) (b : Proc.behavior) () =
  let run f args = Rt.catching rt (fun () -> rt.st.apply Rt.no_site f args) in
  let rec loop () =
    let env = receive p in
    p.handling <- Some env;
    let handler =
      match Hashtbl.find_opt b.handlers env.message with
      | Some h -> h
      | None -> Ice.fail "Sched.serve: `%s` has no handler `%s`" b.name env.message
    in
    match run handler (Array.concat [ [| p.state |]; p.header; env.args ]) with
    | Ok (V.Tuple [| state; result |]) ->
        p.state <- state;
        p.handling <- None;
        answer env.reply (V.Replied result);
        loop ()
    | Ok v -> V.wrong "a handler's state and result" v
    | Error c -> crashed rt p c
  in
  match run b.init p.header with
  | Ok state ->
      p.state <- state;
      loop ()
  | Error c -> crashed rt p c

(** Starts an actor with its header's values and gives its [Ref]. Its state is made in its own
    process, before its first message. *)
let spawn (rt : Rt.t) (b : Proc.behavior) header =
  let s = rt.st.sched in
  let pid = s.next_pid in
  s.next_pid <- pid + 1;
  let p =
    Proc.process ~pid ~name:b.name ~behavior:b ~header ~sites:(Array.make 16 Rt.no_site)
      ~callees:(Array.make 16 0) ~depth:0 ()
  in
  Hashtbl.replace s.procs pid p;
  start s p (serve rt p b);
  V.Ref p.self

let target (s : Proc.t) = function
  | V.Ref r -> (
      match Hashtbl.find_opt s.procs r.pid with
      | Some p -> (r, p)
      | None -> Ice.fail "Sched.target: no process %d" r.pid)
  | v -> V.wrong "a Ref" v

(** Sends a cast, which nothing answers. One to an actor that has ended is dropped. *)
let cast (rt : Rt.t) ref_ message args =
  let _, p = target rt.st.sched ref_ in
  match p.life with Alive -> deliver p { message; args; reply = None } | Ended _ -> ()

(** Sends a call, whose reply [await] waits for, until its deadline. One to an actor that has ended
    fails at once with [Ended(Stopped)] (D0041). *)
let call (rt : Rt.t) ref_ message args : V.reply =
  let s = rt.st.sched in
  let r, p = target s ref_ in
  let reply : V.reply =
    {
      answer = Pending [];
      deadline = Unix.gettimeofday () +. rt.st.call_timeout;
      callee = r;
      message;
    }
  in
  (match p.life with
  | Alive -> deliver p { message; args; reply = Some reply }
  | Ended _ -> reply.answer <- Failed (Ended Stopped));
  reply

(** Waits for [reply]: the handler's result, or why the call failed. *)
let await (rt : Rt.t) (reply : V.reply) =
  (match reply.answer with
  | Pending _ ->
      let s = rt.st.sched in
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

(** What a crash says when a call it waited for failed: the actor, the message and why. *)
let failure (reply : V.reply) e =
  Printf.sprintf "the call to %s's %s failed: %s" (V.ref_text reply.callee) reply.message
    (V.call_error_text e)

(** {1 Time} *)

(** Waits [seconds] of real time, while other processes run. *)
let sleep (rt : Rt.t) seconds =
  if seconds > 0. then begin
    let s = rt.st.sched in
    let at = Unix.gettimeofday () +. seconds in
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
