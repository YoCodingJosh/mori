(* Nir, the native backend's IR: Core made first-order, in A-normal form, with every
   variable bound once, and with reference counting made explicit (D0094).

   It follows Lean's λRC, which Perceus builds on. Every operand is a variable, and
   control flow is a tree of [If]s, [Switch]es and jumps to join points, each ending in
   [Return], [Jump] or [Panic]. A Core `var` becomes a fresh variable at each assignment,
   carried into a join point as one of its parameters, so a loop is a join point that
   jumps to itself. Closures are lifted to top-level functions, and a local recursive
   function takes the values it would have captured as extra parameters, so no closure
   ever refers to itself and no reference cycle can form.

   Lowering makes Nir without [Inc] or [Dec]; Rep decides how each variable holds its value,
   Rc inserts the counts, and Emit writes C. *)

type var = { id : int; name : string }
(** [name] is the Core variable's, kept so the C reads like the source. *)

type lit =
  | Int of int64
  | Sized of Mori_core.Ir.sized * int64
  | Float of float
  | Decimal of string  (** as written, places and underscores included: [12_000.50] *)
  | Big of string  (** a BigInt's decimal digits *)
  | Duration of int64  (** nanoseconds *)
  | Bool of bool
  | Unit
  | String of string
  | Binary of { spec : string; pattern : bool }
      (** the static layout of a binary literal or pattern (D0030) *)
  | Regex of { pattern : string; flags : string }
      (** a regex literal, which C holds as the program Regex_prog compiles it to *)

(** What a block of values is. *)
type shape =
  | Con of int  (** a constructor, by its tag *)
  | Record of int list
      (** a record; the fields at these positions hold a `Float`'s double in place of a value
          (D0127) *)
  | Tuple

(* A record's header has a bit for each field that may hold a double. *)
let max_double_fields = 16

(** Whether a record's field at [index], declared `Float` if [float], holds a double. *)
let holds_double ~float index = float && index < max_double_fields

(** Where a block keeps a value: a list's element at an index, or a field. *)
type place = Element of var | Field of int

type expr =
  | Lit of lit
  | Make of { shape : shape; args : var list }  (** consumes [args] *)
  | Proj of { target : var; index : int; double : bool; borrow : bool }
      (** borrows [target], and gives its own reference to the field unless [borrow], when the field
          is only looked at while [target] is still held (Borrow); [double] says the field holds a
          double *)
  | Update of { target : var; index : int; double : bool; value : var }  (** consumes both *)
  | Call of { fn : int; args : var list; site : string option }
      (** a known function, by its index; consumes [args]. A closure wrapper forwards a call without
          adding a site of its own. *)
  | Apply of { closure : var; args : var list; site : string }
      (** borrows [closure]; consumes [args] *)
  | Closure of { fn : int; captured : var list }  (** consumes [captured] *)
  | Fn_value of int  (** a top-level function as a value: a static closure *)
  | Prim of { prim : Prim_table.entry; args : var list; site : string option }
  | Global of int  (** a constant's value, computed when first read; gives its own reference *)
  | Captured of int
      (** the current closure's captured value: borrowed, valid until the function returns *)
  | Vacate of { container : var; at : place; held : var }
      (** consumes [container] and gives it back, without its reference to [held], read from [at],
          when the container is the program's alone and only the two of them hold [held]. What it
          holds at [at] is then nothing until it is stored to (Vacate) *)
  | Reset of { target : var; read : (int * var) list }
      (** consumes [target], a block whose fields [read] names were just read into variables without
          a count. If nothing else holds it, drops its other fields and gives its memory as a token
          for [Reuse]; else lets it go, counts each [read] variable, and gives an empty token
          (Reuse) *)
  | Reuse of { token : var; shape : shape; args : var list }
      (** [Make], in the token's memory when the token holds memory enough; consumes both *)

type test = Tag of int | Lit of lit

type body =
  | Let of var * expr * body
  | Join of { label : int; params : var list; handler : body; body : body }
      (** runs [body]; a [Jump] to [label], from [body] or from [handler] itself, runs [handler]
          with [params] bound to its arguments *)
  | Jump of { label : int; args : var list }
      (** label 0 starts the current function again with [args] as its parameters: a self tail call
          (D0020) *)
  | If of { cond : var; then_ : body; else_ : body }
  | Switch of { scrutinee : var; cases : (test * body) list; default : body option }
  | Return of var
  | Panic of { message : var; site : string }
  | Inc of var * body
  | Dec of var * body

(** What Core's types say about a variable's values, where Lower knows them: an `Int`, another sized
    integer, a `Float`, a value that is never a block (a `Bool` or `()`), a `String`, a list, or a
    value of a type made of others (a record, a variant type, a tuple or a function). [S_other] is
    any type the backend is not told more of, such as a type parameter, and so perhaps a `Float`. *)
type static =
  | S_int
  | S_sized of Mori_core.Ir.sized
  | S_float
  | S_immediate
  | S_string
  | S_list of static
  | S_compound
  | S_other

(** Whether a list of such values may be raw: hold its `Float`s' doubles (D0126) or its sized
    integers' bits (D0131) in place of values. *)
let maybe_raw = function
  | S_float | S_sized _ | S_other -> true
  | S_int | S_immediate | S_string | S_list _ | S_compound -> false

(** How a variable holds its value (Rep, D0095): as a Mori value, counted when it is a block; as a
    plain 64-bit integer, for a value known to be an `Int`, or a sized integer (D0130); as a plain
    double, for a `Float` (D0123); or as a Mori value that is never a block, which needs no
    counting. A constructor's value, a record or a tuple that nothing needs as a block is held as
    its fields, in a C struct, with no block made for them (D0135). *)
type rep =
  | Boxed
  | Int
  | Sized of Mori_core.Ir.sized
  | Float
  | Immediate
  | Fields of form list
      (** the forms the value may take, a constructor's by their tags; a record or a tuple has one
      *)

and form = { shape : shape; held : rep list  (** how each field is held; never as fields itself *) }

(** Whether a variable held as [r] counts references: a block's, or those of the fields it holds in
    place of one. *)
let rec counted = function
  | Boxed -> true
  | Int | Sized _ | Float | Immediate -> false
  | Fields forms -> List.exists (fun f -> List.exists counted f.held) forms

(** The one of [forms] that a value has where its constructor is known to be [tag], or where it is
    not known but only one is possible. *)
let form_of forms ~tag =
  match (tag, forms) with
  | Some t, _ -> List.find_opt (fun f -> f.shape = Con t) forms
  | None, [ f ] -> Some f
  | None, ([] | _ :: _ :: _) -> None

type fn = {
  index : int;
  name : string;  (** for the C function's name *)
  self : var option;  (** a lifted closure's own value, which [Captured] reads from *)
  params : var list;  (** owned, unless [borrowed] says otherwise *)
  body : body;
  returns : rep;  (** how it gives its result: [Boxed] until Rep decides *)
  borrowed : bool list;
      (** for each parameter, whether the function only borrows it, so its caller keeps its
          reference (Params); empty until Params decides, which means none is *)
}

type global = { gindex : int; gname : string; init : int  (** the function computing it *) }

module Ints = Map.Make (Int)

type program = {
  fns : fn list;  (** by [index] *)
  globals : global list;
  entry : int;  (** the function that runs the program *)
  runs_main : bool;  (** whether the entry calls a module's [main] on the runtime's behalf *)
  statics : static Ints.t;  (** what Core's types say, by variable; [S_other] when absent *)
  reps : rep Ints.t;  (** each variable's rep, from Rep; [Boxed] when absent *)
  next_var : int;  (** more than any variable's id, so a pass can make new ones *)
  externs : Mori_core.Ir.extern_fn list;
      (** the C functions the program calls, each through a wrapper Emit writes (D0054) *)
  pointer_fns : Mori_core.Ir.pointer_fn list;
      (** the pointer functions the program calls, each a C function Emit writes (D0118) *)
}

(** What is known of the elements of the list [xs]. *)
let element_static statics (xs : var) =
  match Ints.find_opt xs.id statics with
  | Some (S_list s) -> s
  | Some (S_int | S_sized _ | S_float | S_immediate | S_string | S_compound | S_other) | None ->
      S_other

(** The C function that calls C function [x] on Mori values: it converts each argument to its C type
    and the result back. The program calls it as a primitive. *)
let c_wrapper (x : Mori_core.Ir.extern_fn) = Printf.sprintf "mori_c%d_%s" x.ext.gid x.c_name

(** The C function that is pointer function [f], which the program calls as a primitive. A global no
    definition names has a negative id. *)
let pointer_fn_name (f : Mori_core.Ir.pointer_fn) =
  let gid = f.pointer_fn.gid in
  if gid < 0 then Printf.sprintf "mori_ptr_n%d" (-gid) else Printf.sprintf "mori_ptr%d" gid

(** What a switch on a value that has one of [shapes] can reach: the cases for those constructors,
    and the default when one of them has no case. *)
let reachable ~shapes cases default =
  let has shape (t, _) = match t with Tag n -> shape = Con n | Lit _ -> false in
  ( List.filter (fun case -> List.exists (fun shape -> has shape case) shapes) cases,
    if List.for_all (fun shape -> List.exists (has shape) cases) shapes then None else default )

let rep_of reps (v : var) = Option.value ~default:Boxed (Ints.find_opt v.id reps)

let held_as_fields reps v =
  match rep_of reps v with Fields _ -> true | Boxed | Int | Sized _ | Float | Immediate -> false

(** Whether [f] borrows its parameter at position [i]. *)
let borrows_param (f : fn) i = Option.value ~default:false (List.nth_opt f.borrowed i)

(** For [p]'s functions, whether function [fn] borrows its parameter at position [i]. *)
let borrows (p : program) =
  let table = Hashtbl.create 64 in
  List.iter (fun (f : fn) -> Hashtbl.replace table f.index f) p.fns;
  fun fn i -> match Hashtbl.find_opt table fn with Some f -> borrows_param f i | None -> false

(** {1 Variables} *)

module Vars = Set.Make (Int)

(** The variables [e] uses, each as often as it appears. *)
let expr_vars (e : expr) =
  match e with
  | Lit _ -> []
  | Make { args; _ } | Call { args; _ } | Prim { args; _ } -> args
  | Vacate { container; at = Element i; held } -> [ container; i; held ]
  | Vacate { container; at = Field _; held } -> [ container; held ]
  | Reset { target; read } -> target :: List.map snd read
  | Reuse { token; args; _ } -> token :: args
  | Proj { target; _ } -> [ target ]
  | Update { target; value; _ } -> [ target; value ]
  | Apply { closure; args; _ } -> closure :: args
  | Closure { captured; _ } -> captured
  | Fn_value _ | Global _ | Captured _ -> []

(** [e] with its variables renamed by [v], before anything counts references. *)
let rename_expr v (e : expr) : expr =
  let vs = List.map v in
  match e with
  | Lit _ | Fn_value _ | Global _ | Captured _ -> e
  | Make m -> Make { m with args = vs m.args }
  | Proj p -> Proj { p with target = v p.target }
  | Update u -> Update { u with target = v u.target; value = v u.value }
  | Call c -> Call { c with args = vs c.args }
  | Apply a -> Apply { a with closure = v a.closure; args = vs a.args }
  | Closure c -> Closure { c with captured = vs c.captured }
  | Prim p -> Prim { p with args = vs p.args }
  | Vacate _ | Reset _ | Reuse _ ->
      Mori_diag.Ice.fail "Nir.rename_expr: reuse comes after the passes that rename"

(** {1 Printing}

    For `mori dump native` and its golden tests. *)

let var_name (v : var) = Printf.sprintf "%s/%d" v.name v.id
let vars vs = String.concat " " (List.map var_name vs)

let sized_text : Mori_core.Ir.sized -> string = function
  | I8 -> "int8"
  | I16 -> "int16"
  | I32 -> "int32"
  | U8 -> "uint8"
  | U16 -> "uint16"
  | U32 -> "uint32"
  | U64 -> "uint64"

let lit_text (l : lit) =
  match l with
  | Int n -> Int64.to_string n
  | Sized (_, n) -> Int64.to_string n
  | Float f -> Printf.sprintf "%h" f
  | Decimal d -> d ^ "d"
  | Big b -> b ^ "n"
  | Duration ns -> Int64.to_string ns ^ "ns"
  | Bool b -> string_of_bool b
  | Unit -> "()"
  | String s -> Printf.sprintf "%S" s
  | Binary { spec; pattern = _ } -> "<<" ^ spec ^ ">>"
  | Regex { pattern; flags } -> "/" ^ pattern ^ "/" ^ flags

let shape_text = function
  | Con tag -> Printf.sprintf "con#%d" tag
  | Record _ -> "record"
  | Tuple -> "tuple"

(* A form in parentheses: its head, then each argument after a space. *)
let form head args = "(" ^ String.concat " " (head :: List.map var_name args) ^ ")"

let expr_text (e : expr) =
  match e with
  | Lit l -> lit_text l
  | Make { shape; args } -> form (shape_text shape) args
  | Vacate { container; at = Element i; held } -> form "vacate" [ container; i; held ]
  | Vacate { container; at = Field i; held } ->
      Printf.sprintf "(vacate %s.%d %s)" (var_name container) i (var_name held)
  | Reset { target; read } -> form "reset" (target :: List.map snd read)
  | Reuse { token; shape; args } -> form ("reuse " ^ var_name token ^ " " ^ shape_text shape) args
  | Proj { target; index; double = _; borrow } ->
      Printf.sprintf "%s%s.%d" (if borrow then "borrow " else "") (var_name target) index
  | Update { target; index; double = _; value } ->
      Printf.sprintf "(update %s.%d %s)" (var_name target) index (var_name value)
  | Call { fn; args; _ } -> form (Printf.sprintf "call f%d" fn) args
  | Apply { closure; args; _ } -> form "apply" (closure :: args)
  | Closure { fn; captured } -> form (Printf.sprintf "closure f%d" fn) captured
  | Fn_value fn -> Printf.sprintf "(fn f%d)" fn
  | Prim { prim; args; site = _ } -> form ("%" ^ prim.name) args
  | Global g -> Printf.sprintf "(global g%d)" g
  | Captured i -> Printf.sprintf "(captured %d)" i

let test_text (t : test) = match t with Tag t -> Printf.sprintf "#%d" t | Lit l -> lit_text l

(* A rep's name, or [None] for [Boxed], which goes without saying. *)
let rec rep_text = function
  | Boxed -> None
  | Int -> Some "int"
  | Sized s -> Some (sized_text s)
  | Float -> Some "float"
  | Immediate -> Some "imm"
  | Fields forms ->
      let held r = Option.value ~default:"value" (rep_text r) in
      let form f = "(" ^ String.concat " " (shape_text f.shape :: List.map held f.held) ^ ")" in
      Some (String.concat "|" (List.map form forms))

(* A variable where it is bound, with its rep. *)
let binder reps v =
  match rep_text (rep_of reps v) with None -> var_name v | Some r -> var_name v ^ ":" ^ r

let binders reps vs = String.concat " " (List.map (binder reps) vs)

let rec body_text reps indent b =
  let body_text = body_text reps in
  let pad = String.make indent ' ' in
  let line fmt = Printf.ksprintf (fun s -> pad ^ s ^ "\n") fmt in
  match b with
  | Let (x, e, rest) -> line "let %s = %s" (binder reps x) (expr_text e) ^ body_text indent rest
  | Join { label; params; handler; body } ->
      body_text indent body
      ^ line "join L%d(%s):" label (binders reps params)
      ^ body_text (indent + 2) handler
  | Jump { label; args } -> line "jump L%d(%s)" label (vars args)
  | If { cond; then_; else_ } ->
      line "if %s:" (var_name cond)
      ^ body_text (indent + 2) then_
      ^ line "else:"
      ^ body_text (indent + 2) else_
  | Switch { scrutinee; cases; default } -> (
      line "switch %s:" (var_name scrutinee)
      ^ String.concat ""
          (List.map
             (fun (t, body) -> line "case %s:" (test_text t) ^ body_text (indent + 2) body)
             cases)
      ^ match default with Some d -> line "default:" ^ body_text (indent + 2) d | None -> "")
  | Return x -> line "return %s" (var_name x)
  | Panic { message; site = _ } -> line "panic %s" (var_name message)
  | Inc (x, rest) -> line "inc %s" (var_name x) ^ body_text indent rest
  | Dec (x, rest) -> line "dec %s" (var_name x) ^ body_text indent rest

(* A borrowed parameter is marked `&`. *)
let fn_text reps f =
  let self = match f.self with Some s -> Printf.sprintf "[%s] " (var_name s) | None -> "" in
  let returns = match rep_text f.returns with None -> "" | Some r -> " -> " ^ r in
  let params =
    String.concat " "
      (List.mapi (fun i v -> (if borrows_param f i then "&" else "") ^ binder reps v) f.params)
  in
  Printf.sprintf "f%d %s(%s%s)%s:\n%s" f.index f.name self params returns (body_text reps 2 f.body)

let program_text p =
  String.concat "\n"
    (List.map (fn_text p.reps) p.fns
    @ List.map (fun g -> Printf.sprintf "g%d %s = f%d\n" g.gindex g.gname g.init) p.globals)
