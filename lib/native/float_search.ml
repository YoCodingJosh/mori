(* Batch independent searches in a counted sum. Each call iterates a small
   Float state until a comparison succeeds, returning the first matching
   index or the limit. Only straight-line, unboxed arithmetic may run ahead.
   Commit the Int additions in order, leaving at least one iteration for
   the original loop to handle its exit and any values carried through it. *)

open Nir

type op = Constant of float | Convert of var | Negate of var | Binary of string * var * var
type code = (var * op) list

type search = {
  inputs : (var * var) list;  (** formal and actual Float arguments *)
  init : code;
  state : (var * var * var) list;  (** loop parameter, initial value, next value *)
  test : code;
  comparison : string * var * var;
  update : code;
}

type plan = {
  counter : var;
  last : var;
  total : var;
  call_site : string;
  site : string option;
  ticks : bool;
  prepare : code;
  limit : int;
  search : search;
}

type finding = { callee : string; at : string; outcome : (plan, string) result }
(** A loop that adds up what a search gives, or seems to, and whether its searches are batched: the
    plan, or why not, for `mori build --explain-loops` (D0141). *)

exception Unsupported of string

let refuse why = raise (Unsupported why)
let require ok why = if not ok then refuse why

let tick = function
  | Let (x, Prim { prim; args = []; _ }, Dec (y, rest)) when prim == Prim_table.tick && x = y ->
      (true, rest)
  | b -> (false, b)

(* Lower.loop gives each counted loop a continuation. Its parameters
   carry the new state to the exit or to the next iteration. *)
let loop ~why label counter = function
  | Join
      {
        label = next;
        params;
        body;
        handler =
          Let
            ( at_end,
              Prim { prim; args = [ i; last ]; _ },
              If
                {
                  cond;
                  then_ = Jump { label = exit; _ };
                  else_ =
                    Let
                      ( succ,
                        Prim { prim = step; args = [ j ]; _ },
                        Jump { label = back; args = first :: carried } );
                } );
      }
    when prim.name = "==" && i = counter && cond = at_end && step == Prim_table.iter_succ
         && j = counter && succ = first && label = back && params = carried
         && not (List.mem last params) ->
      (next, params, last, exit, body)
  | _ -> refuse why

(* Conversions are allowed in the caller's argument preparation. The running
   sum must never be read there, since the preceding lanes haven't added yet. *)
let arithmetic reps ?(prepare = false) ~where body =
  let float x = rep_of reps x = Float in
  let rec take n acc = function
    | Let (x, e, rest) when float x ->
        require (n < 32) (Printf.sprintf "%s computes more than 32 Floats in a row" where);
        let op =
          match e with
          | Lit (Float d) -> Constant d
          | Prim { prim; args = [ v ]; _ } when prim.name = "neg" && float v -> Negate v
          | Prim { prim; args = [ v ]; _ }
            when prepare && prim.name = "Int.to_float()" && rep_of reps v = Int ->
              Convert v
          | Prim { prim; args = [ a; b ]; _ }
            when float a && float b && List.mem prim.name [ "+"; "-"; "*" ] ->
              Binary (prim.name, a, b)
          | Prim { prim; _ } when String.ends_with ~suffix:")" prim.name || prim.name = "/" ->
              refuse
                (Printf.sprintf "%s uses `%s`, and only `+`, `-` and `*` are batched" where
                   prim.name)
          | _ -> refuse (Printf.sprintf "%s does more with Floats than `+`, `-` and `*`" where)
        in
        take (n + 1) ((x, op) :: acc) rest
    | rest -> (List.rev acc, rest)
  in
  take 0 [] body

(* The only exits are the loop index on a hit, and the bound on exhaustion.
   In particular, the loop cannot inspect the index in its Float arithmetic. *)
let parameters (f : fn) = Printf.sprintf "`%s` takes more than Floats and then a limit" f.name

(* Whether [f] takes Floats, and then an Int. *)
let takes_floats reps (f : fn) =
  match List.rev f.params with
  | limit :: inputs ->
      rep_of reps limit = Int && List.for_all (fun p -> rep_of reps p = Float) inputs
  | [] -> false

let search reps ticks (f : fn) args limit_arg =
  let where = Printf.sprintf "`%s`" f.name in
  let shape =
    Printf.sprintf
      "`%s` is not just a loop over `0..<limit` that returns its index once a comparison of Floats \
       is true, and then `limit`"
      f.name
  in
  let parameters = parameters f in
  require (f.self = None && f.returns = Int && List.length f.params = List.length args) parameters;
  let inputs, limit =
    match List.rev (List.combine f.params args) with
    | (bound, actual) :: inputs when actual = limit_arg && rep_of reps bound = Int ->
        require
          (List.for_all (fun (p, v) -> rep_of reps p = Float && rep_of reps v = Float) inputs)
          parameters;
        (inputs, bound)
    | _ -> refuse parameters
  in
  let entry_tick, body = tick f.body in
  require (entry_tick = ticks) shape;
  let init, rest = arithmetic reps ~where body in
  let exit, range =
    match rest with
    | Join { label; params = []; handler = Return result; body } when result = limit -> (label, body)
    | _ -> refuse shape
  in
  let zero, nonempty =
    match range with
    | Let
        ( z,
          Lit (Int 0L),
          Let
            ( empty,
              Prim { prim; args = [ a; b ]; _ },
              If { cond; then_ = Jump { label; args = [] }; else_ } ) )
      when prim.name = ">=" && a = z && b = limit && cond = empty && label = exit ->
        (z, else_)
    | _ -> refuse shape
  in
  let index, params, first, next, each =
    match nonempty with
    | Let
        ( one,
          Lit (Int 1L),
          Let
            ( last,
              Prim { prim; args = [ bound; dec ]; _ },
              Join
                {
                  label;
                  params = i :: params;
                  handler;
                  body = Jump { label = start; args = lo :: first };
                } ) )
      when prim.name = "-" && bound = limit && dec = one && label = start && lo = zero ->
        let next, carried, stop, done_, each = loop ~why:shape label i handler in
        require (last = stop && done_ = exit) shape;
        require (List.length carried = List.length params) shape;
        (i, params, first, next, each)
    | _ -> refuse shape
  in
  let step_tick, each = tick each in
  require (step_tick = ticks) shape;
  (* The join for the early return passes the continuing state on unchanged. *)
  let test, rest = arithmetic reps ~where each in
  let comparison, resume, rest =
    match rest with
    | Let
        ( x,
          Prim { prim; args = [ a; b ]; _ },
          Join
            {
              label;
              params;
              body = If { cond; then_ = Return hit; else_ };
              handler = Jump { label = k; args };
            } )
      when k = next && args = params && x = cond && hit = index
           && rep_of reps a = Float
           && rep_of reps b = Float
           && List.mem prim.name Rep.orderings ->
        ((prim.name, a, b), label, else_)
    | _ -> refuse shape
  in
  let update, rest = arithmetic reps ~where rest in
  let values =
    match rest with Jump { label; args } when label = resume -> args | _ -> refuse shape
  in
  let n = List.length params in
  require (n > 0 && List.length first = n && List.length values = n) shape;
  require (n <= 8) (Printf.sprintf "`%s` changes more than 8 variables" f.name);
  let state =
    List.map2
      (fun p (a, b) ->
        require
          (List.for_all (fun v -> rep_of reps v = Float) [ p; a; b ])
          (Printf.sprintf "`%s` changes a variable that is not a Float" f.name);
        (p, a, b))
      params (List.combine first values)
  in
  { inputs; init; state; test; comparison; update }

let plan ~reps ~find label params handler =
  let range = "the loop does not simply step through a range to its end" in
  let only = "the loop does more than compute Floats for the call and add its result to a total" in
  let counter, carried = match params with i :: vs -> (i, vs) | [] -> refuse range in
  require (rep_of reps counter = Int) range;
  let next, _, last, _, each = loop ~why:range label counter handler in
  require (rep_of reps last = Int && not (List.mem last params)) range;
  let ticks, body = tick each in
  let prepare, rest = arithmetic reps ~prepare:true ~where:"the loop" body in
  (* A literal bound limits speculative work even for lanes that finish
     immediately. All other carried variables must pass through unchanged. *)
  let bound, limit, fn, args, total, call_site, site =
    match rest with
    | Let
        ( bound,
          Lit (Int n),
          Let
            ( r,
              Call { fn; args; site = Some call_site },
              Let (s, Prim { prim; args = [ total; result ]; site }, Jump { label = k; args = back })
            ) )
      when k = next && prim.name = "+" && r = result ->
        require (n > 0L && n <= 256L) "the limit is not from 1 to 256";
        require (rep_of reps total = Int && List.mem total carried) only;
        require (back = List.map (fun v -> if v = total then s else v) carried) only;
        (bound, Int64.to_int n, fn, args, total, call_site, site)
    | Let (_, Lit (Int _), Let (_, Call _, _)) -> refuse only
    | Let (_, Call _, _) -> refuse "the limit is not written as a number, or a constant that is one"
    | _ -> refuse only
  in
  require
    (not (List.exists (fun (_, op) -> op = Convert total) prepare))
    "the call depends on the total so far";
  let search = search reps ticks (find fn) args bound in
  { counter; last; total; call_site; site; ticks; prepare; limit; search }

(* Whether [b] jumps to [label], as a loop's handler does to its own. *)
let rec jumps_to label = function
  | Let (_, _, rest) | Inc (_, rest) | Dec (_, rest) -> jumps_to label rest
  | Join j -> jumps_to label j.body || jumps_to label j.handler
  | Jump j -> j.label = label
  | If i -> jumps_to label i.then_ || jumps_to label i.else_
  | Switch s ->
      List.exists (fun (_, b) -> jumps_to label b) s.cases
      || Option.fold ~none:false ~some:(jumps_to label) s.default
  | Return _ | Panic _ -> false

let rec has_loop = function
  | Let (_, _, rest) | Inc (_, rest) | Dec (_, rest) -> has_loop rest
  | Join j -> jumps_to j.label j.handler || has_loop j.body || has_loop j.handler
  | Jump _ | Return _ | Panic _ -> false
  | If i -> has_loop i.then_ || has_loop i.else_
  | Switch s ->
      List.exists (fun (_, b) -> has_loop b) s.cases
      || Option.fold ~none:false ~some:has_loop s.default

(* The first call in a loop's own code, not that of a loop inside it, of a function that could be
   meant as a search: it loops, and gives an Int for Floats. *)
let call ~reps ~find handler =
  let searches (f : fn) =
    f.returns = Int && List.exists (fun p -> rep_of reps p = Float) f.params && has_loop f.body
  in
  let rec first = function
    | Let (_, Call { fn; site = Some at; _ }, _) when searches (find fn) -> Some (find fn, at)
    | Let (_, _, rest) | Inc (_, rest) | Dec (_, rest) -> first rest
    | Join j when jumps_to j.label j.handler -> first j.body
    | Join j -> either [ j.body; j.handler ]
    | If i -> either [ i.then_; i.else_ ]
    | Switch s -> either (List.map snd s.cases @ Option.to_list s.default)
    | Jump _ | Return _ | Panic _ -> None
  and either bodies = List.find_map first bodies in
  first handler

(** What becomes of the loop at [label], or [None] when it calls nothing like a search. [blocked]
    says why Emit cannot batch any loop here, if it cannot. *)
let examine ~reps ~find ~blocked label params handler =
  if not (jumps_to label handler) then None
  else
    Option.map
      (fun ((f : fn), at) ->
        let outcome =
          match blocked with
          | Some why -> Error why
          | None when not (takes_floats reps f) -> Error (parameters f)
          | None -> (
              match plan ~reps ~find label params handler with
              | p -> Ok p
              | exception Unsupported why -> Error why)
        in
        { callee = f.name; at; outcome })
      (call ~reps ~find handler)
