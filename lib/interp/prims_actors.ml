(* The primitives of actors (D0041, D0047) and of std/time's `ManualClock`: awaiting tasks,
   links, monitors, std/supervisor's `Supervisor`, the `Show` of a `Ref` and a `Monitor`
   (D0064), and the manual clock's handlers. A manual clock's state is the `Clock` its
   `clock()` hands out, so every reader sees the time the actor moved it to. *)

open Prim
module V = Value

let task = function V.Task r -> r | v -> V.wrong "a Task" v

(* The task's result, or a crash saying which call failed and why. *)
let await rt at t =
  let reply = task t in
  match Sched.await rt ~at reply with
  | Ok v -> v
  | Error e -> V.crash at "%s" (Sched.failure reply e)

let ref_text = function V.Ref r -> str (V.ref_text r) | v -> V.wrong "a Ref" v
let monitor = function V.Monitor m -> m | v -> V.wrong "a Monitor" v
let manual = function V.Handle (Manual_clock m) -> m | v -> V.wrong "a manual clock" v

let advance rt at clock step =
  let m = manual clock in
  (match step with
  | V.Duration ns when Int64.compare ns 0L < 0 ->
      V.crash at "a manual clock cannot go back, so it cannot advance by %s" (Debug_text.value step)
  | V.Duration ns -> m.now <- Num.add at m.now ns
  | v -> V.wrong "a Duration" v);
  Sched.advanced rt m;
  V.Instant m.now

let entries : entry list =
  [
    rt_at "Task.await()" (fun rt at -> A1 (await rt at));
    (* In the tasks' order, whatever order their replies came in. *)
    rt_at "Task.await_all(_:)" (fun rt at ->
        A1
          (fun tasks ->
            Sched.no_wait rt ~at;
            V.list (Array.map (await rt at) (V.to_list tasks))));
    pure "Ref.show" (A1 ref_text);
    pure "Ref.debug" (A1 ref_text);
    (* What `finish` lowers to, before the handler returns. *)
    with_rt "finish" (fun rt ->
        A0
          (fun () ->
            Life.finish rt;
            V.Unit));
    rt_at "link(_:)" (fun rt at ->
        A1
          (fun r ->
            Life.link rt ~at r;
            r));
    rt_at "monitor(_:)" (fun rt at -> A1 (Life.monitor rt ~at));
    rt_at "demonitor(_:)" (fun rt at ->
        A1
          (fun m ->
            Life.demonitor rt ~at (monitor m);
            V.Unit));
    pure "Monitor.show" (A1 (fun m -> str (V.monitor_text (monitor m))));
    pure "Monitor.debug" (A1 (fun m -> str (V.monitor_text (monitor m))));
    rt_at "supervisor.Supervisor.start(strategy:children:)" (fun rt at ->
        A2 (Life.start_supervisor rt ~at));
    rt_at "supervisor.Supervisor.add(_:to:)" (fun rt at ->
        A2
          (fun child sup ->
            Life.add_child rt ~at child sup;
            child));
    (* `spawn Supervisor()` makes a supervisor of nothing. *)
    rt_at "supervisor.Supervisor.init" (fun rt at ->
        A0
          (fun () ->
            Life.supervise_nothing rt ~at (Sched.running rt.st.sched);
            V.Unit));
    with_rt "supervisor.Supervisor.restarts()" (fun rt -> A1 (fun _ -> Life.restarts rt));
    (* A manual clock starts at its zero, and moves only when `advance` moves it. *)
    pure "time.ManualClock.init" (A0 (fun () -> V.Handle (Manual_clock { now = 0L })));
    pure "time.ManualClock.now()" (A1 (fun c -> V.Instant (manual c).now));
    rt_at "time.ManualClock.advance(by:)" (fun rt at -> A2 (advance rt at));
    pure "time.ManualClock.clock()" (A1 Fun.id);
  ]
