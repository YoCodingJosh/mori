(* Every function and actor handler the standard library declares without a body is a
   primitive the interpreter provides (D0057). This lists the ones it does not provide yet,
   so a gap is a test change rather than an internal error when a program first calls one. *)

open Mori_resolve
open Mori_syntax.Ast
module L = Mori_core.Lctx

let all_std =
  {|import std/fs
import std/json
import std/random
import std/time
import std/http
import std/supervisor
|}

let missing () =
  let r = Resolver.resolve ~read:(fun _ -> None) ~root:"/p" ~path:"/p/main.mori" all_std in
  let c = Mori_types.Checker.check r in
  let st = L.create c.env r.program ~main:r.main.path in
  Mori_core.Litems.index st;
  let keys = ref [] in
  let consider (span : Mori_diag.Span.t) =
    match Mori_types.Env.def_at c.env span with
    | Some d when L.built_in st d -> keys := L.prim_key st d :: !keys
    | Some _ | None -> ()
  in
  List.iter
    (fun (m : Program.module_) ->
      if m.std then
        List.iter
          (function
            | Top_item { item = I_fn f; _ } -> consider (Mori_core.Litems.fn_name f).span
            | Top_item { item = I_extend { members; _ }; _ } ->
                List.iter
                  (fun f -> consider (Mori_core.Litems.fn_name f).span)
                  (Mori_core.Litems.member_fns members)
            | Top_item { item = I_const { const_name; _ }; _ } -> consider const_name.span
            | Top_item { item = I_actor { actor_name; _ }; _ } -> (
                match Mori_types.Env.def_at c.env actor_name.span with
                | Some d -> keys := Mori_core.Litems.actor_prims st d @ !keys
                | None -> ())
            | Top_item _ | Top_stmt _ -> ())
          m.file.top)
    r.program.order;
  List.filter (fun k -> not (Mori_interp.Prims.mem k)) (List.sort_uniq compare !keys)

(* What remains waits for later work (PLAN.md): `Task` and std/time's `ManualClock` for M8's
   scheduler; links, monitors, supervisors, `simulate`, `Sim` and `Mori.eval` for Phase 2;
   the C types and `Bytes.ptr` for Phase 3's FFI; `Net` and std/http for Phase 4. *)
let%expect_test "built-ins without a primitive" =
  List.iter print_endline (missing ());
  [%expect
    {|
    Bytes.ptr()
    CInt.from(_:)
    CLong.from(_:)
    CSize.from(_:)
    CUInt.from(_:)
    CULong.from(_:)
    CULong.to_int()
    Mori.eval(_:caps:budget:)
    Net.only(hosts:)
    Sim.settle()
    Task.await()
    Task.await_all(_:)
    demonitor(_:)
    http.Client.get(_:)
    http.Client.get(_:timeout:)
    http.Client.new(_:)
    http.Client.post(_:body:)
    http.Client.post(_:json:)
    http.Response.created(json:)
    http.Response.from_result(_:)
    http.Response.header(_:)
    http.Response.not_found()
    http.Response.redirect(_:)
    http.Response.text(_:)
    http.Response.text(_:status:)
    http.Server.listen(_:port:handler:)
    http.Server.port()
    http.Server.start(_:port:handler:)
    http.Server.stop()
    link(_:)
    monitor(_:)
    simulate(runs:_:)
    supervisor.Supervisor.init
    supervisor.Supervisor.restarts()
    supervisor.Supervisor.start(strategy:children:)
    time.ManualClock.advance(by:)
    time.ManualClock.clock()
    time.ManualClock.init
    time.ManualClock.now()
    |}]
