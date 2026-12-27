(* What a running program has: its arguments, standard input once read, the calls it is
   inside, and the means to call a function value, which primitives such as `List.map`
   need. One state per run, so nothing about a run lives in a global (CLAUDE.md).

   Each primitive in the program holds its own view of the run, sharing the state, whose
   [site] is where the program calls it. So a function the primitive calls back is known
   to have been called from there, and a crash's trace can say so.

   Call sites and callees are numbered as the program is compiled, so noting a call
   stores two ints: storing a pointer into an array goes through the write barrier, and
   every call is noted. *)

open Mori_diag
module V = Value

type allowance = {
  from : Span.t;  (** the code *)
  mutable left : int;  (** the calls and loop steps it may still make *)
  until : float;  (** the processor time, in seconds, at which it must stop: a step may be slow *)
  bytes : int;  (** the memory it may hold, as sampled *)
  mutable samples : int;
      (** how many of the words sampled while it ran are still held (Sampling) *)
  mutable ran_out : ran_out option;
}
(** What code that runs while compiling may use before it is taken never to finish (D0155). *)

and ran_out = Steps | Seconds | Bytes

type state = {
  input : Input.t;  (** standard input, read as it is asked for *)
  mutable apply : int -> V.t -> V.t array -> V.t;
      (** calls a function value from a numbered site; set by [Eval] *)
  mutable test_name : string;
      (** the test running, whose name seeds its `forall`s and `simulate`s (D0039, D0048) *)
  mutable cases : int;  (** how many cases the running test's `forall`s have run *)
  mutable runs : int;  (** how many runs the running test's `simulate`s have made (D0048) *)
  mutable replay : int64 option;
      (** the seed every `simulate` runs once: what `--seed` gives, or one that `--explore` draws
          (D0172) *)
  rerun : int64 -> string;
      (** the command that runs the program again with a seed, as a failing run suggests it *)
  mutable last_run : int;  (** the number of the latest run made; the program's own is 0 *)
  (* The calls the program is inside, outermost first: two arrays of numbers rather than
     one of records, so a call allocates nothing. *)
  mutable sites : int array;  (** where each was called, by its number in [spans] *)
  mutable callees : int array;  (** what each called, by its number in [names] *)
  mutable depth : int;
  mutable building : int;
      (** the site of the primitive running, in case what it makes is too big (Too_big). Noting it
          costs a store, where a handler around each would slow a browser's by a third. *)
  spans : Span.t Dynarray.t;  (** each call site, by number; [no_site] is none *)
  names : (string * bool) Dynarray.t;  (** each callee's name, and whether it is built in *)
  natives : (string, int) Hashtbl.t;  (** the number of each built-in callee met so far *)
  entropy : Entropy.t;  (** what `env.random` draws from *)
  started : float;  (** when the run began, in seconds; an `Instant` counts from here *)
  mutable sched : Proc.t;  (** the processes of the program running now (Sched) *)
  mutable budget : int;  (** calls and loop steps left before the running process yields *)
  mutable given : int;  (** how many the running process's slice started with *)
  mutable metered : bool;
      (** whether anything bounds the running process's steps, so that its primitives charge for
          their work ([work]) *)
  mutable work : int;
      (** the units of work done since the last whole step, under [units_per_step] *)
  mutable allowance : allowance option;  (** [None] for a program, which may run for ever *)
  position : Span.t -> string;  (** a span in the program as a report writes it: [file.mori:3:5] *)
  call_timeout : float;  (** how long a call waits for its reply, in seconds: 5 (D0041) *)
  mutable next_file : int;
      (** the first source id of the next code `Mori.eval` checks, far past the program's own *)
  mutable evaluated : Source.t list;  (** the code of the plugins running now, for reports *)
  mutable sampled : int;  (** how many plugins are running, whose memory is sampled (Sampling) *)
  mutable profile : Gc.Memprof.t option;  (** the sampling, while any plugin runs *)
  c : C_library.t option;
      (** the program's C functions, loaded for `mori run` and `mori test` (D0122); [None] where
          code cannot call C, as comptime code cannot *)
  files : Files.t;  (** what its `Fs` capability reaches *)
  offline : string option;
      (** why the program cannot reach the network, where it cannot: the playground's (D0142) *)
  output : Output.t;  (** what it writes, and whether some of that failed *)
  mutable callbacks : int;
      (** how many callbacks from C the running process is inside, which do not yield (D0121) *)
}

type t = {
  args : string list;  (** the command-line arguments after the program's path (D0035) *)
  st : state;
  site : int;  (** where the program calls the primitive holding this view, by number *)
  granted : V.t option;
      (** for a plugin's code, the [env] its statements see: only what was granted (D0085) *)
}

(** The number of the site of a call made by the runtime rather than the program. *)
let no_site = 0

let unknown_position (at : Span.t) = Printf.sprintf "file %d, offset %d" at.file at.start

(* Source ids of code `Mori.eval` checks start here, so a span says whose code it is in. *)
let first_evaluated_file = 1_000_000

(* A command for a seed when the caller knows no better, as in unit tests. *)
let any_rerun seed = Printf.sprintf "mori test --seed %016Lx" seed

let create ?(position = unknown_position) ?(call_timeout = 5.0) ?replay ?(rerun = any_rerun) ?c
    ?(files = Files.none) ?(entropy = Entropy.system ()) ?offline ?input ~args () =
  let started = Unix.gettimeofday () in
  let output = Output.make () in
  let spans = Dynarray.create () in
  Dynarray.add_last spans { Span.file = -1; start = 0; stop = 0 };
  {
    args;
    site = no_site;
    granted = None;
    st =
      {
        input = (match input with Some text -> Input.of_text text | None -> Input.system ());
        apply = (fun _ _ _ -> Ice.fail "Rt.apply: called before the evaluator was ready");
        test_name = "";
        cases = 0;
        runs = 0;
        replay;
        rerun;
        last_run = 0;
        sites = Array.make 64 no_site;
        callees = Array.make 64 0;
        depth = 0;
        building = no_site;
        spans;
        names = Dynarray.create ();
        natives = Hashtbl.create 16;
        entropy;
        started;
        sched = Proc.create ~run:0 ~output (Plain { started });
        budget = Proc.slice;
        given = Proc.slice;
        metered = false;
        work = 0;
        output;
        allowance = None;
        position;
        call_timeout;
        next_file = first_evaluated_file;
        evaluated = [];
        sampled = 0;
        profile = None;
        c;
        files;
        offline;
        callbacks = 0;
      };
  }

(** A number for the call site at [span]. *)
let site st span =
  Dynarray.add_last st.spans span;
  Dynarray.length st.spans - 1

(** A number for a function the program defines, named [name] in traces. *)
let callee st name =
  Dynarray.add_last st.names (name, false);
  Dynarray.length st.names - 1

(* A number for the built-in function [name], the same each time it is asked for. *)
let native st name =
  match Hashtbl.find_opt st.natives name with
  | Some n -> n
  | None ->
      Dynarray.add_last st.names (name, true);
      let n = Dynarray.length st.names - 1 in
      Hashtbl.replace st.natives name n;
      n

(** The view of the run for a primitive called at [span]. *)
let at_site rt span = { rt with site = site rt.st span }

(** Notes that the primitive holding [rt] runs from here. *)
let[@inline] building rt = rt.st.building <- rt.site

(** Calls function value [f] from the primitive holding [rt], which goes on when it returns. *)
let call rt f args =
  let v = rt.st.apply rt.site f args in
  building rt;
  v

(** {1 The calls the program is inside} *)

(** How many calls a program can be inside at once (D0073). *)
let max_depth = 1_000_000

(* The innermost site the program called from, for a crash the runtime's own call meets. *)
let innermost_site st =
  let rec find j =
    if j < 0 then Ice.fail "Rt.innermost_site: no call came from the program"
    else if st.sites.(j) = no_site then find (j - 1)
    else Dynarray.get st.spans st.sites.(j)
  in
  find (st.depth - 1)

(* Makes room for one more call, or crashes when the program is [max_depth] calls deep. The
   arrays never grow past [max_depth], so [enter] checks both limits with one test. *)
let make_room st site =
  let n = Array.length st.sites in
  if n >= max_depth then
    V.crash
      (if site = no_site then innermost_site st else Dynarray.get st.spans site)
      "the stack overflowed: more than %d calls inside one another" max_depth
  else
    let m = Int.min (2 * n) max_depth in
    let extend a = Array.append a (Array.make (m - n) 0) in
    st.sites <- extend st.sites;
    st.callees <- extend st.callees

(** Notes a call of [callee] from [site], both numbered; the caller calls [leave] when it returns.
*)
let enter st site callee =
  let d = st.depth in
  if d = Array.length st.sites then make_room st site;
  st.sites.(d) <- site;
  st.callees.(d) <- callee;
  st.depth <- d + 1

let leave st = st.depth <- st.depth - 1

(** {1 Slices and budgets} *)

(** How many of the words allocated a plugin's memory is sampled at (Sampling), and the bytes one
    sample stands for. *)
let sampling_rate = 1e-3

let bytes_per_sample = Float.of_int (Sys.word_size / 8) /. sampling_rate

(* The plugins the running process belongs to, innermost first (D0085). *)
let running_plugins st = match st.sched.running with Some p -> Proc.plugins p.plugin | None -> []

(** Starts the running process's slice of [n] calls and loop steps, or fewer when a plugin it
    belongs to has fewer left. A plugin may make as many as its budget allows; its slice reaches one
    past that, so the step that goes over ends the slice, and the plugin with it (D0085). An
    [allowance] ends it in the same way. *)
let start_slice st n =
  (* Compared before adding one, so a budget of [max_int] cannot overflow. *)
  let within n left = if left < n then left + 1 else n in
  let n =
    List.fold_left
      (fun n (pl : Proc.plugin) -> within n (pl.reductions - pl.spent))
      n (running_plugins st)
  in
  let n = match st.allowance with Some a -> within n a.left | None -> n in
  let n = Int.max n 1 in
  st.metered <- Option.is_some st.allowance || running_plugins st <> [];
  st.work <- 0;
  st.budget <- n;
  st.given <- n

(** Counts the steps the running process has made in its slice towards its plugins' budgets, and the
    allowance. *)
let end_slice st =
  let made = st.given - st.budget in
  st.given <- st.budget;
  if made > 0 then begin
    Option.iter (fun a -> a.left <- a.left - made) st.allowance;
    List.iter (fun (pl : Proc.plugin) -> pl.spent <- pl.spent + made) (running_plugins st)
  end

(** Ends the running process's slice at its next call or loop step, without counting the steps it
    has not made: a plugin whose memory has just gone over its budget stops there, not where its
    slice would have ended (Sampling, D0086). *)
let cut_slice st =
  if st.budget > 1 then begin
    st.given <- st.given - st.budget + 1;
    st.budget <- 1
  end

(** The outermost plugin the running process belongs to that has used up a budget, and which. *)
let exhausted st =
  List.fold_left
    (fun found (pl : Proc.plugin) ->
      match Proc.exhausted ~bytes_per_sample pl with Some why -> Some (pl, why) | None -> found)
    None (running_plugins st)

(** Whether the code holds more memory than its allowance, or would with [more] bytes. *)
let holds_too_much ?(more = 0.) (a : allowance) =
  (Float.of_int a.samples *. bytes_per_sample) +. more > Float.of_int a.bytes

(* Crashes code that has used up its allowance. It has no steps left in its slice then, so its next
   one brings it here again, and nothing it has spawned goes on either. *)
let check_allowance (a : allowance) =
  if Option.is_none a.ran_out then
    if a.left < 0 then a.ran_out <- Some Steps
    else if holds_too_much a then a.ran_out <- Some Bytes
    else if Sys.time () > a.until then a.ran_out <- Some Seconds;
  if Option.is_some a.ran_out then V.crash a.from "it ran for too long"

(* The running process has used its slice: it lets the others run, if any are ready, those whose
   time has come included. If a plugin it belongs to has used up its budget, the plugin ends, and
   the process stops here. *)
let yield_slice st =
  end_slice st;
  (match exhausted st with
  | Some (pl, why) ->
      pl.stop why;
      raise V.Halted
  | None -> ());
  Option.iter check_allowance st.allowance;
  start_slice st (Proc.next_slice st.sched);
  Proc.wake_due st.sched;
  (* C's frames lie under a callback from C, which the process cannot leave (D0121). *)
  if Proc.others_ready st.sched && st.callbacks = 0 then
    Effect.perform (Proc.Suspend (fun wake -> wake ()))

(** How many units of a primitive's work, each about a byte read, count as one step (D0167). A step
    takes 20 to 50 ns, and so does reading 64 bytes with most primitives, or a little more. *)
let units_per_step = 64

(** Units from an estimate of them, which may be past the largest [int]. *)
let units estimate = Float.to_int (Float.min estimate (Float.of_int (Int.max_int / 4)))

(* The slice ends inside a primitive, whose site other processes' primitives take over. *)
let yield_inside st =
  let building = st.building in
  yield_slice st;
  st.building <- building

(** Charges the running process for [units] of a primitive's work, which count towards its plugins'
    budgets and the allowance as steps do. It does nothing for code that has no budget, so a
    program's slices are its calls and loop steps alone (D0167). *)
let[@inline] work st units =
  if st.metered then begin
    let units = st.work + units in
    if units < units_per_step then st.work <- units
    else begin
      st.work <- units mod units_per_step;
      st.budget <- st.budget - (units / units_per_step);
      if st.budget <= 0 then yield_inside st
    end
  end

(** Charges about [bytes] to the running process's plugins before a primitive builds a value whose
    size comes from an argument, not from values the program holds, such as [String.repeat]'s. A
    plugin that could not hold it ends now, out of bytes, before anything is built (D0086). So does
    code that runs while compiling (D0155). Filling them is work, charged as such. *)
let reserve st bytes =
  (match st.allowance with
  | Some a when holds_too_much ~more:bytes a ->
      a.ran_out <- Some Bytes;
      check_allowance a
  | Some _ | None -> ());
  let over (pl : Proc.plugin) =
    (Float.of_int pl.samples *. bytes_per_sample) +. bytes > Float.of_int pl.bytes
  in
  match List.find_opt over (List.rev (running_plugins st)) with
  | Some pl ->
      pl.stop Out_of_bytes;
      raise V.Halted
  | None -> if st.metered then work st (units bytes)

(** Words as bytes, for [reserve]. *)
let words n = n *. Float.of_int (Sys.word_size / 8)

(** Counts one call or loop step, and lets other processes run once the running one has made its
    slice of them. Small enough to be inlined where every call counts. *)
let[@inline] tick st =
  let left = st.budget - 1 in
  st.budget <- left;
  if left <= 0 then yield_slice st

(** The calls above [depth], innermost first. *)
let calls_above st depth =
  List.init (st.depth - depth) (fun i ->
      let j = st.depth - 1 - i in
      let site = st.sites.(j) in
      let callee, native = Dynarray.get st.names st.callees.(j) in
      {
        V.site = (if site = no_site then None else Some (Dynarray.get st.spans site));
        callee;
        native;
      })

type crashed = { message : string; at : Span.t; calls : V.call list  (** innermost first *) }

(** Runs [f], and on a crash returns what crashed and the calls it was inside, below those [f] was
    called in. A crash leaves the calls it unwound noted, so this forgets them. *)
let catching rt f =
  let st = rt.st in
  let depth = st.depth in
  match f () with
  | v -> Ok v
  | exception V.Crash { message; at; inner } ->
      let calls = inner @ calls_above st depth in
      st.depth <- depth;
      Error { message; at; calls }
  | exception Stack_overflow -> (
      let calls = calls_above st depth in
      st.depth <- depth;
      match List.find_index (fun (c : V.call) -> Option.is_some c.site) calls with
      | Some i ->
          let at = Option.get (List.nth calls i).site in
          Error
            {
              message = "the stack overflowed: too many calls inside one another";
              (* A built-in that recurses, such as one reading deeply nested JSON. *)
              at;
              calls = List.filteri (fun j _ -> j > i) calls;
            }
      | None -> Ice.fail "Rt.catching: the stack overflowed outside the program")
  | exception e when Too_big.says e && st.building <> no_site ->
      let calls = calls_above st depth in
      st.depth <- depth;
      Error { message = "out of memory"; at = Dynarray.get st.spans st.building; calls }

(** {1 Reports} *)

(** A span as a report writes it, in the program or in a running plugin's code: [file.mori:3:5]. *)
let where st (at : Span.t) =
  match List.find_opt (fun (src : Source.t) -> src.id = at.file) st.evaluated with
  | Some src ->
      let p = Source.position src at.start in
      Printf.sprintf "%s:%d:%d" src.path p.line p.column
  | None -> st.position at

(** The lines of [text], without a final empty one (coverage.md). *)
let lines text =
  (* Drop a final empty line as we strip CRs, without reversing the whole list twice. *)
  let[@tail_mod_cons] rec strip = function
    | [] | [ "" ] | [ "\r" ] -> []
    | line :: rest ->
        let len = String.length line in
        let line = if len > 0 && line.[len - 1] = '\r' then String.sub line 0 (len - 1) else line in
        line :: strip rest
  in
  strip (String.split_on_char '\n' text)
