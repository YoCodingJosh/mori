(* Patterns compiled to decision trees, following Maranget's "Compiling pattern matching to
   good decision trees" (2008). A match is a matrix: one row per arm, one column per value
   being matched, which starts as the scrutinee alone. While the first row still tests
   something, the column of its first test is split: by constructor or literal into a
   [Switch], with a default for the rows that do not care when the tests seen do not cover
   the type, or, for a tuple, into one column per element. A row that tests nothing more
   has matched.

   A row can reach a leaf on more than one path, since a row that does not care about a
   column goes into every branch. Each leaf jumps to its arm with the values of the arm's
   names; an arm that one leaf reaches is then put in place of its jump, and one that
   several reach becomes a [Join], so its code is never copied.

   A test that is not a constructor, such as a regex or a binary pattern, is a predicate:
   it gives [Some] of a tuple of the values it binds, or [None]. A predicate in the first
   row splits the matrix in two: when it holds, that row goes on with its values bound and
   the later rows keep their own tests of the column; when it fails, the later rows alone.
   A column that mixes predicates with other tests is split by Maranget's mixture rule: the
   rows before the first predicate are compiled with the rest as their fallback. *)

open Mori_diag

type pat =
  | Any of Ir.var option  (** [_], or a name that binds the value *)
  | Con of { con : Ir.con; count : int; args : pat list }
      (** a constructor of a type with [count] constructors *)
  | Tuple of pat list
  | Lit of Ir.lit  (** a literal; the two [Bool]s cover their type *)
  | Pred of { check : Ir.expr -> Ir.expr; binds : pat list }
      (** [check] gives [Some] of a tuple of values, matched against [binds], or [None] *)

type ctx = {
  fresh : string -> Ir.var;
  label : unit -> int;  (** a fresh join point label *)
  span : Span.t;
  mutables : Ir.var -> bool;  (** the names a `var` binds, which [Let_mut] binds *)
}

type row = { pats : pat list; binds : (Ir.var * Ir.expr) list; arm : int }

let mk (c : ctx) e = Ir.mk c.span e
let is_any = function Any _ -> true | Con _ | Tuple _ | Lit _ | Pred _ -> false
let is_pred = function Pred _ -> true | Any _ | Con _ | Tuple _ | Lit _ -> false

(* The names a pattern binds, in order. *)
let rec names = function
  | Any (Some v) -> [ v ]
  | Any None | Lit _ -> []
  | Con { args = ps; _ } | Tuple ps | Pred { binds = ps; _ } -> List.concat_map names ps

let to_front i xs = List.nth xs i :: List.filteri (fun j _ -> j <> i) xs

let first_test (row : row) =
  let rec find i = function
    | [] -> None
    | p :: rest -> if is_any p then find (i + 1) rest else Some i
  in
  find 0 row.pats

let bind_any (row : row) v occ =
  match v with Some v -> row.binds @ [ (v, occ) ] | None -> row.binds

(* A row whose first column does not care: it binds the column's value to its name and
   stands for [n] wildcards over the value's parts. *)
let expand_any n occ (row : row) =
  match row.pats with
  | Any v :: rest ->
      Some { row with pats = List.init n (fun _ -> Any None) @ rest; binds = bind_any row v occ }
  | (Con _ | Tuple _ | Lit _ | Pred _) :: _ | [] -> None

(* Names each of the [n] parts of [occ], so a deeper test reads each once. *)
let parts (c : ctx) occ n make =
  let vars = List.init n (fun i -> c.fresh (Printf.sprintf "part%d" i)) in
  let body = make (List.map (fun v -> mk c (Ir.Var v)) vars) in
  List.fold_right
    (fun (i, (v : Ir.var)) body ->
      mk c (Ir.Let { var = v; value = mk c (Ir.Proj { target = occ; index = i }); body }))
    (List.mapi (fun i v -> (i, v)) vars)
    body

let same_test a b =
  match (a, b) with
  | Con x, Con y -> x.con.tag = y.con.tag
  | Lit x, Lit y -> x = y
  | (Con _ | Lit _ | Any _ | Tuple _ | Pred _), (Con _ | Lit _ | Any _ | Tuple _ | Pred _) -> false

(** {1 The tree} *)

type arms = { labels : int array; names : Ir.var list array; fail : int }
(** Each arm's join point label and names; [fail] is the arm that runs when no row matches. *)

let rec tree (c : ctx) (a : arms) (occs : Ir.expr list) (rows : row list) : Ir.expr =
  match rows with
  | [] -> mk c (Ir.Jump { label = a.labels.(a.fail); args = [] })
  | first :: _ -> (
      match first_test first with
      | None -> leaf c a first occs
      | Some i -> (
          let rows = List.map (fun r -> { r with pats = to_front i r.pats }) rows in
          let occs = to_front i occs in
          let occ = List.hd occs and rest = List.tl occs in
          let column_pred (r : row) = is_pred (List.hd r.pats) in
          match List.hd (List.hd rows).pats with
          | Pred _ -> predicate c a occ rest rows
          | (Tuple _ | Con _ | Lit _) when List.exists column_pred rows ->
              mixture c a occs rows ~column_pred
          | Tuple ps -> tuple c a occ rest rows (List.length ps)
          | Con _ | Lit _ -> switch c a occ rest rows
          | Any _ -> Ice.fail "Decision.tree: the chosen column tests nothing"))

(* The rows before the first predicate, with the rest as their fallback: a join point
   whose handler matches the rest. *)
and mixture c a occs rows ~column_pred =
  let rec split before = function
    | r :: later when not (column_pred r) -> split (r :: before) later
    | after -> (List.rev before, after)
  in
  let before, after = split [] rows in
  let label = c.label () in
  let fallback =
    {
      labels = Array.append a.labels [| label |];
      names = Array.append a.names [| [] |];
      fail = Array.length a.labels;
    }
  in
  mk c
    (Ir.Join
       { label; params = []; handler = tree c a occs after; body = tree c fallback occs before })

(* A row that has matched jumps to its arm with the values of the arm's names. *)
and leaf c a (row : row) occs =
  let bound =
    row.binds
    @ List.concat
        (List.map2
           (fun p occ ->
             match p with
             | Any (Some v) -> [ (v, occ) ]
             | Any None | Con _ | Tuple _ | Lit _ | Pred _ -> [])
           row.pats occs)
  in
  let value (v : Ir.var) =
    match List.find_opt (fun ((w : Ir.var), _) -> w.id = v.id) bound with
    | Some (_, occ) -> occ
    | None -> Ice.fail "Decision.leaf: `%s` is not bound on this path" v.name
  in
  mk c (Ir.Jump { label = a.labels.(row.arm); args = List.map value a.names.(row.arm) })

and tuple c a occ rest rows n =
  let specialize (row : row) =
    match row.pats with
    | Tuple ps :: later -> Some { row with pats = ps @ later }
    | Any _ :: _ -> expand_any n occ row
    | (Con _ | Lit _ | Pred _) :: _ | [] -> Ice.fail "Decision.tuple: a row is not a tuple"
  in
  parts c occ n (fun subs -> tree c a (subs @ rest) (List.filter_map specialize rows))

and switch c a occ rest rows =
  (* The tests in the column, each once, in the order they first appear. *)
  let heads =
    List.fold_left
      (fun acc (row : row) ->
        match row.pats with
        | ((Con _ | Lit _) as p) :: _ when not (List.exists (same_test p) acc) -> acc @ [ p ]
        | (Con _ | Lit _ | Any _ | Tuple _ | Pred _) :: _ | [] -> acc)
      [] rows
  in
  let case head =
    let n, test =
      match head with
      | Con { con; args; _ } -> (List.length args, Ir.Tag con)
      | Lit l -> (0, Ir.Lit l)
      | Any _ | Tuple _ | Pred _ -> Ice.fail "Decision.switch: a head is not a test"
    in
    let specialize (row : row) =
      match row.pats with
      | (Con { args; _ } as p) :: later when same_test p head ->
          Some { row with pats = args @ later }
      | (Lit _ as p) :: later when same_test p head -> Some { row with pats = later }
      | Any _ :: _ -> expand_any n occ row
      | (Con _ | Lit _ | Tuple _ | Pred _) :: _ | [] -> None
    in
    let rows = List.filter_map specialize rows in
    (test, parts c occ n (fun subs -> tree c a (subs @ rest) rows))
  in
  let complete =
    match heads with
    | Con { count; _ } :: _ -> List.length heads = count
    | Lit (Bool _) :: _ -> List.length heads = 2
    | (Lit _ | Any _ | Tuple _ | Pred _) :: _ | [] -> false
  in
  let defaults = List.filter_map (expand_any 0 occ) rows in
  mk c
    (Ir.Switch
       {
         scrutinee = occ;
         cases = List.map case heads;
         default = (if complete then None else Some (tree c a rest defaults));
       })

and predicate c a occ rest rows =
  match rows with
  | ({ pats = Pred { check; binds } :: later_cols; _ } as first) :: later ->
      let result = c.fresh "found" in
      let found = mk c (Ir.Var result) in
      let payload = mk c (Ir.Proj { target = found; index = 0 }) in
      (* The column moves to the end, where the later rows still test it. *)
      let moved (r : row) = { r with pats = (Any None :: List.tl r.pats) @ [ List.hd r.pats ] } in
      let matched =
        tree c a
          ((payload :: rest) @ [ occ ])
          ({ first with pats = (Tuple binds :: later_cols) @ [ Any None ] } :: List.map moved later)
      in
      let unmatched = tree c a (occ :: rest) later in
      mk c
        (Ir.Let
           {
             var = result;
             value = check occ;
             body =
               mk c
                 (Ir.If
                    {
                      cond = mk c (Ir.Prim { prim = "Option.is_some"; args = [ found ] });
                      then_ = matched;
                      else_ = unmatched;
                    });
           })
  | _ :: _ | [] -> Ice.fail "Decision.predicate: the first row is not a predicate"

(** {1 Placing the arms} *)

(* Counts the jumps to each label. The tree is built only of the nodes walked here, so
   these are all its jumps; arms' code is added after counting. *)
let rec count_jumps counts (e : Ir.expr) =
  let go = count_jumps counts in
  match e.e with
  | Jump { label; args } ->
      Hashtbl.replace counts label (1 + Option.value (Hashtbl.find_opt counts label) ~default:0);
      List.iter go args
  | Let { value; body; _ } | Let_mut { value; body; _ } ->
      go value;
      go body
  | If { cond; then_; else_ } ->
      go cond;
      go then_;
      go else_
  | Switch { scrutinee; cases; default } ->
      go scrutinee;
      List.iter (fun (_, b) -> go b) cases;
      Option.iter go default
  | Join { handler; body; _ } ->
      go handler;
      go body
  | Lit _ | Var _ | Global _ | Lam _ | App _ | Prim _ | Let_rec _ | Assign _ | Seq _ | Construct _
  | Record _ | Tuple _ | Field _ | Update _ | Proj _ | For _ | Break | Continue | Return _ | Panic _
  | Spawn _ | Send _ ->
      ()

(* Puts each arm that one leaf reaches in place of its jump. *)
let rec inline (c : ctx) (once : (int, Ir.var list * Ir.expr) Hashtbl.t) (e : Ir.expr) : Ir.expr =
  let go = inline c once in
  let kind : Ir.expr_kind =
    match e.e with
    | Jump { label; args } -> (
        match Hashtbl.find_opt once label with
        | Some (params, action) ->
            (List.fold_right2
               (fun (v : Ir.var) value body ->
                 if c.mutables v then mk c (Ir.Let_mut { var = v; value; body })
                 else mk c (Ir.Let { var = v; value; body }))
               params args action)
              .e
        | None -> e.e)
    | Let r -> Let { r with body = go r.body }
    | If r -> If { r with then_ = go r.then_; else_ = go r.else_ }
    | Switch r ->
        Switch
          {
            r with
            cases = List.map (fun (t, b) -> (t, go b)) r.cases;
            default = Option.map go r.default;
          }
    | Join r -> Join { r with handler = go r.handler; body = go r.body }
    | Let_mut _ | Lit _ | Var _ | Global _ | Lam _ | App _ | Prim _ | Let_rec _ | Assign _ | Seq _
    | Construct _ | Record _ | Tuple _ | Field _ | Update _ | Proj _ | For _ | Break | Continue
    | Return _ | Panic _ | Spawn _ | Send _ ->
        e.e
  in
  { e with e = kind }

(** The decision tree that matches [scrutinee] against each arm's pattern in turn and runs the first
    arm that matches, or [fail] when none does. *)
let compile (c : ctx) (scrutinee : Ir.expr) (arms : (pat * Ir.expr) list) ~(fail : Ir.expr) =
  let n = List.length arms in
  let labels = Array.init (n + 1) (fun _ -> c.label ()) in
  let names = Array.of_list (List.map (fun (p, _) -> names p) arms @ [ [] ]) in
  let rows = List.mapi (fun i (p, _) -> { pats = [ p ]; binds = []; arm = i }) arms in
  let t = tree c { labels; names; fail = n } [ scrutinee ] rows in
  let counts = Hashtbl.create 8 in
  count_jumps counts t;
  let actions = List.mapi (fun i (_, action) -> (i, action)) arms @ [ (n, fail) ] in
  let reached i = Option.value (Hashtbl.find_opt counts labels.(i)) ~default:0 in
  let once = Hashtbl.create 8 in
  List.iter
    (fun (i, action) -> if reached i = 1 then Hashtbl.replace once labels.(i) (names.(i), action))
    actions;
  (* Each arm that several leaves reach is a join point around the tree. *)
  List.fold_left
    (fun body (i, action) ->
      if reached i > 1 then
        mk c (Ir.Join { label = labels.(i); params = names.(i); handler = action; body })
      else body)
    (inline c once t) actions
