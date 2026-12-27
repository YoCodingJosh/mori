(* The lives of actors (D0041, D0047, D0081, D0084). An actor's process makes its state, then
   handles one message at a time from its mailbox, each to completion. Each spawn or restart
   starts a life of the actor, and links and monitors belong to the life that made them.

   A life ends when a handler crashes or finishes, when a link ends it, or when its supervisor
   restarts it beside a crashed sibling. When it ends, the call it was handling fails, its links end their
   other ends with the same reason, and its monitors send `down`. An actor that has ended for
   good fails the calls left in its mailbox too. A supervised one keeps them for the life its
   supervisor starts at once, so a message sent to it is never refused.

   An actor that finishes never lives again (D0168): its links carry nothing, its supervisor lets
   it go, and the run forgets it.

   A supervisor's work happens in the process whose crash set it off, as soon as the crash is
   known, rather than when the supervisor's own process next runs. Restarts that one crash
   causes in turn wait in a queue until the restarts before them are done. *)

open Mori_diag
module V = Value

(** {1 Reports} *)

(* A crash report goes to standard error, or in a simulated run waits to see whether the run
   fails (D0083). *)
let report (rt : Rt.t) text =
  let s = rt.st.sched in
  if Proc.simulated s then s.held <- text :: s.held
  else begin
    flush stdout;
    prerr_string text;
    flush stderr
  end

(* Why a link ends the other end's life, as the crash it causes says. *)
let linked_text (from : V.proc_ref) = function
  | V.Crashed why -> Printf.sprintf "linked to %s, which crashed: %s" (V.ref_text from) why
  | Stopped -> Printf.sprintf "linked to %s, which stopped" (V.ref_text from)
  | Finished -> Ice.fail "Life.linked_text: %s finished, which no link carries" (V.ref_text from)

(** {1 Lives} *)

(* A supervisor restarts at most 3 times within 5 seconds of the run's clock (D0047). *)
let window = 5_000_000_000L
let too_many = "more than 3 restarts within 5s"
let fail_call reason (env : Proc.envelope) = Sched.answer env.reply (V.Failed (Ended reason))
let alive (p : Proc.process) = match p.life with Alive -> true | Ended _ -> false

(* Whether link [l] still reaches the life it was made with. *)
let live (l : Proc.link) = l.other.gen = l.gen && alive l.other

(* Whether [c] is in the care of [sup]'s life [gen]. *)
let supervised_by (sup : Proc.process) ~gen (c : Proc.process) =
  match c.supervisor with Some l -> l.other == sup && l.gen = gen | None -> false

(** The message the runtime sends when a monitored actor ends (D0047). *)
let down_message = "down(_:reason:)"

(* Fires monitor [id] with [reason], unless it was cancelled or its watcher's life is over. *)
let down (rt : Rt.t) reason id =
  let s = rt.st.sched in
  match Hashtbl.find_opt s.monitors id with
  | None -> ()
  | Some m ->
      Hashtbl.remove s.monitors id;
      if m.watcher.gen = m.watcher_gen && alive m.watcher then
        Sched.deliver m.watcher
          {
            message = down_message;
            args =
              [|
                V.Monitor { made_in = s.run; number = id; watcher = m.watcher.pid };
                V.exit_reason_value reason;
              |];
            reply = None;
          }

(* An actor's process: its state, unless [made] says it is made already, then each message in
   turn, until a handler crashes or finishes. *)
let rec serve (rt : Rt.t) (p : Proc.process) (b : Proc.behavior) ~made () =
  let run f args = Rt.catching rt (fun () -> rt.st.apply Rt.no_site f args) in
  let rec loop () =
    let env = Sched.receive p in
    p.handling <- Some env;
    let handler =
      match Hashtbl.find_opt b.handlers env.message with
      | Some h -> h
      | None -> Ice.fail "Life.serve: `%s` has no handler `%s`" b.name env.message
    in
    match run handler (Array.concat [ [| p.state |]; p.header; env.args ]) with
    | Ok (V.Tuple [| state; result |]) ->
        p.handling <- None;
        if p.finishing then begin
          (* Before the reply, so whoever has it never finds the actor alive. *)
          end_life rt p V.Finished;
          Sched.answer env.reply (V.Replied result)
        end
        else begin
          p.state <- state;
          Sched.answer env.reply (V.Replied result);
          loop ()
        end
    | Ok v -> V.wrong "a handler's state and result" v
    | Error c -> crashed rt p c
  in
  if made then loop ()
  else
    match run b.init p.header with
    | Ok state ->
        p.state <- state;
        loop ()
    | Error c -> crashed rt p c

(* [p] crashed: its report goes out, and its life ends. *)
and crashed rt p (c : Rt.crashed) =
  let doing = match p.handling with Some env -> "handling " ^ env.message | None -> "starting" in
  report rt
    (Printf.sprintf "crash in %s %s: %s\n" (V.ref_text p.self) doing
       (Trace.report ~position:(Rt.where rt.st) ~bottom:Main c));
  end_life rt p (V.Crashed c.message)

(* [p]'s life ends with [reason]. A supervisor still in the life [p] was given to restarts it;
   otherwise it has ended for good. One that finished has always ended for good, and no longer
   needs a record: a [Ref] to an actor the run does not know is to one that finished. *)
and end_life rt (p : Proc.process) (reason : V.exit_reason) =
  match (reason, p.supervisor) with
  | Finished, (Some _ | None) ->
      close rt p reason ~keep:false;
      Hashtbl.remove rt.st.sched.procs p.pid
  | (Crashed _ | Stopped), Some sup when live sup ->
      close rt p reason ~keep:true;
      child_ended rt sup.other p reason
  | (Crashed _ | Stopped), (Some _ | None) -> close rt p reason ~keep:false

(* Ends [p]'s life: the call it was handling fails, and unless [keep], so do those in its
   mailbox. Then its links end their other ends, unless it finished, a supervisor's children end with it, and its
   monitors fire. The main program's end is the run's, which stops every actor without
   signals, so its links carry nothing. A plugin it was waiting for ends too, since nothing
   waits for its value any more, and so does a plugin whose statements it was running, since
   nothing else will finish them (D0085). The sockets it holds close (D0092). *)
and close rt (p : Proc.process) reason ~keep =
  let links = Proc.untie p.links in
  let links =
    match (p.behavior, p.job, reason) with
    | None, None, _ | _, _, V.Finished -> []
    | Some _, _, (V.Crashed _ | V.Stopped) | None, Some _, (V.Crashed _ | V.Stopped) -> links
  in
  let watched = Proc.untie p.watched_by and supervision = p.supervision in
  let gen = p.gen in
  let evaluating = p.evaluating in
  p.evaluating <- None;
  Option.iter
    (fun (pl : Proc.plugin) -> if Option.is_none pl.ended then pl.stop Stopped_with_caller)
    evaluating;
  p.life <- Ended reason;
  p.gen <- gen + 1;
  Proc.give_up_fiber rt.st.sched p;
  Proc.timers_ended rt.st.sched p;
  p.state <- V.Unit;
  p.supervisor <- None;
  p.supervision <- None;
  p.receiving <- None;
  Option.iter (fail_call reason) p.handling;
  p.handling <- None;
  if not keep then begin
    Queue.iter (fail_call reason) p.mailbox;
    Queue.clear p.mailbox
  end;
  List.iter
    (fun (l : Proc.link) -> if live l then linked_end rt l.other ~from:p.self ~site:l.site reason)
    links;
  Option.iter
    (fun (sv : Proc.supervision) ->
      List.iter
        (fun c ->
          if alive c && supervised_by p ~gen c then linked_end rt c ~from:p.self ~site:None reason)
        (Proc.children sv))
    supervision;
  (* Oldest first, the order they were made in. *)
  List.iter (down rt reason) (List.rev watched);
  Option.iter (fun (j : Proc.job) -> j.over ()) p.job;
  Sched.close_held rt.st.sched p;
  Option.iter (end_plugin p reason) p.plugin

(* [p], which belongs to [pl], has ended with [reason]. When [p] was running [pl]'s statements
   and [pl] has not ended, a link ended [p]: its continuation is gone, so [pl] ends now with
   the link's crash, rather than when nothing else is left to run. *)
and end_plugin (p : Proc.process) reason (pl : Proc.plugin) =
  match (pl.root, pl.ended) with
  | Some root, None when root == p ->
      let why = match p.cause with Some (why, _) -> why | None -> V.exit_reason_text reason in
      pl.stop (Crashed_with why)
  | (Some _ | None), (Some _ | None) -> ()

(* A link to [from], made at [site], ends [q]'s life with [from]'s reason. *)
and linked_end rt (q : Proc.process) ~from ~site reason =
  let why = linked_text from reason in
  let crash heading =
    let where = match site with Some at -> "\n  at " ^ Rt.where rt.st at | None -> "" in
    report rt (Printf.sprintf "%s: %s%s\n" heading why where)
  in
  (match (reason, q.behavior, q.job) with
  | V.Crashed _, _, Some job -> crash (job.heading ())
  | V.Crashed _, Some _, None -> crash ("crash in " ^ V.ref_text q.self)
  | V.Crashed _, None, None | (V.Stopped | V.Finished), _, _ -> ());
  q.cause <- Some (why, site);
  end_life rt q reason

(* [child], in [sup]'s care, ended with [reason], and waits for [sup] to restart it. *)
and child_ended rt sup child reason =
  let s = rt.st.sched in
  Queue.push { Proc.sup; sup_gen = sup.gen; child; gen = child.gen; reason } s.exits;
  if not s.restarting then begin
    s.restarting <- true;
    Fun.protect
      ~finally:(fun () -> s.restarting <- false)
      (fun () ->
        while not (Queue.is_empty s.exits) do
          restart_for rt (Queue.take s.exits)
        done)
  end

(* What [sup]'s strategy makes of [child]'s end, unless a restart already started a new life
   for it: it restarts [child] and the siblings its strategy names, or crashes when that would
   be more than 3 restarts within 5 seconds (D0047). *)
and restart_for rt ({ sup; sup_gen; child; gen; reason } : Proc.exit) =
  match (child.life, sup.supervision) with
  | Ended _, Some sv when child.gen = gen && sup.gen = sup_gen && alive sup ->
      if note_restart rt sv then begin
        let again = chosen sv child in
        List.iter (fun c -> if c != child && alive c then close rt c V.Stopped ~keep:true) again;
        (* Stopping a sibling can end the supervisor, through a link to it. Then only a restart
           of the supervisor, whose next life takes its children again, gives them another. *)
        if sup.gen = sup_gen && alive sup then List.iter (restart rt sup) again
        else if not (restarts_later rt sup) then
          List.iter (fun c -> give_up c (if c == child then reason else V.Stopped)) again
      end
      else begin
        give_up child reason;
        report rt (Printf.sprintf "crash in %s: %s\n" (V.ref_text sup.self) too_many);
        end_life rt sup (V.Crashed too_many)
      end
  | Ended _, (Some _ | None) when child.gen = gen -> give_up child reason
  | Ended _, (Some _ | None) | Alive, (Some _ | None) -> ()

(* Starts [c]'s next life under [sup], with the mailbox its last one left. *)
and restart rt (sup : Proc.process) (c : Proc.process) =
  match (c.life, c.behavior) with
  | (Alive | Ended Finished), _ -> ()
  | Ended _, None -> Ice.fail "Life.restart: the main process has no supervisor"
  | Ended _, Some b -> (
      c.life <- Alive;
      c.state <- V.Unit;
      c.depth <- 0;
      c.cause <- None;
      c.supervisor <- Some { other = sup; gen = sup.gen; site = None };
      match b.at_once with
      | None -> Sched.start rt.st.sched c (serve rt c b ~made:false)
      | Some make -> (
          match Rt.catching rt (fun () -> make c c.header) with
          | Ok state ->
              c.state <- state;
              Sched.start rt.st.sched c (serve rt c b ~made:true)
          | Error crash -> crashed rt c crash))

(* The children a supervisor restarts when [child] crashes, in the order it lists them. *)
and chosen (sv : Proc.supervision) child =
  match sv.strategy with
  | One_for_one -> [ child ]
  | One_for_all -> Proc.children sv
  | Rest_for_one ->
      let rec from = function
        | [] -> []
        | c :: rest -> if c == child then c :: rest else from rest
      in
      from (Proc.children sv)

(* Counts a restart, and says whether it is within the limit: no more than 3 in 5 seconds of
   the run's clock. *)
and note_restart rt (sv : Proc.supervision) =
  let now = Sched.now rt.st.sched in
  let recent = List.filter (fun t -> Int64.compare (Int64.sub now t) window < 0) sv.recent in
  sv.recent <- recent @ [ now ];
  let within = List.length sv.recent <= 3 in
  if within then sv.restarts <- sv.restarts + 1;
  within

(* Whether [sup]'s own supervisor has yet to act on its end, and may restart it. *)
and restarts_later rt (sup : Proc.process) =
  Queue.fold (fun later (e : Proc.exit) -> later || e.child == sup) false rt.st.sched.exits

(* A child its supervisor will not restart: the calls waiting for its next life fail. *)
and give_up (child : Proc.process) reason =
  Queue.iter (fail_call reason) child.mailbox;
  Queue.clear child.mailbox

(** Starts an actor with its header's values and gives its [Ref]. Its state is made in its own
    process, before its first message, or for a supervisor before this returns: a crash there is the
    caller's. *)
let spawn (rt : Rt.t) (b : Proc.behavior) header =
  let s = rt.st.sched in
  let pid = s.next_pid in
  s.next_pid <- pid + 1;
  (* An actor a plugin's process spawns belongs to the plugin (D0085). *)
  let plugin = Option.bind s.running (fun (q : Proc.process) -> q.plugin) in
  let p =
    Proc.process ~run:s.run ~pid ~name:b.name ~behavior:b ~header ?plugin
      ~sites:(Array.make 16 Rt.no_site) ~callees:(Array.make 16 0) ~depth:0 ()
  in
  Option.iter (fun pl -> Proc.join pl p) plugin;
  Hashtbl.replace s.procs pid p;
  (match b.at_once with
  | None -> Sched.start s p (serve rt p b ~made:false)
  | Some make -> (
      match make p header with
      | state ->
          p.state <- state;
          Sched.start s p (serve rt p b ~made:true)
      | exception (V.Crash { message; _ } as e) ->
          close rt p (V.Crashed message) ~keep:false;
          raise e));
  V.Ref p.self

(** Starts a process that runs [body] and takes no messages, as a server's and each request's do
    (D0092), and gives it before it runs. Its life ends for the reason [body] gives. It belongs to
    the running process's plugin, as an actor it spawned would. *)
let start_process (rt : Rt.t) ~name job (body : unit -> V.exit_reason) =
  let s = rt.st.sched in
  let pid = s.next_pid in
  s.next_pid <- pid + 1;
  let plugin = Option.bind s.running (fun (q : Proc.process) -> q.plugin) in
  let p =
    Proc.process ~run:s.run ~pid ~name ~job ?plugin ~sites:(Array.make 16 Rt.no_site)
      ~callees:(Array.make 16 0) ~depth:0 ()
  in
  Option.iter (fun pl -> Proc.join pl p) plugin;
  Sched.start s p (fun () -> end_life rt p (body ()));
  p

(** Ends the running actor's life once its handler returns (D0168). *)
let finish (rt : Rt.t) = (Sched.running rt.st.sched).finishing <- true

(** {1 Links and monitors} *)

(** Ties the running process's life to that of the actor [ref_] names, at [at] (D0047). Linking to
    an actor that has crashed or stopped crashes at once. One that has finished leaves nothing to
    link to, as if it had been linked before it finished. *)
let link (rt : Rt.t) ~at ref_ =
  let s = rt.st.sched in
  let me = Sched.running s in
  let ended (r : V.proc_ref) reason =
    V.crash at "cannot link to %s, which has already ended: %s" (V.ref_text r)
      (V.exit_reason_text reason)
  in
  match Sched.target s ~at ref_ with
  | _, Gone Finished -> ()
  | r, (Gone reason | Here { life = Ended reason; _ }) -> ended r reason
  | _, Here p when p == me -> ()
  | _, Here p ->
      Proc.tie me.links ~live { other = p; gen = p.gen; site = Some at };
      Proc.tie p.links ~live { other = me; gen = me.gen; site = Some at }

(** Asks for `down` when the actor [ref_] names ends, and gives the monitor. The running process
    must be an actor that handles `down`. An actor that has already ended is reported at once. *)
let monitor (rt : Rt.t) ~at ref_ =
  let s = rt.st.sched in
  let me = Sched.running s in
  (match me.behavior with
  | Some b when b.takes_down -> ()
  | Some b when Hashtbl.mem b.handlers down_message ->
      V.crash at
        "%s's `down` does not take a `Monitor` and an `ExitReason`, so it cannot monitor an actor"
        b.name
  | Some b -> V.crash at "%s has no `down` handler, so it cannot monitor an actor" b.name
  | None -> V.crash at "the main program takes no messages, so it cannot monitor an actor");
  let id = s.next_monitor in
  s.next_monitor <- id + 1;
  (* One on an actor that has ended fires at once, through the table like any other. *)
  let watch watched =
    Hashtbl.replace s.monitors id { watcher = me; watcher_gen = me.gen; watched }
  in
  (match Sched.target s ~at ref_ with
  | _, Here ({ life = Alive; _ } as p) ->
      watch (Some p);
      Proc.tie p.watched_by id ~live:(fun id ->
          match Hashtbl.find_opt s.monitors id with
          | Some m when m.watcher.gen = m.watcher_gen -> true
          | Some _ ->
              Hashtbl.remove s.monitors id;
              false
          | None -> false)
  | _, (Here { life = Ended reason; _ } | Gone reason) ->
      watch None;
      down rt reason id);
  V.Monitor { made_in = s.run; number = id; watcher = me.pid }

(* Whether [env] is the `down` of monitor [m]. *)
let is_down (m : V.monitor_ref) (env : Proc.envelope) =
  env.message = down_message
  &&
  match env.args with
  | [| V.Monitor sent; _ |] -> sent.made_in = m.made_in && sent.number = m.number
  | _ -> false

(** Cancels monitor [m], and takes back the `down` it sent, if its watcher has not handled it yet,
    whichever process cancels it. One made outside a simulated run cannot be cancelled inside it,
    since its run waits for this one, and one whose run has ended has nothing left to cancel
    (D0089). *)
let demonitor (rt : Rt.t) ~at (m : V.monitor_ref) =
  let s = rt.st.sched in
  let unsend (p : Proc.process) =
    let kept =
      Queue.fold (fun kept env -> if is_down m env then kept else env :: kept) [] p.mailbox
    in
    Queue.clear p.mailbox;
    List.iter (fun env -> Queue.push env p.mailbox) (List.rev kept)
  in
  if m.made_in = s.run then begin
    (match Hashtbl.find_opt s.monitors m.number with
    | Some watch ->
        Hashtbl.remove s.monitors m.number;
        Option.iter
          (fun (p : Proc.process) ->
            p.watched_by.all <- List.filter (fun n -> n <> m.number) p.watched_by.all;
            p.watched_by.count <- List.length p.watched_by.all)
          watch.watched
    | None -> ());
    (* A `down` already sent waits in the watcher's mailbox, and the monitor has left the table. *)
    Option.iter unsend (Hashtbl.find_opt s.procs m.watcher)
  end
  else if Proc.inside s m.made_in then
    V.crash at "%s was made outside this simulated run, so nothing in the run can cancel it"
      (V.monitor_text m)

(** {1 Supervisors} *)

(* std/supervisor's [Strategy], by constructor. *)
let strategy_of = function
  | V.Con { name = "OneForOne"; _ } -> Proc.One_for_one
  | V.Con { name = "OneForAll"; _ } -> Proc.One_for_all
  | V.Con { name = "RestForOne"; _ } -> Proc.Rest_for_one
  | v -> V.wrong "a supervisor's Strategy" v

(* Whether [c] may still live, now or once restarted. *)
let may_live (c : Proc.process) =
  match c.life with Ended Finished -> false | Alive | Ended (Crashed _ | Stopped) -> true

(* The actor [ref_] names, for [me] to supervise, or [None] if it has finished. *)
let child_of (rt : Rt.t) ~at (me : Proc.process) ref_ =
  match Sched.target rt.st.sched ~at ref_ with
  | _, Here c ->
      (match c.supervisor with
      | Some l when live l && l.other != me ->
          V.crash at "%s already has a supervisor, %s" (V.ref_text c.self) (V.ref_text l.other.self)
      | Some _ | None -> ());
      Some c
  | _, Gone Finished -> None
  | r, Gone (Stopped | Crashed _) -> V.crash at "%s belongs to a run that has ended" (V.ref_text r)

(* Puts [c], which is among [me]'s children, in its care. *)
let adopt rt ~at (me : Proc.process) sv (c : Proc.process) =
  match c.life with
  | Alive -> c.supervisor <- Some { other = me; gen = me.gen; site = None }
  | Ended _ -> if note_restart rt sv then restart rt me c else V.crash at "%s" too_many

(** Makes [me] a supervisor of the actors [children] name, by [strategy] (D0047). It runs in the
    caller of `Supervisor.start`, at [at], or in [me] when its own supervisor restarts it. A child
    that has already crashed or stopped is restarted at once, and one that has finished is passed
    over (D0168). *)
let supervise (rt : Rt.t) ~at (me : Proc.process) strategy children =
  (* Every child is checked before any is taken, so a mistake leaves the others as they were. *)
  let children =
    let seen = Hashtbl.create 16 in
    List.filter
      (fun (c : Proc.process) ->
        if Hashtbl.mem seen c.pid then false
        else begin
          Hashtbl.add seen c.pid ();
          true
        end)
      (List.filter_map (child_of rt ~at me) children)
  in
  let sv : Proc.supervision = { strategy; children = Proc.no_ties (); restarts = 0; recent = [] } in
  List.iter (Proc.tie sv.children ~live:may_live) children;
  me.supervision <- Some sv;
  List.iter (adopt rt ~at me sv) children

(* The first supervision of [me], which `spawn Supervisor()` made, unless `Supervisor.add` was
   called before it ran. *)
let supervise_nothing rt ~at (me : Proc.process) =
  if Option.is_none me.supervision then supervise rt ~at me Proc.One_for_one []

(* Whether [p] is [c], or in the care of an actor that is, at any depth. *)
let rec within_care_of (c : Proc.process) (p : Proc.process) =
  p == c
  ||
  match p.supervisor with
  | Some l when live l -> within_care_of c l.other
  | Some _ | None -> false

(** Puts the actor [child] names last among the children of the supervisor [ref_] names, from the
    caller's process, at [at] (D0168). One that has crashed already is restarted at once, and one
    that has finished is passed over. *)
let add_child (rt : Rt.t) ~at child ref_ =
  match Sched.target rt.st.sched ~at ref_ with
  | r, (Gone reason | Here { life = Ended reason; _ }) ->
      V.crash at "cannot add a child to %s, which has already ended: %s" (V.ref_text r)
        (V.exit_reason_text reason)
  | _, Here sup -> (
      supervise_nothing rt ~at sup;
      match (child_of rt ~at sup child, sup.supervision) with
      | None, _ -> ()
      | Some _, None -> Ice.fail "Life.add_child: %s supervises nothing" (V.ref_text sup.self)
      | Some { supervisor = Some l; _ }, Some _ when live l -> ()
      | Some c, Some sv ->
          if within_care_of c sup then
            V.crash at "%s cannot be in its own care, through %s" (V.ref_text c.self)
              (V.ref_text sup.self);
          Proc.tie sv.children ~live:may_live c;
          adopt rt ~at sup sv c)

(** How many restarts the running supervisor's life has made. *)
let restarts (rt : Rt.t) =
  match (Sched.running rt.st.sched).supervision with
  | Some sv -> V.Int sv.restarts
  | None -> Ice.fail "Life.restarts: the running process supervises nothing"

(* What a supervisor does. Its header is the strategy and the children, and each of its lives
   takes the children as it starts, in the process that starts it: the caller of
   `Supervisor.start`, or the process whose crash made its own supervisor restart it. So a
   message sent to a child is never refused for want of a supervisor. Its state is the
   runtime's, and its one handler counts its restarts. *)
let supervisor_behavior (rt : Rt.t) ~at : Proc.behavior =
  let handlers = Hashtbl.create 1 in
  Hashtbl.replace handlers "restarts()"
    (V.Native
       {
         name = "Supervisor.restarts()";
         arity = 3;
         fn = (fun args -> V.Tuple [| args.(0); restarts rt |]);
       });
  let take me header =
    supervise rt ~at me (strategy_of header.(0)) (Array.to_list (V.to_list header.(1)));
    V.Unit
  in
  { name = "Supervisor"; init = V.Unit; at_once = Some take; handlers; takes_down = false }

(** Starts a supervisor of the actors [children] name, by [strategy], called at [at], and gives its
    [Ref] once it has taken them, so a child that crashes from then on is restarted in place. *)
let start_supervisor (rt : Rt.t) ~at strategy children =
  spawn rt (supervisor_behavior rt ~at) [| strategy; children |]
