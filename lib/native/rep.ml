(* Rep: how each variable holds its value (D0095). A value known to be an `Int` is a plain
   64-bit integer in C, so arithmetic on it needs no tags and no counting; a `Bool` or `()`
   is a Mori value that is never a block, so it needs no counting either. A `Float` that is
   computed with is a plain double (D0123), and a sized integer that is, such as a `UInt32`,
   its 64 bits (D0130). Everything else is a counted Mori value. Emit
   converts between them where one meets another: a list holds
   Mori values, so an `Int` going into one is tagged, and one read out of it is untagged.

   What is known comes from two places. Core's types say what a variable bound to a Core
   variable holds (Lower notes it), and what an expression gives says the rest: a literal,
   arithmetic on an `Int`, a comparison, a list's length. Arithmetic's operands share one
   type, so one known `Int` among them makes them all `Int`s.

   A join point's parameter without a type, such as the value an `if` gives, and a
   function's result are found by iterating: each starts unknown, takes what every jump or
   return gives it, and the guesses grow until they hold. A guess never shrinks, so this
   ends. A value still unknown then, which only code that never runs can see, is a Mori
   value.

   Making a Mori value of a double takes a new block, where one of an `Int` only tags it. So
   a `Float` that is read out of a tuple or a constructor, or passed in, and then only stored, passed on or
   shown stays the block it was: it becomes a double only when the program computes with it,
   here or in a function or loop it is passed to. [wanted] finds those. What arithmetic gives
   is a double whatever becomes of it. A sized integer is a block too, and goes the same way.

   A small constructor's value, record or tuple is held as its fields, with no block, wherever
   nothing needs the block (D0135): it is made here or given by a call, and only taken apart,
   changed, passed around a loop, returned, or passed to a function that does no more with it.
   So `Ok(n)` returned to a caller that matches on it allocates nothing. Being stored, or given
   to a primitive or a closure, needs a block, and what needs one is made one from the start,
   so that no value is made twice. A function gives its result as fields only when some caller
   takes it apart, and takes a parameter so only when every caller has it so. *)

open Mori_diag
module Ints = Nir.Ints

type guess =
  | Unknown
  | Known of Nir.rep  (** never [Fields] *)
  | Parts of (Nir.shape * guess list) list
      (** held as fields: how, for each form it may take, in order *)

(* Whether some shape in both has a different number of fields in each. A generic function's
   parameter holds values of every type it is called with, so `(1, 2)` can meet `(1, 2, 3)`
   there, and `Err(e)` meet `None`, whose tags are the same. *)
let clash a b =
  let other (shape, gs) =
    match List.assoc_opt shape b with Some hs -> List.compare_lengths gs hs <> 0 | None -> false
  in
  List.exists other a

(* The least rep holding both: an `Int` and a `Bool` meet only as Mori values, and one that is
   fields meets one that is a block, or has other fields, only as a block. *)
let rec join a b =
  match (a, b) with
  | Unknown, x | x, Unknown -> x
  | Known x, Known y -> if x = y then a else Known Boxed
  | Parts a, Parts b when clash a b -> Known Boxed
  | Parts a, Parts b ->
      let widened (shape, gs) =
        match List.assoc_opt shape b with
        | Some hs -> (shape, List.map2 join gs hs)
        | None -> (shape, gs)
      in
      let added = List.filter (fun (shape, _) -> not (List.mem_assoc shape a)) b in
      Parts (List.sort compare (List.map widened a @ added))
  | Parts _, Known _ | Known _, Parts _ -> Known Boxed

(* The most fields a value held as them may have: enough for a small record, and few enough
   that copying them costs less than the block would. *)
let max_fields = 4

type ctx = {
  statics : Nir.static Ints.t;
  returns : (int, guess) Hashtbl.t;  (** each function's result, by index *)
  joins : (int, guess) Hashtbl.t;
      (** each parameter without a type, of a join point or a function, by id *)
  params : (int, Nir.var list) Hashtbl.t;
      (** the parameters of each function that is only called directly or as a value, by index *)
  wanted : (int, unit) Hashtbl.t;
      (** the variables the program computes with as `Float`s or sized integers *)
  blocks : (int, unit) Hashtbl.t;
      (** the variables that something needs as a block, though they could be held as fields *)
  apart : (int, unit) Hashtbl.t;
      (** the variables held as fields that the last round over the program saw used as such *)
}

let static ctx (v : Nir.var) = Option.value ~default:Nir.S_other (Ints.find_opt v.id ctx.statics)

(* What [v]'s type alone decides. *)
let typed ctx (v : Nir.var) =
  let if_wanted r = if Hashtbl.mem ctx.wanted v.id then Some (Known r) else None in
  match static ctx v with
  | S_int -> Some (Known Nir.Int)
  | S_immediate -> Some (Known Nir.Immediate)
  | S_float -> if_wanted Nir.Float
  | S_sized s -> if_wanted (Nir.Sized s)
  | S_string | S_list _ | S_compound | S_other -> None

(* An element read out of a list. A list of `Float`s holds doubles (D0126) and one of sized
   integers their bits (D0131), so one read out is a plain number already. *)
let element : Nir.static -> guess = function
  | S_list S_int -> Known Int
  | S_list S_immediate -> Known Immediate
  | S_list S_float -> Known Float
  | S_list (S_sized s) -> Known (Sized s)
  | S_list (S_string | S_list _ | S_compound | S_other)
  | S_int | S_sized _ | S_float | S_immediate | S_string | S_compound | S_other ->
      Known Boxed

(** The operands that say what numbers arithmetic, `min` or `max` works on: all of them, since they
    share one type, except that `*`, `/` and `**` go by the first alone, as a `Duration` times or
    divided by an `Int` and a `Float` to an `Int`'s power do. [None] for any other primitive. *)
let deciding name (args : 'a list) =
  match (name, args) with
  | ("+" | "-" | "%"), _ -> Some args
  | ("*" | "/" | "**" | "neg"), first :: _ -> Some [ first ]
  | ("min(_:_:)" | "max(_:_:)"), _dict :: operands -> Some operands
  | _ -> None

(* On plain numbers if any deciding operand is one. *)
let numeric gs =
  let number = function
    | Known (Nir.Int | Sized _ | Float) -> true
    | Known (Boxed | Immediate | Fields _) | Parts _ | Unknown -> false
  in
  match List.find_opt number gs with
  | Some g -> g
  | None -> if List.mem Unknown gs then Unknown else Known Boxed

let orderings = [ "=="; "!="; "<"; "<="; ">"; ">=" ]
let comparisons = orderings @ [ "not"; "=~" ]

(* A sized integer's conversions, by the primitive's name. *)
let sized_to method_ = List.map (fun t -> t ^ method_) Prim_table.sized_types

(* Primitives whose result is a `Float` whatever their operands. *)
let floats =
  "Float.atan2(_:)" :: "Int.to_float()"
  :: (List.map fst Prim_table.on_float @ sized_to ".to_float()")

(* Primitives whose result is an `Int` whatever their operands: counts, positions, and a
   sized integer widened. *)
let counts =
  [
    "List.length()";
    "String.length()";
    "Bytes.length()";
    "Match.start()";
    "List.count(_:)";
    "List.filter_put";
    "List[Int].sum()";
    "trace.enter";
    "iter.succ";
    "iter.first";
    "iter.last";
    "byte.last";
  ]
  @ ("Float.to_int()" :: sized_to ".to_int()")

(* Whether a primitive computes with its operands when they are `Float`s or sized integers, in
   a form Emit writes on plain numbers. *)
let computes name args =
  Option.is_some (deciding name args)
  || List.mem name orderings || List.mem name floats
  || List.mem name ("Float.to_int()" :: sized_to ".to_int()")
  || Option.is_some (Prim_table.on_integer name)

(* What is in the Option that primitive [name] gives. *)
let inside ctx name (args : Nir.var list) =
  match (name, args) with
  | ("String.to_int()" | "List.index_of(_:)"), _ -> Known Nir.Int
  | "String.to_float()", _ -> Known Nir.Float
  | ("List.get(_:)" | "List.last()" | "List.find(_:)"), xs :: _
  | ("List.max()" | "List.min()"), _ :: xs :: _ ->
      element (static ctx xs)
  | _ -> Known Nir.Boxed

let prim ctx guess (p : Prim_table.entry) (args : Nir.var list) =
  let name = p.name in
  (* An operand whose type says what number it is makes the operation one on them even when it
     is boxed, as a closure's parameter is. *)
  let operand v =
    match static ctx v with
    | S_int -> Known Nir.Int
    | S_sized s -> Known (Nir.Sized s)
    | S_float -> Known Nir.Float
    | S_immediate | S_string | S_list _ | S_compound | S_other -> guess v
  in
  match (deciding name args, args) with
  | _ when p.option -> Parts [ (Con 0, [ inside ctx name args ]); (Con 1, []) ]
  | Some operands, _ -> numeric (List.map operand operands)
  | None, _ when Option.is_some (Prim_table.on_integer name) -> (
      match Prim_table.on_integer name with
      | Some (Some s, _) -> Known (Sized s)
      | Some (None, _) | None -> Known Int)
  | None, _ when List.mem name comparisons || name = "iter.empty" -> Known Immediate
  | None, _ when List.mem name counts -> Known Int
  | None, _ when p == Prim_table.byte_at -> Known (Sized U8)
  | None, _ when List.mem name floats -> Known Float
  | None, xs :: _ when name = "List.index" || name = "List.index (borrowed)" || name = "iter.at" ->
      element (static ctx xs)
  | None, _ -> Known Boxed

(* How a field that [v] goes into is held, in a value held as its fields. A number that its type
   says is one is plain there, so whoever computes with it need not unbox it. *)
let field ctx guess (v : Nir.var) =
  match static ctx v with
  | S_int -> Known Nir.Int
  | S_sized s -> Known (Nir.Sized s)
  | S_float -> Known Nir.Float
  | S_immediate -> Known Nir.Immediate
  | S_string | S_list _ | S_compound | S_other -> (
      match guess v with Parts _ -> Known Nir.Boxed | (Unknown | Known _) as g -> g)

(* How the fields of the form that a value has are held: its constructor is [tag] where a
   switch has said so. *)
let form_of forms ~tag =
  match (tag, forms) with
  | Some t, _ -> List.assoc_opt (Nir.Con t) forms
  | None, [ (_, gs) ] -> Some gs
  | None, ([] | _ :: _ :: _) -> None

let expr ctx guess ~tag (e : Nir.expr) =
  match e with
  | Lit (Int _) -> Known Nir.Int
  | Lit (Float _) -> Known Float
  | Lit (Sized (s, _)) -> Known (Sized s)
  | Lit (Bool _ | Unit) -> Known Immediate
  | Lit (Decimal _ | Big _ | Duration _ | String _ | Regex _ | Binary _) -> Known Boxed
  | Prim { prim = p; args; site = _ } -> prim ctx guess p args
  | Call { fn; _ } -> Option.value ~default:(Known Boxed) (Hashtbl.find_opt ctx.returns fn)
  | Make { shape; args } when List.length args <= max_fields ->
      let doubles = match shape with Record ds -> ds | Con _ | Tuple -> [] in
      let held i v = if List.mem i doubles then Known Nir.Float else field ctx guess v in
      Parts [ (shape, List.mapi held args) ]
  | Proj { target; index; double; borrow = _ } -> (
      match guess target with
      | Parts forms -> (
          match form_of forms ~tag:(tag target) with
          | Some gs -> List.nth gs index
          | None -> Unknown)
      | Unknown -> if double then Known Float else Unknown
      | Known _ -> Known (if double then Float else Boxed))
  | Update { target; index; double; value } -> (
      match guess target with
      | Parts [ (shape, gs) ] ->
          let given = if double then Known Nir.Float else field ctx guess value in
          Parts [ (shape, List.mapi (fun i g -> if i = index then given else g) gs) ]
      | Unknown -> Unknown
      | Parts _ | Known _ -> Known Boxed)
  | Make _ | Apply _ | Closure _ | Fn_value _ | Global _ | Captured _ -> Known Boxed
  | Vacate _ | Reset _ | Reuse _ -> Ice.fail "Rep.expr: reuse comes after this pass"

(* A function called through a closure takes and gives Mori values, as `apply` passes them. *)
let through_closure (f : Nir.fn) = Option.is_some f.self

(* [g] as [v] holds it: as a block, where something needs one. *)
let in_block ctx (v : Nir.var) g =
  match g with
  | Parts _ when Hashtbl.mem ctx.blocks v.id -> Known Nir.Boxed
  | Parts _ | Unknown | Known _ -> g

(* How a parameter, of a join point or a function called directly, is held so far. *)
let param ctx (p : Nir.var) =
  match typed ctx p with
  | Some g -> g
  | None -> in_block ctx p (Option.value ~default:Unknown (Hashtbl.find_opt ctx.joins p.id))

let one_form = function Parts [ (_, _ :: _) ] -> true | Parts _ | Unknown | Known _ -> false

(* One pass over [f]: every variable's guess, given the current guesses for join points and
   results, and whether a jump made a join point's guess grow, or something needed a block of
   what was held as fields, when [learn] lets it. *)
let pass ctx ~learn (f : Nir.fn) =
  let guesses = Hashtbl.create 64 in
  let guess (v : Nir.var) = Option.value ~default:Unknown (Hashtbl.find_opt guesses v.id) in
  let set (v : Nir.var) g = Hashtbl.replace guesses v.id (in_block ctx v g) in
  List.iter (fun v -> set v (if through_closure f then Known Nir.Boxed else param ctx v)) f.params;
  Option.iter (fun s -> set s (Known Nir.Boxed)) f.self;
  let params = Hashtbl.create 8 in
  let called = Hashtbl.create 8 in
  let bound = Hashtbl.create 64 in
  let grew = ref false in
  let returned = ref Unknown in
  (* [v] is used where only a block will do. *)
  let need (v : Nir.var) =
    match guess v with
    | Parts _ when learn && not (Hashtbl.mem ctx.blocks v.id) ->
        Hashtbl.replace ctx.blocks v.id ();
        grew := true
    | Parts _ | Unknown | Known _ -> ()
  in
  (* [v] is used where its fields will do. *)
  let apart (v : Nir.var) =
    match guess v with Parts _ -> Hashtbl.replace ctx.apart v.id () | Unknown | Known _ -> ()
  in
  (* [v] goes where what is held as [to_] is expected. *)
  let flow to_ v = match to_ with Known _ -> need v | Parts _ | Unknown -> apart v in
  let grow (p : Nir.var) g =
    if learn && Option.is_none (typed ctx p) then begin
      let old = Option.value ~default:Unknown (Hashtbl.find_opt ctx.joins p.id) in
      let grown = join old g in
      if grown <> old then begin
        Hashtbl.replace ctx.joins p.id grown;
        set p (param ctx p);
        grew := true
      end
    end
  in
  (* [args] go to the parameters of function [index]. One that no type says is a number is a
     Mori value, whatever number a caller has for it: generic code would box it at each use. *)
  let give index args =
    match Hashtbl.find_opt ctx.params index with
    | None -> List.iter need args
    | Some ps ->
        List.iter2
          (fun p a ->
            grow p (match guess a with Known _ -> Known Nir.Boxed | (Unknown | Parts _) as g -> g);
            flow (param ctx p) a)
          ps args
  in
  (* [tags] says which constructor each variable switched on so far has. *)
  let rec visit tags (b : Nir.body) =
    match b with
    | Let (x, e, rest) ->
        let tag (v : Nir.var) = Ints.find_opt v.id tags in
        set x (match typed ctx x with Some g -> g | None -> expr ctx guess ~tag e);
        (match e with
        | Proj { target; _ } -> (
            match guess target with
            | Parts (_ :: _ :: _) when Option.is_none (tag target) -> need target
            | Parts _ | Unknown | Known _ -> apart target)
        | Update { target; value; _ } ->
            apart target;
            need value
        | Call { fn; args; site = _ } ->
            Hashtbl.replace called x.id ();
            give fn args
        | Prim { prim = { name = "List.set"; _ }; args = [ xs; i; v ]; site = _ }
          when Hashtbl.mem bound v.id && one_form (guess v) ->
            (* Its fields can be written over those of the element there. *)
            List.iter need [ xs; i ];
            apart v
        | Lit _ | Make _ | Apply _ | Closure _ | Fn_value _ | Prim _ | Global _ | Captured _ ->
            List.iter need (Nir.expr_vars e)
        | Vacate _ | Reset _ | Reuse _ -> Ice.fail "Rep.pass: reuse comes after this pass");
        Hashtbl.replace bound x.id ();
        visit tags rest
    | Join { label; params = ps; handler; body } ->
        Hashtbl.replace params label ps;
        List.iter (fun p -> set p (param ctx p)) ps;
        visit tags body;
        visit tags handler
    | Jump { label = 0; args } -> give f.index args
    | Jump { label; args } ->
        List.iter2
          (fun p a ->
            grow p (guess a);
            flow (guess p) a)
          (match Hashtbl.find_opt params label with
          | Some ps -> ps
          | None -> Ice.fail "Rep.pass: a jump to label %d before its join point" label)
          args
    | If { then_; else_; cond = _ } ->
        visit tags then_;
        visit tags else_
    | Switch { scrutinee; cases; default } ->
        apart scrutinee;
        (* A case for a constructor that nothing has made so far is left until something does. *)
        let cases, default =
          match guess scrutinee with
          | Parts forms -> Nir.reachable ~shapes:(List.map fst forms) cases default
          | Unknown | Known _ -> (cases, default)
        in
        List.iter
          (fun ((t : Nir.test), b) ->
            visit (match t with Tag n -> Ints.add scrutinee.id n tags | Lit _ -> tags) b)
          cases;
        Option.iter (visit tags) default
    | Return x -> (
        returned := join !returned (guess x);
        match Hashtbl.find ctx.returns f.index with
        (* What a call gave as fields becomes a block here, once, as a function returns once. *)
        | Known _ when Hashtbl.mem called x.id -> ()
        | returns -> flow returns x)
    | Panic { message; site = _ } -> need message
    | Inc _ | Dec _ -> Ice.fail "Rep.pass: the body already counts references"
  in
  visit Ints.empty f.body;
  (guesses, !returned, !grew)

(* Whether [f]'s result can be decided here: a function called directly, which is not the
   program itself nor a global's computation, whose results the runtime holds as values. *)
let decides ~fixed (f : Nir.fn) = (not (through_closure f)) && not (List.mem f.index fixed)

(* What a primitive's name says of its result, which has no type of its own when no variable of
   the program's names it: `text.lines()` in `for line in text.lines()`. A loop over what is
   known to be a list steps through it without a call or a boxed index (Emit). *)
let result_static statics (p : Prim_table.entry) (args : Nir.var list) : Nir.static =
  let like (v : Nir.var) = Option.value ~default:Nir.S_other (Ints.find_opt v.id statics) in
  match (p.name, args) with
  (* An element is what the list's type says: the character `a[j - 1]` is a `String` when `a` is
     a `List[String]`. *)
  | ("List.index" | "iter.at"), xs :: _ -> Nir.element_static statics xs
  | "Bytes.to_list()", _ -> S_list (S_sized U8)
  | ("String.chars()" | "String.lines()" | "String.split(_:)"), _ -> S_list S_string
  | "Range.to_list()", _ -> S_list S_int
  | ( ( "List.filter(_:)" | "List.take(_:)" | "List.drop(_:)" | "List.drop_last(_:)"
      | "List.reversed()" | "List.sorted_by_keys" ),
      xs :: _ )
  | "List.sorted_by(_:)", _ :: xs :: _ -> (
      match like xs with
      | S_list _ as s -> s
      | S_int | S_sized _ | S_float | S_immediate | S_string | S_compound | S_other ->
          S_list S_other)
  | ( ( "List.of" | "List.map(_:)" | "List.filter_map(_:)" | "List.enumerate()" | "List.zip(_:)"
      | "List[List[T]].flatten()" | "Range.map(_:)" | "Range.filter(_:)" | "Map.keys()"
      | "Map.values()" | "Map.entries()" ),
      _ ) ->
      S_list S_other
  | ( ( "String.concat" | "String.trim()" | "String.trim_end()" | "String.trim_start()"
      | "String.drop(_:)" | "String.lower()" | "String.upper()" | "String.capitalized()"
      | "String.take(_:)" | "String.drop_last(_:)" | "String.repeat(_:)" | "String.replace(_:with:)"
      | "List[String].join(_:)" ),
      _ ) ->
      S_string
  | _ -> S_other

(* What Core's types say, with what is known of the results that have no Core variable. *)
let read_statics (p : Nir.program) =
  let rec visit statics (b : Nir.body) =
    match b with
    | Let (x, Prim { prim; args; site = _ }, rest) when not (Ints.mem x.id statics) -> (
        match result_static statics prim args with
        | S_other -> visit statics rest
        | (S_int | S_sized _ | S_float | S_immediate | S_string | S_list _ | S_compound) as s ->
            visit (Ints.add x.id s statics) rest)
    | Let (_, _, rest) | Inc (_, rest) | Dec (_, rest) -> visit statics rest
    | Join { handler; body; label = _; params = _ } -> visit (visit statics body) handler
    | If { then_; else_; cond = _ } -> visit (visit statics then_) else_
    | Switch { cases; default; scrutinee = _ } ->
        List.fold_left visit statics (List.map snd cases @ Option.to_list default)
    | Jump _ | Return _ | Panic _ -> statics
  in
  List.fold_left (fun statics (f : Nir.fn) -> visit statics f.body) p.statics p.fns

(* The `Float`s and sized integers the program computes with, by variable: the operands of arithmetic and
   comparisons, what goes into a record's field that holds a double, and then whatever is passed to one of them, as a loop's running total is each
   time around, until there are no more. *)
let wanted (p : Nir.program) =
  let found = Hashtbl.create 64 in
  (* What takes a block of its own as a Mori value: an `Int` is plain wherever it is known. *)
  let in_block (v : Nir.var) =
    match Ints.find_opt v.id p.statics with
    | Some (S_float | S_sized _) -> true
    | Some (S_int | S_immediate | S_string | S_list _ | S_compound | S_other) | None -> false
  in
  let changed = ref false in
  let want v =
    if in_block v && not (Hashtbl.mem found v.id) then begin
      Hashtbl.replace found v.id ();
      changed := true
    end
  in
  let pass_to params args =
    List.iter2 (fun (p : Nir.var) a -> if Hashtbl.mem found p.id then want a) params args
  in
  let fns = Hashtbl.create 64 in
  List.iter (fun (f : Nir.fn) -> Hashtbl.replace fns f.index f) p.fns;
  let rec visit (f : Nir.fn) labels (b : Nir.body) =
    let recur = visit f labels in
    match b with
    | Let (_, e, rest) ->
        (match e with
        | Prim { prim; args; site = _ } -> if computes prim.name args then List.iter want args
        | Call { fn; args; site = _ } -> pass_to (Hashtbl.find fns fn : Nir.fn).params args
        | Make { shape = Record doubles; args } ->
            List.iteri (fun i v -> if List.mem i doubles then want v) args
        | Update { double = true; value; _ } -> want value
        | Lit _ | Make _ | Proj _ | Update _ | Apply _ | Closure _ | Fn_value _ | Global _
        | Captured _ ->
            ()
        | Vacate _ | Reset _ | Reuse _ -> Ice.fail "Rep.wanted: reuse comes after this pass");
        recur rest
    | Join { label; params; handler; body } ->
        let labels = Ints.add label params labels in
        visit f labels handler;
        visit f labels body
    | Jump { label = 0; args } -> pass_to f.params args
    | Jump { label; args } -> pass_to (Ints.find label labels) args
    | If { then_; else_; cond = _ } ->
        recur then_;
        recur else_
    | Switch { cases; default; scrutinee = _ } ->
        List.iter (fun (_, b) -> recur b) cases;
        Option.iter recur default
    | Return _ | Panic _ -> ()
    | Inc _ | Dec _ -> Ice.fail "Rep.wanted: the body already counts references"
  in
  let rec settle () =
    changed := false;
    List.iter (fun (f : Nir.fn) -> visit f Ints.empty f.body) p.fns;
    if !changed then settle ()
  in
  settle ();
  found

(* The variables that each function's callers give its result to, by the function's index, and
   whether each function is used as a value. *)
let uses (p : Nir.program) =
  let results = Hashtbl.create 64 and values = Hashtbl.create 16 in
  let rec visit (b : Nir.body) =
    match b with
    | Let (x, Call { fn; _ }, rest) ->
        Hashtbl.add results fn x;
        visit rest
    | Let (_, Fn_value fn, rest) ->
        Hashtbl.replace values fn ();
        visit rest
    | Let (_, _, rest) | Inc (_, rest) | Dec (_, rest) -> visit rest
    | Join { handler; body; label = _; params = _ } ->
        visit body;
        visit handler
    | If { then_; else_; cond = _ } ->
        visit then_;
        visit else_
    | Switch { cases; default; scrutinee = _ } ->
        List.iter (fun (_, b) -> visit b) cases;
        Option.iter visit default
    | Jump _ | Return _ | Panic _ -> ()
  in
  List.iter (fun (f : Nir.fn) -> visit f.body) p.fns;
  (Hashtbl.find_all results, Hashtbl.mem values)

(* Whether a function whose result could be fields gives it as a block after all: when none of
   the [results] is taken apart, or one is needed as a block and has several fields. A block
   that the function makes can take the memory of one it took apart (Reuse), as each node of a
   tree it maps does, which its caller could not do for it. *)
let gives_block ctx forms (results : Nir.var list) =
  let apart (x : Nir.var) = Hashtbl.mem ctx.apart x.id && not (Hashtbl.mem ctx.blocks x.id) in
  let several (_, gs) = List.compare_length_with gs 1 > 0 in
  (not (List.exists apart results))
  || (List.exists several forms && not (List.for_all apart results))

(** [p] with each variable's rep, and each function's result's. *)
let program (p : Nir.program) =
  let p = { p with statics = read_statics p } in
  let ctx =
    {
      statics = p.statics;
      returns = Hashtbl.create 64;
      joins = Hashtbl.create 64;
      params = Hashtbl.create 64;
      wanted = wanted p;
      blocks = Hashtbl.create 64;
      apart = Hashtbl.create 64;
    }
  in
  let fixed = p.entry :: List.map (fun (g : Nir.global) -> g.init) p.globals in
  List.iter
    (fun (f : Nir.fn) ->
      Hashtbl.replace ctx.returns f.index (if decides ~fixed f then Unknown else Known Boxed))
    p.fns;
  let results, used_as_value = uses p in
  List.iter
    (fun (f : Nir.fn) ->
      if not (through_closure f) then begin
        Hashtbl.replace ctx.params f.index f.params;
        (* A closure passes Mori values. *)
        if used_as_value f.index || results f.index = [] then
          List.iter (fun (p : Nir.var) -> Hashtbl.replace ctx.joins p.id (Known Nir.Boxed)) f.params
      end)
    p.fns;
  let rec settle () =
    Hashtbl.reset ctx.apart;
    let changed =
      List.fold_left
        (fun changed (f : Nir.fn) ->
          let _, returned, grew = pass ctx ~learn:true f in
          let changed = changed || grew in
          if decides ~fixed f then begin
            let old = Hashtbl.find ctx.returns f.index in
            let grown = join old returned in
            if grown <> old then Hashtbl.replace ctx.returns f.index grown;
            changed || grown <> old
          end
          else changed)
        false p.fns
    in
    if changed then settle ()
    else begin
      let boxed =
        List.filter
          (fun (f : Nir.fn) ->
            match Hashtbl.find ctx.returns f.index with
            | Parts forms -> gives_block ctx forms (results f.index)
            | Unknown | Known _ -> false)
          p.fns
      in
      List.iter (fun (f : Nir.fn) -> Hashtbl.replace ctx.returns f.index (Known Boxed)) boxed;
      if boxed <> [] then settle ()
    end
  in
  settle ();
  (* What is still unknown only code that never runs can see. *)
  let rec settled = function
    | Unknown -> Known Nir.Boxed
    | Known _ as g -> g
    | Parts forms -> Parts (List.map (fun (shape, gs) -> (shape, List.map settled gs)) forms)
  in
  let rec final g : Nir.rep =
    match settled g with
    | Unknown -> Boxed
    | Known r -> r
    | Parts forms ->
        Fields (List.map (fun (shape, gs) -> { Nir.shape; held = List.map final gs }) forms)
  in
  Hashtbl.filter_map_inplace (fun _ g -> Some (settled g)) ctx.returns;
  Hashtbl.filter_map_inplace (fun _ g -> Some (settled g)) ctx.joins;
  let reps =
    List.fold_left
      (fun reps (f : Nir.fn) ->
        let guesses, _, _ = pass ctx ~learn:false f in
        Hashtbl.fold
          (fun id g reps -> match final g with Nir.Boxed -> reps | r -> Ints.add id r reps)
          guesses reps)
      Ints.empty p.fns
  in
  {
    p with
    reps;
    fns =
      List.map
        (fun (f : Nir.fn) -> { f with returns = final (Hashtbl.find ctx.returns f.index) })
        p.fns;
  }
