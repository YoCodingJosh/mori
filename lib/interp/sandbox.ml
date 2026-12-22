(* `Mori.eval` (D0049, D0085). The caller hands over code, the capabilities it grants and a
   budget, and waits while a process of the plugin's own checks the code and runs it. The
   code is checked as a script whose `env` holds only what was granted (Pipeline), so it
   can never name anything else, and its last statement must give the type the caller asked
   for.

   The plugin's processes, the one that runs its statements and every one they spawn, belong
   to it: their calls and loop steps count against its budget, as does the memory they hold
   (Rt, Sampling), and they all stop when it ends, whether its statements gave a value,
   crashed or ran out of budget. Its code's compile-time work runs in its process too, so
   a constant that never finishes is stopped like a loop that never does. *)

open Mori_diag
module V = Value
module Plugin = Mori_resolve.Plugin

(** {1 The prelude's values} *)

(* EvalError's constructors, in the order the prelude declares them. *)
let rejected problems = V.Con { tag = 0; name = "Rejected"; args = [| V.of_list problems |] }
let out_of_budget limit = V.Con { tag = 1; name = "OutOfBudget"; args = [| limit |] }
let failed reason = V.Con { tag = 2; name = "Failed"; args = [| V.Str reason |] }

(* A [Limit]: the budget a plugin ran out of, which shows as its size, as the caller wrote it,
   and its unit. *)
let limit name n =
  V.Con { tag = (if name = "Reductions" then 0 else 1); name; args = [| V.int64 n |] }

let limit_text = function
  | V.Con { name = "Reductions"; args = [| n |]; _ } -> Printf.sprintf "%Ld reductions" (V.to_int n)
  | V.Con { name = "Bytes"; args = [| n |]; _ } -> Printf.sprintf "%Ld bytes" (V.to_int n)
  | v -> V.wrong "a Limit" v

(* A [Diagnostic]: an error in the code, by its line counted from the code's first. *)
let problem (src : Source.t) (d : Diagnostic.t) =
  let line = if d.span.file = src.id then (Source.position src d.span.start).line else 0 in
  V.Record { type_name = "Diagnostic"; fields = [| V.Int line; V.Str d.message |]; floats = [] }

let entries : Prim.entry list =
  [
    Prim.pure "Limit.show" (A1 (fun l -> V.Str (limit_text l)));
    Prim.pure "Limit.debug" (A1 (fun l -> V.Str (limit_text l)));
  ]

(** {1 What the caller hands over} *)

(* Each [Grant], by its constructor's name, which is its capability's in [Plugin]. A plugin's
   [env] holds one of each, so granting one twice is the caller's mistake. *)
let grants ~at caps =
  let given =
    List.map
      (function V.Con { name; args = [| cap |]; _ } -> (name, cap) | v -> V.wrong "a Grant" v)
      (Array.to_list (V.to_list caps))
  in
  List.iteri
    (fun i (name, _) ->
      if List.exists (fun (other, _) -> other = name) (List.filteri (fun j _ -> j < i) given) then
        V.crash at "`%s` is granted twice, but a plugin's `env` holds one of each capability" name)
    given;
  given

(* The [env] the plugin's statements see: the granted capabilities, in [Plugin]'s order. *)
let env_value given =
  V.Record
    {
      type_name = Plugin.env_type;
      fields =
        Array.of_list
          (List.map
             (fun (c : Plugin.capability) -> List.assoc c.grant given)
             (Plugin.granted (List.map fst given)));
      floats = [];
    }

(* A [Budget]'s limits, each at least 1, as the caller wrote them and as the runtime counts
   them. An [Int] can be larger than OCaml's [int], but no plugin could reach such a limit, so
   it counts as the largest [int]. *)
let limits ~at budget =
  let field name v =
    let n = V.to_int v in
    if Int64.compare n 1L < 0 then V.crash at "a budget's `%s` must be at least 1, not %Ld" name n
    else if Int64.compare n (Int64.of_int max_int) > 0 then (n, max_int)
    else (n, Int64.to_int n)
  in
  match budget with
  | V.Record { fields = [| reductions; bytes |]; _ } ->
      (field "reductions" reductions, field "bytes" bytes)
  | v -> V.wrong "a Budget" v

(** {1 Ending} *)

(* Ends [pl] with [ending], once: the plugins its code started end, every process that belongs
   to it stops, and the caller waiting for it wakes. *)
let finish (rt : Rt.t) (pl : Proc.plugin) ~(sources : Source.t list ref) ending =
  match pl.ended with
  | Some _ -> ()
  | None ->
      let st = rt.st in
      pl.ended <- Some ending;
      List.iter (fun (inner : Proc.plugin) -> inner.stop Stopped_with_caller) pl.inner;
      List.iter
        (fun (p : Proc.process) ->
          match p.life with Alive -> Life.close rt p V.Stopped ~keep:false | Ended _ -> ())
        pl.members;
      pl.members <- [];
      st.evaluated <- List.filter (fun src -> not (List.memq src !sources)) st.evaluated;
      Sampling.stop st;
      Option.iter (fun wake -> wake ()) pl.waiter

(** {1 Checking and running} *)

type interpreter = { load : Comptime.load; prepare : Rt.t -> Mori_core.Ir.program -> unit -> V.t }
(** What the interpreter gives this module, which comes before it: what runs a program's comptime
    phase (Eval.load) and what compiles a program, giving what runs its statements. *)

(* The plugin's process: it checks the code, then runs it, and the plugin ends with what came
   of that. *)
let plugin_body (rt : Rt.t) (pl : Proc.plugin) (p : Proc.process) ~(interp : interpreter) ~sources
    ~returns ~here given code () =
  let st = rt.st in
  let checked =
    Pipeline.check ~load:interp.load ~rt
      ~plugin:(Plugin.make (List.map fst given))
      ~returns:(returns, here)
      ~read:(fun _ -> None)
      ~root:"." ~first_file:st.next_file ~path:"plugin.mori" code
  in
  st.next_file <- checked.resolved.program.next_file;
  let src = checked.resolved.main.src in
  sources := [ src ];
  st.evaluated <- src :: st.evaluated;
  let ending : Proc.ending =
    match Pipeline.lower ~script:true checked with
    | None ->
        Rejected_with (List.map (problem src) (List.filter Diagnostic.is_error checked.diagnostics))
    | Some program when program.externs <> [] ->
        Rejected_with (List.map (problem src) (No_c.calls ~who:"evaluated code" program))
    | Some program -> (
        let main = interp.prepare { rt with granted = Some (env_value given) } program in
        p.compiling <- false;
        match Rt.catching rt main with Ok v -> Gave v | Error c -> Crashed_with c.message)
  in
  (* The steps and memory that made the value count before it is given, so the last slice
     cannot go over the budget unseen. Running out ends the plugin, or the outer one whose
     budget ran out, and [finish] then finds it ended. *)
  (match ending with
  | Gave _ ->
      Rt.end_slice st;
      Option.iter (fun ((q : Proc.plugin), why) -> q.stop why) (Rt.exhausted st)
  | Rejected_with _ | Crashed_with _ | Out_of_reductions | Out_of_bytes | Stopped_with_caller
  | Taken ->
      ());
  finish rt pl ~sources ending

(* Waits in the caller until [pl] ends, and takes how, leaving [Taken] in its place: the
   records of the plugin's processes outlive it, so a value it kept would never be freed. *)
let await (caller : Proc.process) (pl : Proc.plugin) =
  caller.evaluating <- Some pl;
  if Option.is_none pl.ended then Effect.perform (Proc.Suspend (fun wake -> pl.waiter <- Some wake));
  caller.evaluating <- None;
  match pl.ended with
  | Some Taken -> Ice.fail "Sandbox.await: the plugin's ending was taken already"
  | Some ending ->
      pl.ended <- Some Taken;
      ending
  | None -> Ice.fail "Sandbox.await: woken before the plugin ended"

(** Checks and runs [code] as `Mori.eval[T]` does, where [returns] is [T] as module [here] writes
    it, called at [at], and gives its [Result]. *)
let evaluate (rt : Rt.t) ~at ~interp ~returns ~here code caps budget =
  let st = rt.st in
  let s = st.sched in
  let given = grants ~at caps in
  let (written_reductions, reductions), (written_bytes, bytes) = limits ~at budget in
  let caller = Sched.running s in
  let pl : Proc.plugin =
    {
      reductions;
      bytes;
      spent = 0;
      samples = 0;
      outer = caller.plugin;
      root = None;
      members = [];
      inner = [];
      ended = None;
      waiter = None;
      stop = (fun _ -> ());
    }
  in
  let sources = ref [] in
  pl.stop <- finish rt pl ~sources;
  (* Ended plugins are dropped as new ones start, so a long run keeps only those running. *)
  let running = List.filter (fun (pl : Proc.plugin) -> Option.is_none pl.ended) in
  Option.iter (fun (outer : Proc.plugin) -> outer.inner <- pl :: running outer.inner) caller.plugin;
  s.plugins <- pl :: running s.plugins;
  Sampling.start st;
  let pid = s.next_pid in
  s.next_pid <- pid + 1;
  let p =
    Proc.process ~run:s.run ~pid ~name:"plugin" ~plugin:pl ~sites:(Array.make 16 Rt.no_site)
      ~callees:(Array.make 16 0) ~depth:0 ()
  in
  Proc.join pl p;
  pl.root <- Some p;
  (* Its memory is the compiler's until its code is compiled; its compile-time code runs in
     processes of its own, whose memory is the plugin's. *)
  p.compiling <- true;
  (* Only actors have a Ref. The plugin root need not stay in the process table. *)
  Sched.start s p (plugin_body rt pl p ~interp ~sources ~returns ~here given (V.to_string code));
  match await caller pl with
  | Gave v -> V.ok v
  | Rejected_with problems -> V.err (rejected problems)
  | Crashed_with reason -> V.err (failed reason)
  | Out_of_reductions -> V.err (out_of_budget (limit "Reductions" written_reductions))
  | Out_of_bytes -> V.err (out_of_budget (limit "Bytes" written_bytes))
  | Stopped_with_caller -> Ice.fail "Sandbox.evaluate: the caller saw its own end"
  | Taken -> Ice.fail "Sandbox.evaluate: the plugin's ending was taken before its caller had it"

(** The code of `Mori.eval`'s primitive at [at], whose values are the code, the grants and the
    budget. *)
let compile (rt : Rt.t) at ~interp ~returns ~here (args : (V.frame -> V.t) list) =
  let rt = Rt.at_site rt at in
  match args with
  | [ code; caps; budget ] ->
      fun f ->
        let code = code f in
        let caps = caps f in
        evaluate rt ~at ~interp ~returns ~here code caps (budget f)
  | _ -> Ice.fail "Sandbox.compile: `Mori.eval` takes %d values, not 3" (List.length args)
