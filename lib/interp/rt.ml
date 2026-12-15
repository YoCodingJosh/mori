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

type state = {
  mutable input : string option;  (** standard input, read the first time it is asked for *)
  mutable apply : int -> V.t -> V.t array -> V.t;
      (** calls a function value from a numbered site; set by [Eval] *)
  mutable test_name : string;
      (** the test running, whose name seeds its `forall`s and `simulate`s (D0039, D0048) *)
  mutable cases : int;  (** how many cases the running test's `forall`s have run *)
  mutable runs : int;  (** how many runs the running test's `simulate`s have made (D0048) *)
  replay : int64 option;  (** the seed `mori test --seed` gives, which every `simulate` runs once *)
  mutable last_run : int;  (** the number of the latest run made; the program's own is 0 *)
  (* The calls the program is inside, outermost first: two arrays of numbers rather than
     one of records, so a call allocates nothing. *)
  mutable sites : int array;  (** where each was called, by its number in [spans] *)
  mutable callees : int array;  (** what each called, by its number in [names] *)
  mutable depth : int;
  spans : Span.t Dynarray.t;  (** each call site, by number; [no_site] is none *)
  names : (string * bool) Dynarray.t;  (** each callee's name, and whether it is built in *)
  natives : (string, int) Hashtbl.t;  (** the number of each built-in callee met so far *)
  random : Random.State.t Lazy.t;  (** seeded from the system the first time it is used *)
  started : float;  (** when the run began, in seconds; an `Instant` counts from here *)
  mutable sched : Proc.t;  (** the processes of the program running now (Sched) *)
  mutable budget : int;  (** calls and loop steps left before the running process yields *)
  position : Span.t -> string;  (** a span as a report writes it: [file.mori:3:5] *)
  call_timeout : float;  (** how long a call waits for its reply, in seconds: 5 (D0041) *)
}

type t = {
  args : string list;  (** the command-line arguments after the program's path (D0035) *)
  st : state;
  site : int;  (** where the program calls the primitive holding this view, by number *)
}

(** The number of the site of a call made by the runtime rather than the program. *)
let no_site = 0

let unknown_position (at : Span.t) = Printf.sprintf "file %d, offset %d" at.file at.start

let create ?(position = unknown_position) ?(call_timeout = 5.0) ?replay ~args () =
  let started = Unix.gettimeofday () in
  let spans = Dynarray.create () in
  Dynarray.add_last spans { Span.file = -1; start = 0; stop = 0 };
  {
    args;
    site = no_site;
    st =
      {
        input = None;
        apply = (fun _ _ _ -> Ice.fail "Rt.apply: called before the evaluator was ready");
        test_name = "";
        cases = 0;
        runs = 0;
        replay;
        last_run = 0;
        sites = Array.make 64 no_site;
        callees = Array.make 64 0;
        depth = 0;
        spans;
        names = Dynarray.create ();
        natives = Hashtbl.create 16;
        random = lazy (Random.State.make_self_init ());
        started;
        sched = Proc.create ~run:0 (Plain { started });
        budget = Proc.slice;
        position;
        call_timeout;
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

(** Calls function value [f] from the primitive holding [rt]. *)
let call rt f args = rt.st.apply rt.site f args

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

(* The running process has used its slice: it lets the others run, if any are ready. *)
let yield_slice st =
  st.budget <- Proc.next_slice st.sched;
  if Proc.others_ready st.sched then Effect.perform (Proc.Suspend (fun wake -> wake ()))

(** Counts one call or loop step, and lets other processes run once the running one has made its
    slice of them. Small enough to be inlined where every call counts. *)
let[@inline] tick st =
  let left = st.budget - 1 in
  st.budget <- left;
  if left <= 0 then yield_slice st

(* The calls above [depth], innermost first. *)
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

let input rt =
  match rt.st.input with
  | Some text -> text
  | None ->
      let text = In_channel.input_all stdin in
      rt.st.input <- Some text;
      text

(** The lines of [text], without a final empty one (coverage.md). *)
let lines text =
  match String.split_on_char '\n' text with
  | [] -> []
  | parts -> (
      let parts =
        List.map
          (fun l ->
            if String.ends_with ~suffix:"\r" l then String.sub l 0 (String.length l - 1) else l)
          parts
      in
      match List.rev parts with "" :: rest -> List.rev rest | _ -> parts)
