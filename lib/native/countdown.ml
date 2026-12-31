(* A small recursion returning a tag and fields, such as
     if n == 0 { return base }
     let x = step(n - 1, ...)? ...
   can expose the successful path to C when called with a literal count.
   Give each nonzero step its own C function so the calls can inline.
   Keep the original function for zero and for every other call.

   This is an emission plan, after all analysis and reference counting.
   Each copy keeps its variables and labels in a separate C scope. The
   only rewritten expression is a direct call with the same signature,
   arguments and crash site. *)

open Nir

let rec map_calls call (b : body) =
  let next = map_calls call in
  match b with
  | Let (x, Call c, rest) ->
      let fn = call c.fn c.args in
      Let (x, Call { c with fn }, next rest)
  | Let (x, e, rest) -> Let (x, e, next rest)
  | Inc (x, rest) -> Inc (x, next rest)
  | Dec (x, rest) -> Dec (x, next rest)
  | If i -> If { i with then_ = next i.then_; else_ = next i.else_ }
  | Join j -> Join { j with body = next j.body; handler = next j.handler }
  | Switch s ->
      Switch
        {
          s with
          cases = List.map (fun (t, b) -> (t, next b)) s.cases;
          default = Option.map next s.default;
        }
  | Return _ | Jump _ | Panic _ -> b

let rec inspect visit (b : body) =
  let next = inspect visit in
  visit b;
  match b with
  | Let (_, _, rest) | Inc (_, rest) | Dec (_, rest) -> next rest
  | If i ->
      next i.then_;
      next i.else_
  | Join j ->
      next j.body;
      next j.handler
  | Switch s ->
      List.iter (fun (_, b) -> next b) s.cases;
      Option.iter next s.default
  | Return _ | Jump _ | Panic _ -> ()

(* Check that the sole direct call is to this function at exactly n-1.
   A jump must neither restart the function nor need the enclosing join.
   A scheduler tick before the test rules out the whole pattern. *)
let countdown ~reps ~mentions literals (f : fn) =
  let check p label handler position =
    let size = ref 0 and steps = ref Vars.empty and calls = ref 0 and valid = ref true in
    inspect
      (fun b ->
        incr size;
        match b with
        | Let (x, Prim { prim; args = [ v; one ]; _ }, _)
          when prim.name = "-" && v = p
               && Hashtbl.find_opt literals one.id = Some 1L
               && rep_of reps x = Int ->
            steps := Vars.add x.id !steps
        | Let (_, Call { fn; args; _ }, _) ->
            incr calls;
            if fn <> f.index || not (Vars.mem (List.nth args position).id !steps) then
              valid := false
        | Jump { label = l; _ } when l = 0 || l = label -> valid := false
        | Let _ | If _ | Join _ | Switch _ | Inc _ | Dec _ | Jump _ | Return _ | Panic _ -> ())
      handler;
    if !valid && !calls = 1 && !size <= 48 then Some (position, handler) else None
  in
  match (f.returns, f.body) with
  | ( Fields (_ :: _ :: _),
      Let
        ( zero,
          Lit (Int 0L),
          Let
            ( test,
              Prim { prim; args = [ p; z ]; _ },
              Join
                {
                  label;
                  params = [];
                  body = If { cond; else_ = Jump { label = k; args = [] }; _ };
                  handler;
                } ) ) )
    when f.self = None && prim.name = "==" && zero = z && cond = test && label = k
         && rep_of reps p = Int
         && rep_of reps zero = Int
         && rep_of reps test = Immediate
         && not (mentions zero handler || mentions test handler) ->
      Option.bind (List.find_index (( = ) p) f.params) (check p label handler)
  | _ -> None

(* A literal is known by its unique variable. A call with fewer steps can
   share the end of a longer chain. Limit expansion to twelve small copies
   per function, however many sites call it. *)
let functions ~reps ~mentions fns =
  let literals = Hashtbl.create 64 and plans = Hashtbl.create 8 and next = ref 0 in
  List.iter
    (fun f ->
      next := max !next (f.index + 1);
      inspect
        (function
          | Let (x, Lit (Int n), _) when rep_of reps x = Int -> Hashtbl.add literals x.id n
          | _ -> ())
        f.body;
      Option.iter
        (fun (pos, code) -> Hashtbl.add plans f.index (f, pos, code))
        (countdown ~reps ~mentions literals f))
    fns;
  if Hashtbl.length plans = 0 then fns
  else
    let made = Hashtbl.create 16 and copies = ref [] in
    let rec step f code n =
      if n = 0 then f.index
      else
        match Hashtbl.find_opt made (f.index, n) with
        | Some i -> i
        | None ->
            let child = step f code (n - 1) in
            let index = !next in
            incr next;
            let body = map_calls (fun _ _ -> child) code in
            copies := { f with index; name = "down_" ^ f.name; body } :: !copies;
            Hashtbl.add made (f.index, n) index;
            index
    in
    let call fn args =
      match Hashtbl.find_opt plans fn with
      | None -> fn
      | Some (f, pos, code) -> (
          match Hashtbl.find_opt literals (List.nth args pos).id with
          | Some n when n > 0L && n <= 12L -> step f code (Int64.to_int n)
          | _ -> fn)
    in
    let rewrite f = { f with body = map_calls call f.body } in
    let main = List.map rewrite fns in
    List.rev_append !copies main
