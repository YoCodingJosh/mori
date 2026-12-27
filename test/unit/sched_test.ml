(* Calls that time out (D0041). A call waits 5 s for its reply, which a cram test would spend
   waiting, so these runs give calls a shorter deadline. The actors sleep on the real clock,
   so each deadline falls a quarter second from the reply it races. *)

open Mori_interp

(* Checks and runs the script [text] with calls that wait [timeout] seconds, printing what it
   prints and then how it crashed, if it did. *)
let run ~timeout text =
  let r =
    Mori_resolve.Resolver.resolve ~read:(fun _ -> None) ~root:"/p" ~path:"/p/main.mori" text
  in
  let c = Mori_types.Checker.check r in
  match List.filter Mori_diag.Diagnostic.is_error c.diagnostics with
  | _ :: _ -> print_endline "the script has errors"
  | [] -> (
      let program = Mori_core.Litems.program c.env r.program r.main in
      let rt = Rt.create ~call_timeout:timeout ~args:[] () in
      match Rt.catching rt (fun () -> Eval.run rt program) with
      | Ok () -> ()
      | Error crashed -> print_endline ("crash: " ^ crashed.message))

let slow =
  {|
actor Slow(clock: Clock) {
  on answer(after wait: Duration) -> Int {
    clock.sleep(for: wait)
    1
  }
}

let slow = spawn Slow(clock: env.clock)
|}

let%expect_test "a call that waits too long fails, and a later one is answered" =
  run ~timeout:0.5
    (slow
   ^ {|
print("#{try slow.answer(after: 750ms)}")
// Sent while the actor still sleeps; answered before its own deadline.
print("#{try slow.answer(after: 0s)}")
|}
    );
  [%expect {|
    Err(timed out)
    Ok(1)
    |}]

let%expect_test "a plain call that times out crashes the caller" =
  run ~timeout:0.25 (slow ^ {|
print("#{slow.answer(after: 500ms)}")
|});
  [%expect
    {| crash: the call to Slow#1's answer(after:) timed out after 250ms; `within` after a call sets another limit |}]

let%expect_test "two actors waiting on each other time out rather than hang" =
  run ~timeout:0.25
    {|
actor Ping {
  on ask(_ other: Ref[Pong], back: Ref[Ping]) -> Int {
    other.ask(back) + 1
  }

  on hello() -> Int {
    1
  }
}

actor Pong {
  on ask(_ other: Ref[Ping]) -> Int {
    other.hello()
  }
}

let ping = spawn Ping()
print("#{try ping.ask(spawn Pong(), back: ping)}")
|};
  [%expect {| Err(timed out) |}]

let%expect_test "ending a life in a nested run removes its outer timer and preserves ties" =
  let rt = Rt.create ~args:[] () in
  let mode () = Proc.Simulated { choices = Splitmix.make 42L; now = 0L } in
  let outer = Proc.create ~run:1 ~output:(Mori_interp.Output.make ()) (mode ()) in
  let arm pid at =
    let p = Proc.process ~run:1 ~pid ~name:"worker" ~sites:[||] ~callees:[||] ~depth:0 () in
    outer.running <- Some p;
    let timer = Sched.add_timer outer at (fun () -> Printf.printf "wake %d\n" pid) in
    outer.running <- None;
    (p, timer)
  in
  let _, first = arm 1 10L in
  let _, cancelled = arm 2 10L in
  let ended, _ = arm 3 20L in
  let _ = arm 4 10L in
  let _ = arm 5 30L in
  Sched.cancel outer cancelled;
  rt.st.sched <- Proc.create ~outer ~run:2 ~output:(Mori_interp.Output.make ()) (mode ());
  Life.close rt ended Value.Stopped ~keep:false;
  rt.st.sched <- outer;
  Proc.expire outer;
  Printf.printf "%d pending\n" (List.length outer.timers);
  Sched.wait_until outer 10L;
  Proc.expire outer;
  Sched.cancel outer first;
  Sched.wait_until outer 30L;
  Proc.expire outer;
  [%expect {|
    3 pending
    wake 1
    wake 4
    wake 5
    |}]

(* Code that runs while compiling is stopped by its steps, or by the time for one whose steps are
   slow (D0155). Test/cram/comptime.t has the first; the second would take 10 s there. *)
let%expect_test "an allowance runs out of steps or of time" =
  let from = { Mori_diag.Span.file = 0; start = 0; stop = 1 } in
  let steps ~left ~until =
    let st = (Rt.create ~args:[] ()).st in
    let allowance : Rt.allowance =
      { from; left; until; bytes = max_int; samples = 0; ran_out = None }
    in
    st.allowance <- Some allowance;
    Rt.start_slice st Proc.slice;
    let rec go n =
      if n = 10_000 then n
      else match Rt.tick st with () -> go (n + 1) | exception Value.Crash _ -> n
    in
    let made = go 0 in
    let again =
      match Rt.tick st with () -> "goes on" | exception Value.Crash _ -> "stays stopped"
    in
    Printf.printf "%d steps, %s, %s\n" made
      (match allowance.ran_out with
      | Some Steps -> "out of steps"
      | Some Seconds -> "out of time"
      | Some Bytes -> "out of memory"
      | None -> "not out")
      again
  in
  steps ~left:10 ~until:infinity;
  steps ~left:5000 ~until:infinity;
  steps ~left:50_000 ~until:0.;
  steps ~left:50_000 ~until:infinity;
  (* A value whose size an argument gives is refused before it is made. *)
  let st = (Rt.create ~args:[] ()).st in
  st.allowance <-
    Some { from; left = 10; until = infinity; bytes = 1000; samples = 0; ran_out = None };
  List.iter
    (fun bytes ->
      match Rt.reserve st bytes with
      | () -> Printf.printf "%g bytes fit\n" bytes
      | exception Value.Crash _ -> Printf.printf "%g bytes do not\n" bytes)
    [ 1000.; 1001. ];
  [%expect
    {|
    10 steps, out of steps, stays stopped
    5000 steps, out of steps, stays stopped
    1999 steps, out of time, stays stopped
    10000 steps, not out, goes on
    1000 bytes fit
    1001 bytes do not
    |}]
