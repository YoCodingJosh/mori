(* What a running program has: its arguments, standard input once read, the calls it is
   inside, and the means to call a function value, which primitives such as `List.map`
   need. One state per run, so nothing about a run lives in a global (CLAUDE.md).

   Each primitive in the program holds its own view of the run, sharing the state, whose
   [site] is where the program calls it. So a function the primitive calls back is known
   to have been called from there, and a crash's trace can say so. *)

open Mori_diag
module V = Value

type state = {
  mutable input : string option;  (** standard input, read the first time it is asked for *)
  mutable apply : Span.t -> V.t -> V.t array -> V.t;
      (** calls a function value from a site; set by [Eval] *)
  mutable test_name : string;  (** the test running, whose name seeds its `forall`s (D0039) *)
  mutable cases : int;  (** how many cases the running test's `forall`s have run *)
  (* The calls the program is inside, outermost first: three arrays rather than one of
     records, so a call allocates nothing. *)
  mutable sites : Span.t array;  (** where each was called, or [no_site] *)
  mutable callees : string array;
  mutable natives : bool array;  (** whether the callee is built in *)
  mutable depth : int;
  random : Random.State.t Lazy.t;  (** seeded from the system the first time it is used *)
  started : float;  (** when the run began, in seconds; an `Instant` counts from here *)
}

type t = {
  args : string list;  (** the command-line arguments after the program's path (D0035) *)
  st : state;
  site : Span.t;  (** where the program calls the primitive holding this view *)
}

(** The site of a call made by the runtime rather than the program. *)
let no_site = { Span.file = -1; start = 0; stop = 0 }

let create ~args =
  {
    args;
    site = no_site;
    st =
      {
        input = None;
        apply = (fun _ _ _ -> Ice.fail "Rt.apply: called before the evaluator was ready");
        test_name = "";
        cases = 0;
        sites = Array.make 64 no_site;
        callees = Array.make 64 "";
        natives = Array.make 64 false;
        depth = 0;
        random = lazy (Random.State.make_self_init ());
        started = Unix.gettimeofday ();
      };
  }

(** The view of the run for a primitive called at [site]. *)
let at_site rt site = { rt with site }

(** Calls function value [f] from the primitive holding [rt]. *)
let call rt f args = rt.st.apply rt.site f args

(** {1 The calls the program is inside} *)

let grow st =
  let n = 2 * Array.length st.sites in
  let extend a fill = Array.append a (Array.make (n - Array.length a) fill) in
  st.sites <- extend st.sites no_site;
  st.callees <- extend st.callees "";
  st.natives <- extend st.natives false

(** How many calls a program can be inside at once (D0073). *)
let max_depth = 1_000_000

(* The innermost site the program called from, for a crash the runtime's own call meets. *)
let innermost_site st =
  let rec find j =
    if j < 0 then Ice.fail "Rt.innermost_site: no call came from the program"
    else if st.sites.(j) == no_site then find (j - 1)
    else st.sites.(j)
  in
  find (st.depth - 1)

(** Notes a call of [callee] from [site]; the caller calls [leave] when it returns. *)
let enter st site callee native =
  let d = st.depth in
  if d >= max_depth then
    V.crash
      (if site == no_site then innermost_site st else site)
      "the stack overflowed: more than %d calls inside one another" max_depth;
  if d = Array.length st.sites then grow st;
  st.sites.(d) <- site;
  st.callees.(d) <- callee;
  st.natives.(d) <- native;
  st.depth <- d + 1

let leave st = st.depth <- st.depth - 1

(* The calls above [depth], innermost first. *)
let calls_above st depth =
  List.init (st.depth - depth) (fun i ->
      let j = st.depth - 1 - i in
      let site = st.sites.(j) in
      {
        V.site = (if site == no_site then None else Some site);
        callee = st.callees.(j);
        native = st.natives.(j);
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
