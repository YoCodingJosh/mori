(* Programs made from nothing that mean to be right: they call the prelude's functions, found by
   their types in its source, on values at the edges of what those take, and print what they get.
   They share values between variables, change some in place and loop, which is where a built
   program, which reuses memory, could part from the interpreter. *)

open Mori_syntax

type ty = Con of string * ty list | Fn of ty list * ty | Tuple of ty list | Param of string

(* {1 The prelude's functions} *)

type fn = {
  owner : ty;
  name : string;
  on_self : bool;  (** called on a value of [owner], rather than on the type *)
  params : (string option * ty) list;  (** each with its label, if it is written *)
  result : ty;
}

let rec of_ast ~params (t : Ast.type_expr) =
  let go = of_ast ~params in
  match t.ty with
  | T_named { name = { name = { text; _ }; _ }; args = [] } when List.mem text params -> Param text
  | T_named { name; args } -> Con (name.name.text, List.map go args)
  | T_option t -> Con ("Option", [ go t ])
  | T_unit -> Tuple []
  | T_tuple ts -> Tuple (List.map go ts)
  | T_function { params = ps; result } -> Fn (List.map go ps, go result)
  | T_error -> Tuple []

let named ps = List.map (fun (p : Ast.type_param) -> p.param_name.text) ps

(* What the functions here are about; the rest of the prelude is the system's, or C's. *)
let pure =
  [
    "Int"; "Float"; "Decimal"; "BigInt"; "Int8"; "UInt8"; "UInt32"; "UInt64"; "String"; "Bytes";
    "List"; "Map"; "Range"; "Option"; "Result";
  ]
  [@ocamlformat "disable"]

let functions (prelude : Ast.file) =
  let types = Hashtbl.create 32 in
  let items =
    List.filter_map (function Ast.Top_item i -> Some i | Top_stmt _ -> None) prelude.top
  in
  List.iter
    (fun (i : Ast.item) ->
      match i.item with
      | I_type t -> Hashtbl.replace types t.type_name.text (named t.type_params)
      | _ -> ())
    items;
  let fn (i : Ast.item) =
    match i.item with
    | I_fn ({ fn_name = Fn_in_type { type_name = { text = owner; _ }; name }; _ } as f)
      when List.mem owner pure && i.pub <> None ->
        let owned = Option.value (Hashtbl.find_opt types owner) ~default:[] in
        let params = owned @ named f.type_params in
        let on_self, changes =
          match f.params with
          | { param = Self_param { var_ }; _ } :: _ -> (true, var_)
          | _ -> (false, false)
        in
        let param i (p : Ast.param) =
          match p.param with
          | Self_param _ -> None
          | Param { label; name; annot; _ } ->
              let first = i = if on_self then 1 else 0 in
              let label =
                match label with
                | Some (Label l) -> Some l.text
                | Some (No_label _) -> None
                | None -> if first then None else Some name.text
              in
              Some (label, of_ast ~params annot)
        in
        if changes || name.text = "ptr" then None
        else
          Some
            {
              owner = Con (owner, List.map (fun p -> Param p) owned);
              name = name.text;
              on_self;
              params = List.filter_map Fun.id (List.mapi param f.params);
              result = Option.fold ~none:(Tuple []) ~some:(of_ast ~params) f.result;
            }
    | _ -> None
  in
  Array.of_list (List.filter_map fn items)

(* Binds the parameters of [pattern] so that it is [goal], if it can be. *)
let rec matches bound pattern goal =
  match (pattern, goal) with
  | Param p, _ -> (
      match List.assoc_opt p bound with
      | Some t -> if t = goal then Some bound else None
      | None -> Some ((p, goal) :: bound))
  | Con (a, xs), Con (b, ys) when a = b -> all bound xs ys
  | Tuple xs, Tuple ys -> all bound xs ys
  | Fn (xs, x), Fn (ys, y) -> all bound (x :: xs) (y :: ys)
  | (Con _ | Tuple _ | Fn _), _ -> None

and all bound xs ys =
  if List.length xs <> List.length ys then None
  else
    List.fold_left2
      (fun bound x y -> Option.bind bound (fun bound -> matches bound x y))
      (Some bound) xs ys

(* {1 Expressions} *)

type t = {
  r : Random.State.t;
  fns : fn array;
  mutable vars : (string * ty) list;  (** what is in scope *)
  mutable next : int;
}

let pick t a = a.(Random.State.int t.r (Array.length a))
let chance t percent = Random.State.int t.r 100 < percent
let int = Con ("Int", [])
let string = Con ("String", [])
let bool = Con ("Bool", [])
let list t = Con ("List", [ t ])
let option t = Con ("Option", [ t ])

let scalars =
  Array.map
    (fun name -> Con (name, []))
    [|
      "Int"; "Int"; "String"; "String"; "Bool"; "Float"; "Decimal"; "BigInt"; "UInt8"; "Int8";
      "UInt32"; "UInt64"; "Duration"; "Bytes";
    |]
  [@ocamlformat "disable"]

(* A type to use where any will do. *)
let rec some_type t depth =
  if depth = 0 || chance t 55 then pick t scalars
  else
    let inner () = some_type t (depth - 1) in
    match Random.State.int t.r 6 with
    | 0 | 1 -> list (inner ())
    | 2 -> option (inner ())
    | 3 -> Tuple [ inner (); inner () ]
    | 4 ->
        Con ("Map", [ pick t [| int; string; Con ("Decimal", []); Con ("Float", []) |]; inner () ])
    | _ -> Con ("Result", [ inner (); string ])

let rec ground t bound = function
  | Param p -> (
      match List.assoc_opt p !bound with
      | Some ty -> ty
      | None ->
          let ty = some_type t 1 in
          bound := (p, ty) :: !bound;
          ty)
  | Con (n, ts) -> Con (n, List.map (ground t bound) ts)
  | Tuple ts -> Tuple (List.map (ground t bound) ts)
  | Fn (ps, r) -> Fn (List.map (ground t bound) ps, ground t bound r)

let ints =
  [| "0"; "1"; "2"; "3"; "7"; "-1"; "-2"; "10"; "64"; "255"; "9223372036854775807"; "-9007199254740993" |]
  [@ocamlformat "disable"]

let small = [| "0"; "1"; "2"; "3"; "5"; "-1" |]
let floats = [| "0.0"; "-0.0"; "1.5"; "-2.5"; "0.1"; "1.0e300"; "1.0e-7"; "123456789.125"; "3.0" |]
let decimals = [| "0d"; "0.00d"; "1.50d"; "-2.5d"; "12345678901234567890.123d"; "0.001d"; "3d" |]
let durations = [| "0s"; "5s"; "1500ms"; "90m"; "2h"; "1ms"; "250us" |]

let strings =
  [|
    "\"\""; "\"a\""; "\"abc\""; "\"b,a,,c\""; "\"  pad \""; "\"héllo\""; "\"日本 🌳\""; "\"a\\nb\\n\"";
    "\"42\""; "\"-7\""; "\"1.50\""; "\"1e3\""; "\"ÀÉ\""; "\"tab\\t\\\"q\\\"\""; "\"90s\"";
    "\"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\"";
  |]
  [@ocamlformat "disable"]

let numbers = [ "Int"; "Float"; "Decimal"; "BigInt"; "UInt8"; "Int8"; "UInt32"; "UInt64" ]
let in_parens s = "(" ^ s ^ ")"

let rec literal t depth ty =
  let sub ty = expr t (depth - 1) ty in
  let several f = List.init (Random.State.int t.r 4) (fun _ -> f ()) in
  match ty with
  | Con ("Int", _) -> if chance t 75 then pick t small else pick t ints
  | Con ("Float", _) -> pick t floats
  | Con ("Decimal", _) -> pick t decimals
  | Con ("Duration", _) -> pick t durations
  | Con ("BigInt", _) -> Printf.sprintf "(%s).to_big_int()" (pick t ints)
  | Con ("Bool", _) -> if chance t 50 then "true" else "false"
  | Con ("String", _) -> pick t strings
  | Con ("Bytes", _) -> pick t [| "<<1, 2, 255>>"; "\"héy\".to_utf8()"; "<<>>"; "Bytes.zeroed(3)" |]
  | Con ("Regex", _) -> pick t [| "/a+/"; "/(?<x>[a-z])/"; "/,/"; "/\\d+/" |]
  | Con ("Range", _) -> pick t [| "0..<4"; "1..=3"; "3..<1"; "-2..=2" |]
  | Con ("List", [ e ]) -> "[" ^ String.concat ", " (several (fun () -> sub e)) ^ "]"
  | Con ("Map", [ k; v ]) -> (
      match several (fun () -> sub k ^ " => " ^ sub v) with
      | [] -> "%{}"
      | entries -> "%{ " ^ String.concat ", " entries ^ " }")
  | Con ("Option", [ e ]) -> if chance t 25 then "None" else "Some(" ^ sub e ^ ")"
  | Con ("Result", [ a; b ]) -> if chance t 30 then "Err(" ^ sub b ^ ")" else "Ok(" ^ sub a ^ ")"
  | Con (sized, []) -> Printf.sprintf "%s.from(%s)" sized (pick t [| "0"; "1"; "3"; "100"; "127" |])
  | Con (_, _) | Param _ -> "todo"
  | Tuple [] -> "()"
  | Tuple ts -> in_parens (String.concat ", " (List.map sub ts))
  | Fn (params, result) ->
      let kept = t.vars in
      let names = List.map (fun ty -> fresh t ty) params in
      let body = sub result in
      t.vars <- kept;
      if names = [] then "{ " ^ body ^ " }"
      else Printf.sprintf "{ %s -> %s }" (String.concat ", " names) body

and fresh t ty =
  let name = Printf.sprintf "v%d" t.next in
  t.next <- t.next + 1;
  t.vars <- (name, ty) :: t.vars;
  name

and expr t depth ty =
  let known = List.filter (fun (_, u) -> u = ty) t.vars in
  if known <> [] && chance t 45 then fst (pick t (Array.of_list known))
    (* A regex has its captures in its type, so only one written out is sure to fit. *)
  else if depth <= 0 || ty = Con ("Regex", []) then literal t 0 ty
  else
    let roll = Random.State.int t.r 100 in
    if roll < 30 then literal t depth ty
    else if roll < 75 then Option.value (call t depth ty) ~default:(literal t depth ty)
    else if roll < 90 then operator t depth ty
    else
      let cond = expr t (depth - 1) bool in
      let one = expr t (depth - 1) ty in
      let other = expr t (depth - 1) ty in
      in_parens (Printf.sprintf "if %s { %s } else { %s }" cond one other)

(* A call of some function that gives a [ty]. *)
and call t depth ty =
  let fits =
    Array.to_list t.fns
    |> List.filter_map (fun f -> Option.map (fun b -> (f, b)) (matches [] f.result ty))
  in
  match fits with
  | [] -> None
  | _ :: _ ->
      let f, bound = pick t (Array.of_list fits) in
      let bound = ref bound in
      let give ty = expr t (depth - 1) (ground t bound ty) in
      let owner = match f.owner with Con (n, _) -> n | Fn _ | Tuple _ | Param _ -> "?" in
      let on = if f.on_self then in_parens (give f.owner) else owner in
      let args =
        List.map
          (fun (label, ty) ->
            (* A count this large only runs out of memory. *)
            let arg =
              if ty = int && List.mem f.name [ "repeat"; "zeroed"; "pad_right"; "to_fixed" ] then
                pick t [| "0"; "1"; "4"; "9" |]
              else give ty
            in
            Option.fold ~none:arg ~some:(fun l -> l ^ ": " ^ arg) label)
          f.params
      in
      Some (Printf.sprintf "%s.%s(%s)" on f.name (String.concat ", " args))

and operator t depth ty =
  let sub ty = expr t (depth - 1) ty in
  let two ops ty =
    let left = sub ty in
    in_parens (Printf.sprintf "%s %s %s" left (pick t ops) (sub ty))
  in
  let rec ordered () = match pick t scalars with Con ("Bytes", _) -> ordered () | ty -> ty in
  match ty with
  | Con ("Int", _) when chance t 20 ->
      in_parens (Printf.sprintf "%s ** %s" (in_parens (sub int)) (pick t small))
  | Con (n, []) when List.mem n numbers -> two [| "+"; "-"; "*"; "/"; "%" |] ty
  | Con ("Duration", _) -> two [| "+"; "-" |] ty
  | Con ("String", _) -> Printf.sprintf "\"#{%s}|#{%s}\"" (sub (some_type t 1)) (sub string)
  | Con ("Bool", _) -> (
      match Random.State.int t.r 4 with
      | 0 -> two [| "&&"; "||" |] bool
      | 1 -> "!" ^ in_parens (sub bool)
      | 2 -> two [| "<"; "<="; ">"; ">=" |] (ordered ())
      | _ -> two [| "=="; "!=" |] (some_type t 1))
  | _ ->
      if chance t 50 then in_parens (Printf.sprintf "%s ?? %s" (sub (option ty)) (sub ty))
      else
        (* Mostly within the list, since a crash ends the program. *)
        let index = if chance t 95 then "0" else "1" in
        Printf.sprintf "(%s).appended(%s)[%s]" (sub (list ty)) (sub ty) index

let rec written = function
  | Con ("Option", [ t ]) -> written t ^ "?"
  | Con (n, []) | Param n -> n
  | Con (n, ts) -> n ^ "[" ^ String.concat ", " (List.map written ts) ^ "]"
  | Tuple ts -> in_parens (String.concat ", " (List.map written ts))
  | Fn (ps, r) -> in_parens (String.concat ", " (List.map written ps)) ^ " -> " ^ written r

(* {1 Statements} *)

(* A variable of its own for a list or a map, which is then changed while another name still holds
   what it was. *)
let changed t =
  let e = some_type t 1 in
  let show name = Printf.sprintf "print(\"#{%s}\")" name in
  let value ty = expr t 1 ty in
  if chance t 60 then
    let ty = list e in
    let start = expr t 2 ty in
    let v = fresh t ty in
    let change () =
      match Random.State.int t.r 4 with
      | 0 -> Printf.sprintf "%s[%s] = %s" v (pick t [| "0"; "0"; "1" |]) (value e)
      | 1 -> Printf.sprintf "if %s.length() > 1 { %s.remove(at: 0) }" v v
      | 2 -> Printf.sprintf "for x in 0..<%s { %s.append(%s) }" (pick t [| "2"; "40" |]) v (value e)
      | _ -> Printf.sprintf "%s.append(%s)" v (value e)
    in
    let first = change () in
    let kept = fresh t ty in
    [ Printf.sprintf "var %s: %s = %s" v (written ty) start; first ]
    @ [ Printf.sprintf "let %s = %s" kept v; change (); change (); show v; show kept ]
  else
    let k = pick t [| int; string |] in
    let ty = Con ("Map", [ k; e ]) in
    let start = expr t 2 ty in
    let v = fresh t ty in
    let change () =
      if chance t 70 then Printf.sprintf "%s[%s] = %s" v (value k) (value e)
      else Printf.sprintf "%s.remove(%s)" v (value k)
    in
    let first = change () in
    let kept = fresh t ty in
    [ Printf.sprintf "var %s: %s = %s" v (written ty) start; first ]
    @ [ Printf.sprintf "let %s = %s" kept v; change (); change (); show v; show kept ]

let statement t =
  if chance t 25 then changed t
  else
    let ty = some_type t 2 in
    let value = expr t 3 ty in
    let v = fresh t ty in
    [ Printf.sprintf "let %s: %s = %s" v (written ty) value; Printf.sprintf "print(\"#{%s}\")" v ]

(** A program that calls [fns], as [r] chooses. *)
let program r fns =
  let t = { r; fns; vars = []; next = 0 } in
  let count = 3 + Random.State.int r 6 in
  String.concat "\n" (List.concat (List.init count (fun _ -> statement t))) ^ "\n"
