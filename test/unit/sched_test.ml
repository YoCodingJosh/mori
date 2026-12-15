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
  [%expect {| crash: the call to Slow#1's answer(after:) failed: timed out |}]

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
