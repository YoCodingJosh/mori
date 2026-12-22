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

exception Unsupported

let require ok = if not ok then raise Unsupported

let tick = function
  | Let (x, Prim { prim; args = []; _ }, Dec (y, rest)) when prim == Prim_table.tick && x = y ->
      (true, rest)
  | b -> (false, b)

(* Lower.loop gives each counted loop a continuation. Its parameters
   carry the new state to the exit or to the next iteration. *)
let loop label counter = function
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
  | _ -> raise Unsupported

(* Conversions are allowed in the caller's argument preparation. The running
   sum must never be read there, since the preceding lanes haven't added yet. *)
let arithmetic reps ?(prepare = false) body =
  let float x = rep_of reps x = Float in
  let rec take n acc = function
    | Let (x, e, rest) when float x ->
        require (n < 32);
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
          | _ -> raise Unsupported
        in
        take (n + 1) ((x, op) :: acc) rest
    | rest -> (List.rev acc, rest)
  in
  take 0 [] body

(* The only exits are the loop index on a hit, and the bound on exhaustion.
   In particular, the loop cannot inspect the index in its Float arithmetic. *)
let search reps ticks (f : fn) args limit_arg =
  require (f.self = None && f.returns = Int && List.length f.params = List.length args);
  let inputs, limit =
    match List.rev (List.combine f.params args) with
    | (bound, actual) :: inputs when actual = limit_arg && rep_of reps bound = Int ->
        require (List.for_all (fun (p, v) -> rep_of reps p = Float && rep_of reps v = Float) inputs);
        (inputs, bound)
    | _ -> raise Unsupported
  in
  let entry_tick, body = tick f.body in
  require (entry_tick = ticks);
  let init, rest = arithmetic reps body in
  let exit, range =
    match rest with
    | Join { label; params = []; handler = Return result; body } when result = limit -> (label, body)
    | _ -> raise Unsupported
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
    | _ -> raise Unsupported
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
        let next, carried, stop, done_, each = loop label i handler in
        require (last = stop && done_ = exit);
        require (List.length carried = List.length params);
        (i, params, first, next, each)
    | _ -> raise Unsupported
  in
  let step_tick, each = tick each in
  require (step_tick = ticks);
  (* The join for the early return passes the continuing state on unchanged. *)
  let test, rest = arithmetic reps each in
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
    | _ -> raise Unsupported
  in
  let update, rest = arithmetic reps rest in
  let values =
    match rest with Jump { label; args } when label = resume -> args | _ -> raise Unsupported
  in
  let n = List.length params in
  require (n > 0 && n <= 8 && List.length first = n && List.length values = n);
  let state =
    List.map2
      (fun p (a, b) ->
        require (List.for_all (fun v -> rep_of reps v = Float) [ p; a; b ]);
        (p, a, b))
      params (List.combine first values)
  in
  { inputs; init; state; test; comparison; update }

let plan ~reps ~find label params handler =
  try
    let counter, carried = match params with i :: vs -> (i, vs) | [] -> raise Unsupported in
    require (rep_of reps counter = Int);
    let next, _, last, _, each = loop label counter handler in
    require (rep_of reps last = Int && not (List.mem last params));
    let ticks, body = tick each in
    let prepare, rest = arithmetic reps ~prepare:true body in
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
                Let
                  (s, Prim { prim; args = [ total; result ]; site }, Jump { label = k; args = back })
              ) )
        when k = next && prim.name = "+" && r = result && n > 0L && n <= 256L ->
          require (rep_of reps total = Int && List.mem total carried);
          require (back = List.map (fun v -> if v = total then s else v) carried);
          (bound, Int64.to_int n, fn, args, total, call_site, site)
      | _ -> raise Unsupported
    in
    require (not (List.exists (fun (_, op) -> op = Convert total) prepare));
    let search = search reps ticks (find fn) args bound in
    Some { counter; last; total; call_site; site; ticks; prepare; limit; search }
  with Unsupported -> None
