(* Nir to C. A function becomes a C function whose variables are declared at its top; a
   join point becomes a label after the code that jumps to it, and a jump assigns the
   label's parameters, through temporaries since an argument may be another parameter,
   then jumps with `goto`. Label 0 is the function's start, for a self tail call.

   Literals are static blocks, whose count of 0 means they are never counted or freed
   (mori.h). Every crash site is a static string, so a crash says where it happened.

   A variable Rep made an `Int` is an int64_t, and the arithmetic, comparisons and list reads
   on it are the runtime's unboxed ones. Where it meets a Mori value it is tagged, or the Mori
   value is untagged: at a call, a jump, a return, a block's field or a primitive's argument.
   A `Float` is a double in the same way (D0123), and becomes a block of its own where a Mori
   value must hold it. A value that Rep holds as its fields is a C struct (Loose, D0135).

   A loop Bounds has a plan for is written twice (D0097). Its label tests the plan's
   precondition, marked likely, and goes on to the fast copy, `L<n>f`, when it holds, or to
   the general copy, `L<n>s`, which is the loop as it would be without a plan. The fast copy
   skips checks the plan covers, keeping bounds checks on arbitrary indices.
   A write that leaves its list holding a block goes
   on to the same point of the general copy, `A<x>` after the let of [x], and the loop finishes
   there; that exit comes after the write, as gcc keeps a loop's values in registers only
   when nothing between a read and the next write can leave the loop for code that goes on. *)

open Mori_diag

type ctx = {
  out : Buffer.t;  (** the functions' definitions *)
  statics : Buffer.t;  (** literals, sites and globals *)
  mutable next_static : int;
  sites : (string, string) Hashtbl.t;  (** each crash site's C name *)
  runtime_entry : int option;  (** the runtime's call of a module's main, omitted from traces *)
  fns : (int, Nir.fn) Hashtbl.t;
  values : (int, unit) Hashtbl.t;  (** the functions used as values *)
  globals : (int, Nir.global) Hashtbl.t;
  reps : Nir.rep Nir.Ints.t;  (** from Rep *)
  statics_of : Nir.static Nir.Ints.t;  (** what Core's types say, from Lower *)
  block_lits : (int, Nir.lit) Hashtbl.t;
      (** the plain numbers bound to a literal whose Mori value is a static block, rather than a new
          one *)
  tokens : (int, unit) Hashtbl.t;  (** the variables holding a reset block's memory (Reuse) *)
  plans : (int, Bounds.plan) Hashtbl.t;  (** the current function's loops written twice, by label *)
  loose : Loose.t;  (** the structs of values held as their fields *)
  tags : (int, int) Hashtbl.t;
      (** which constructor each of those has, where a switch around the current code says so *)
  can_speculate_floats : bool;  (** foreign code can observe FP exception flags or enable traps *)
  mutable searches : Float_search.finding list;
      (** each loop that calls something like a search, latest first *)
  mutable local_json : int option;  (** the decode whose result can use this frame *)
  mutable local_text : int option;  (** the string whose text can use this frame *)
}

(* Which copy of a loop is being written, if any. *)
type copy = Plain | General of Bounds.plan | Fast of Bounds.plan

let label_name copy label =
  match copy with
  | General p when label = p.label -> Printf.sprintf "L%ds" label
  | Fast p when List.mem label p.labels -> Printf.sprintf "L%df" label
  | Plain | General _ | Fast _ -> Printf.sprintf "L%d" label

let pr ctx fmt = Printf.bprintf ctx.out fmt

let static ctx prefix =
  let n = ctx.next_static in
  ctx.next_static <- n + 1;
  Printf.sprintf "%s%d" prefix n

(* A C identifier made of [name]'s letters, digits and underscores, so the C reads like the
   source. *)
let ident name =
  let b = Buffer.create (String.length name) in
  String.iter
    (fun c ->
      match c with
      | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' -> Buffer.add_char b c
      | _ -> Buffer.add_char b '_')
    name;
  let s = Buffer.contents b in
  if String.length s > 32 then String.sub s 0 32 else s

let var (v : Nir.var) = Printf.sprintf "v%d_%s" v.id (ident v.name)
let fn_name (f : Nir.fn) = Printf.sprintf "f%d_%s" f.index (ident f.name)
let find_fn ctx index = Hashtbl.find ctx.fns index

(* [s] as a C string literal. Each byte that is not plain printable ASCII is a three-digit
   octal escape, which no following digit can extend. *)
let c_string = Mori_core.C_abi.c_string
let int64 n = Printf.sprintf "(int64_t)UINT64_C(0x%Lx)" n

(* An unboxed Int constant, in decimal where C reads it as one. *)
let int64_decimal n =
  if n = Int64.min_int then "INT64_MIN"
  else if Int64.abs n < 0x7fffffffL then Int64.to_string n
  else Printf.sprintf "INT64_C(%Ld)" n

let site ctx = function
  | None -> "NULL"
  | Some text -> (
      match Hashtbl.find_opt ctx.sites text with
      | Some name -> name
      | None ->
          let name = static ctx "site" in
          Printf.bprintf ctx.statics "static const char %s[] = %s;\n" name (c_string text);
          Hashtbl.replace ctx.sites text name;
          name)

let small_min = Int64.neg (Int64.shift_left 1L 62)
let small_max = Int64.sub (Int64.shift_left 1L 62) 1L

type number = Number.t = Whole | Whole_sized of Mori_core.Ir.sized | Double

let which = Number.which

(* A Decimal literal's units and places, as Decimal.of_string reads it: [12_000.50] is
   1200050 with 2 places. *)
let decimal_parts text =
  let text = String.concat "" (String.split_on_char '_' text) in
  match String.index_opt text '.' with
  | Some i ->
      let frac = String.sub text (i + 1) (String.length text - i - 1) in
      (Z.of_string (String.sub text 0 i ^ frac), String.length frac)
  | None -> (Z.of_string text, 0)

(* A static BigInt or Decimal (mori_big): its sign, and its magnitude in 32-bit limbs, least
   significant first. *)
let big_block block kind (n : Z.t) places =
  let rec limbs m =
    if Z.equal m Z.zero then [] else Z.to_string (Z.extract m 0 32) :: limbs (Z.shift_right m 32)
  in
  let ls = limbs (Z.abs n) in
  block (fun name ->
      Printf.sprintf
        "static struct { mori_block h; int32_t places, negative; uint32_t limbs[%d]; } %s = {{0, \
         %s, 0, 0, %d, %d}, %d, %d, {%s}};"
        (max 1 (List.length ls))
        name kind (List.length ls) (List.length ls) places
        (if Z.sign n < 0 then 1 else 0)
        (match ls with [] -> "0" | _ -> String.concat ", " (List.map (fun l -> l ^ "u") ls)))

(* Binary layouts (rt_bytes.c). Replace the segment index in bytes(@i) with its
   index in the result tuple. Only bindings then need to be kept while matching. *)
let binary_block block spec pattern =
  let open Mori_core.Binary_spec in
  let parts = segments spec in
  let bound = Array.make (List.length parts) (-1) and count = ref 0 in
  let segment i text =
    let k, action = if pattern then split text else (text, `Put) in
    let action, arg =
      match action with
      | `Put -> ("B_PUT", 0L)
      | `Skip -> ("B_SKIP", 0L)
      | `Equal n -> ("B_EQUAL", integer n)
      | `Bind ->
          bound.(i) <- !count;
          incr count;
          ("B_BIND", 0L)
    in
    let tag, width, signed, be, arg =
      match kind k with
      | Integer k -> ("B_INT", k.bits / 8, k.signed, k.big_endian, arg)
      | Rest -> ("B_REST", 0, false, false, 0L)
      | Count n -> ("B_COUNT", 0, false, false, n)
      | Count_of j ->
          if j >= i || bound.(j) < 0 then
            Ice.fail "Emit.binary_block: segment %d cannot supply a byte count" j;
          ("B_BOUND", 0, false, false, Int64.of_int bound.(j))
    in
    Printf.sprintf "{%s, %s, %d, %b, %b, UINT64_C(0x%Lx)}" tag action width signed be arg
  in
  let data = match List.mapi segment parts with [] -> "{0}" | xs -> String.concat ", " xs in
  block (fun name ->
      Printf.sprintf
        "static const mori_segment %s_parts[] = {%s};\n\
         static mori_layout %s = {{0, MK_LAYOUT, 0, 0, %d, 0}, %s_parts, %d};"
        name data name (List.length parts) name !count)

(* A regex literal's program (rt_regex.c), as the static arrays it points to and the
   mori_regex itself. *)
let regex_block block pattern flags =
  let module Regex_prog = Mori_core.Regex_prog in
  let p = Regex_prog.compile pattern flags in
  let check : Regex_prog.assertion -> string = function
    | Bol -> "R_BOL"
    | Eol -> "R_EOL"
    | Bos -> "R_BOS"
    | Leol -> "R_LEOL"
    | Bow -> "R_BOW"
    | Eow -> "R_EOW"
    | Not_bound -> "R_NOT_BOUND"
  in
  let inst : Regex_prog.inst -> string = function
    | Byte c -> Printf.sprintf "{R_BYTE, %d, 0}" c
    | Set_at i -> Printf.sprintf "{R_SET, %d, 0}" i
    | Split (x, y) -> Printf.sprintf "{R_SPLIT, %d, %d}" x y
    | Jump x -> Printf.sprintf "{R_JUMP, %d, 0}" x
    | Save n -> Printf.sprintf "{R_SAVE, %d, 0}" n
    | Check a -> Printf.sprintf "{R_CHECK, %s, 0}" (check a)
    | Loop { greedy; id; exit } ->
        Printf.sprintf "{%s, %d, %d}" (if greedy then "R_LOOP" else "R_LOOP_LAZY") id exit
    | Loop_end { id; start } -> Printf.sprintf "{R_LOOP_END, %d, %d}" id start
    | Match -> "{R_MATCH, 0, 0}"
  in
  let set s =
    "{"
    ^ String.concat ", " (List.init 32 (fun i -> string_of_int (Char.code (Bytes.get s i))))
    ^ "}"
  in
  let a, b, first_set =
    match p.first with
    | Anywhere -> (-1, -1, "NULL")
    | First_byte c -> (Char.code c, -1, "NULL")
    | First_pair (a, b) -> (Char.code a, Char.code b, "NULL")
    | First_set s -> (-1, -1, c_string s)
  in
  (* C has no empty arrays: an unused element stands in. *)
  let array = function [] -> "{0}" | xs -> "{" ^ String.concat ", " xs ^ "}" in
  block (fun name ->
      Printf.sprintf
        "static const mori_rinst %s_code[] = %s;\n\
         static const uint8_t %s_sets[][32] = %s;\n\
         static const char *const %s_names[] = %s;\n\
         static mori_regex %s = {{0, MK_REGEX, 0, 0, 0, 0}, %s_code, %s_sets, %s_names, %s, %d, \
         %d, %d, %d, %d, %d, %s};"
        name
        (array (Array.to_list (Array.map inst p.code)))
        name
        (array (Array.to_list (Array.map set p.sets)))
        name
        (array (List.map c_string p.names))
        name name name name (c_string p.source) (String.length p.source) (Array.length p.code)
        p.groups p.loops a b first_set)

(* A Float as a C constant. *)
let double f =
  if Float.is_nan f then "NAN"
  else if Float.is_finite f then Printf.sprintf "%h" f
  else if f > 0.0 then "INFINITY"
  else "-INFINITY"

(* A literal's value as a C expression, defining a static block for it when it needs one. *)
let lit ctx (l : Nir.lit) =
  let block decl =
    let name = static ctx "lit" in
    Printf.bprintf ctx.statics "%s\n" (decl name);
    Printf.sprintf "MORI_VALUE(&%s)" name
  in
  match l with
  | Unit -> "MORI_UNIT"
  | Bool b -> if b then "MORI_TRUE" else "MORI_FALSE"
  | Int n when n >= small_min && n <= small_max -> Printf.sprintf "mori_small(%s)" (int64 n)
  | Int n ->
      block (fun name ->
          Printf.sprintf "static mori_int64 %s = {{0, MK_WIDE, 0, 0, 0, 0}, %s};" name (int64 n))
  | Sized (s, n) ->
      block (fun name ->
          Printf.sprintf "static mori_int64 %s = {{0, MK_SIZED, %s, 0, 0, 0}, %s};" name (which s)
            (int64 n))
  | Float f ->
      block (fun name ->
          Printf.sprintf "static mori_float %s = {{0, MK_FLOAT, 0, 0, 0, 0}, %s};" name (double f))
  | String s ->
      block (fun name ->
          Printf.sprintf
            "static struct { mori_block h; size_t len; char data[%d]; } %s = {{0, MK_STRING, 0, 0, \
             0, 0}, %d, %s};"
            (String.length s + 1)
            name (String.length s) (c_string s))
  | Decimal text ->
      let units, places = decimal_parts text in
      big_block block "MK_DECIMAL" units places
  | Big digits -> big_block block "MK_BIG" (Z.of_string digits) 0
  | Duration ns ->
      block (fun name ->
          Printf.sprintf "static mori_int64 %s = {{0, MK_DURATION, 0, 0, 0, 0}, %s};" name
            (int64 ns))
  | Binary { spec; pattern } -> binary_block block spec pattern
  | Regex { pattern; flags } -> regex_block block pattern flags

(** {1 Reps} *)

let rep ctx v = Nir.rep_of ctx.reps v

let ctype ctx : Nir.rep -> string = function
  | Int | Sized _ -> "int64_t"
  | Float -> "double"
  | Boxed | Immediate -> "mv"
  | Fields forms -> Loose.ctype ctx.loose forms

let is_int ctx v =
  match rep ctx v with Nir.Int -> true | Boxed | Sized _ | Float | Immediate | Fields _ -> false

let is_float ctx v =
  match rep ctx v with Nir.Float -> true | Boxed | Int | Sized _ | Immediate | Fields _ -> false

(* The forms [v] is held as the fields of, if it is held so. *)
let forms ctx v =
  match rep ctx v with
  | Nir.Fields forms -> Some forms
  | Boxed | Int | Sized _ | Float | Immediate -> None

(* The form of [v], one of [forms]: the only one, or the one of the constructor that a switch
   around this code found it to have. *)
let form_here ctx (v : Nir.var) forms = Nir.form_of forms ~tag:(Hashtbl.find_opt ctx.tags v.id)

let form_at ctx (v : Nir.var) forms =
  match form_here ctx v forms with
  | Some f -> f
  | None -> Ice.fail "Emit: a field of `%s`, whose constructor is not known" (var v)

(* Whether [v] is a plain C number, so that a Mori value of it is one of its own. *)
let is_plain ctx v = Option.is_some (Number.of_rep (rep ctx v))

(* Where only a Mori value will do, which Rep makes sure is one. *)
let not_a_value v = Ice.fail "Emit: `%s` is held as its fields where a block is needed" (var v)

(* [v] as a Mori value. A plain number becomes one afresh, so whoever takes it owns it. *)
let boxed ctx (v : Nir.var) =
  if Option.is_some (forms ctx v) then not_a_value v;
  match (Number.of_rep (rep ctx v), Hashtbl.find_opt ctx.block_lits v.id) with
  | Some _, Some l -> lit ctx l
  | Some n, None -> Number.box n (var v)
  | None, _ -> var v

(* [v] as the plain number [n], read without taking its reference. *)
let as_number ctx n v = if is_plain ctx v then var v else Number.unbox n (var v)
let as_int ctx v = as_number ctx Whole v
let as_float ctx v = as_number ctx Double v

(* Where one type's number meets another's, which no two values of one type do. *)
let mixed v = Ice.fail "Emit: `%s` is one kind of number in one place and another elsewhere" (var v)

(* The C expression [s], a Mori value given up, as [r] holds it. *)
let given ctx (r : Nir.rep) s =
  match r with
  | Fields forms -> Loose.of_block ctx.loose forms s
  | Int | Sized _ | Float | Boxed | Immediate -> (
      match Number.of_rep r with Some n -> Number.unbox_owned n s | None -> s)

(* [v] handed over where [r] is expected: a Mori value made plain gives up its reference. *)
let passed ctx (r : Nir.rep) v =
  match (r, forms ctx v) with
  | Fields to_, Some from -> Loose.widened ctx.loose ~from to_ (var v)
  | Fields to_, None -> Loose.of_block ctx.loose to_ (boxed ctx v)
  | (Boxed | Immediate), Some from -> Loose.block ctx.loose from (var v)
  | (Int | Sized _ | Float), Some _ -> mixed v
  | (Int | Sized _ | Float | Boxed | Immediate), None -> (
      match (Number.of_rep r, Number.of_rep (rep ctx v)) with
      | Some n, Some m -> if n = m then var v else mixed v
      | Some n, None -> Number.unbox_owned n (var v)
      | None, _ -> boxed ctx v)

(* What an expression gives, before its variable holds it. *)
type value =
  | Number of Number.t * string  (** an int64_t or a double *)
  | Loose of Nir.form list * string  (** a struct of fields, with their references *)
  | Owned of string  (** a Mori value with a reference of its own *)
  | Borrowed of string  (** a Mori value something else keeps alive *)
  | Option of string
      (** what is in an Option, a Mori value with a reference of its own, or MORI_NOTHING *)

let i64 s = Number (Whole, s)
let f64 s = Number (Double, s)
let boolean s = Owned (Printf.sprintf "MORI_BOOL(%s)" s)

(* What a call of a function that returns [r] gives. *)
let returned (r : Nir.rep) call =
  match r with
  | Fields forms -> Loose (forms, call)
  | Int | Sized _ | Float | Boxed | Immediate -> (
      match Number.of_rep r with Some n -> Number (n, call) | None -> Owned call)

(* [v] as a Mori value with a reference of its own. *)
let owned ctx = function
  | Number (n, s) -> Number.box n s
  | Loose (forms, s) -> Loose.block ctx.loose forms s
  | Owned s -> s
  | Borrowed s -> Printf.sprintf "mori_shared(%s)" s
  | Option s -> Printf.sprintf "mori_option(%s)" s

(* An Option of [forms]: the C expression [inside] of a form that holds [r], where [test] holds. *)
let option ctx forms ~test ~inside =
  let make tag given =
    match Nir.form_of forms ~tag:(Some tag) with
    | Some f -> Loose.make ctx.loose forms f (List.map given f.held)
    | None -> Ice.fail "Emit.option: an Option without both of its forms"
  in
  let none _ = Ice.fail "Emit.option: a `None` that holds something" in
  Printf.sprintf "%s ? %s : %s" test (make 0 inside) (make 1 none)

(* [v] as the C expression for [x], or a part of it, held as [r]. *)
let converted ctx x (r : Nir.rep) v =
  match (r, v) with
  | Fields to_, Loose (from, s) -> Loose.widened ctx.loose ~from to_ s
  | Fields to_, Option s ->
      Printf.sprintf "({ mv o = %s; %s; })" s
        (option ctx to_ ~test:"o != MORI_NOTHING" ~inside:(fun r -> given ctx r "o"))
  | Fields to_, (Number _ | Owned _ | Borrowed _) -> Loose.of_block ctx.loose to_ (owned ctx v)
  | ((Int | Sized _ | Float | Boxed | Immediate) as r), _ -> (
      match (Number.of_rep r, v) with
      | Some n, Number (m, s) -> if n = m then s else mixed x
      | Some n, Owned s -> Number.unbox_owned n s
      | Some n, Borrowed s -> Number.unbox n s
      | Some _, (Loose _ | Option _) -> mixed x
      | None, (Number _ | Loose _ | Option _) -> owned ctx v
      | None, (Owned s | Borrowed s) -> s)

let assign ctx x v = pr ctx "  %s = %s;\n" (var x) (converted ctx x (rep ctx x) v)

(* A function's C parameter list: a closure's own value first. *)
let params ctx (f : Nir.fn) =
  let self = Option.to_list (Option.map (fun s -> "mv " ^ var s) f.self) in
  let own = List.map (fun v -> ctype ctx (rep ctx v) ^ " " ^ var v) f.params in
  match self @ own with [] -> "void" | all -> String.concat ", " all

let signature ctx (f : Nir.fn) =
  Printf.sprintf "static %s %s(%s)" (ctype ctx f.returns) (fn_name f) (params ctx f)

(* The static closure for a top-level function used as a value, and its code, which passes
   the arguments on: a closure is called with Mori values, and gives one. *)
let fn_value ctx index =
  let f = find_fn ctx index in
  let name = Printf.sprintf "closure%d" index in
  if not (Hashtbl.mem ctx.values index) then begin
    Hashtbl.replace ctx.values index ();
    let ps = List.mapi (fun i _ -> Printf.sprintf "mv a%d" i) f.params in
    let pass = List.mapi (fun i p -> given ctx (rep ctx p) (Printf.sprintf "a%d" i)) f.params in
    let call = Printf.sprintf "%s(%s)" (fn_name f) (String.concat ", " pass) in
    let result = owned ctx (returned f.returns call) in
    (* `apply` gives the closure its arguments; the function keeps none it only borrows. *)
    let drops =
      String.concat ""
        (List.mapi
           (fun i _ -> if Nir.borrows_param f i then Printf.sprintf " mori_drop(a%d);" i else "")
           f.params)
    in
    Printf.bprintf ctx.statics
      "static mv %s_code(%s) { (void)self; mv r = %s;%s return r; }\n\
       static struct { mori_block h; void *code; } %s = {{0, MK_CLOSURE, 0, 0, 1, 0}, (void \
       *)%s_code};\n"
      name
      (String.concat ", " ("mv self" :: ps))
      result drops name name
  end;
  Printf.sprintf "MORI_VALUE(&%s)" name

(** {1 Primitives} *)

(* What arithmetic on two integers calls, after `mori_i` for `Int`s and `mori_sized_` for others,
   which take their type first. *)
let int_arithmetic = [ ("+", "add"); ("-", "sub"); ("*", "mul"); ("/", "div"); ("%", "rem") ]

(* Each as C writes it on two doubles, whose comparisons are IEEE 754's, as the interpreter's Prims
   has them (D0173). *)
let float_arithmetic a b = function
  | "+" -> Some (Printf.sprintf "%s + %s" a b)
  | "-" -> Some (Printf.sprintf "%s - %s" a b)
  | "*" -> Some (Printf.sprintf "%s * %s" a b)
  | "/" -> Some (Printf.sprintf "%s / %s" a b)
  | "%" -> Some (Printf.sprintf "fmod(%s, %s)" a b)
  | _ -> None

let float_comparison a b = function
  | ("==" | "!=" | "<" | ">" | "<=" | ">=") as op -> Printf.sprintf "%s %s %s" a op b
  | op -> Ice.fail "Emit.float_comparison: `%s` is not a comparison" op

(* Whether the list [xs] may hold plain numbers in place of values (D0126, D0131). *)
let maybe_raw ctx xs = Nir.maybe_raw (Nir.element_static ctx.statics_of xs)

(* The sized type [v] is a plain integer of, if it is one. *)
let sized_rep ctx v =
  match rep ctx v with Nir.Sized s -> Some s | Boxed | Int | Float | Immediate | Fields _ -> None

(* The one sized type that all of [vs] are plain integers of. *)
let all_sized ctx vs =
  match vs with
  | [] -> None
  | v :: rest -> (
      match sized_rep ctx v with
      | Some s when List.for_all (fun w -> sized_rep ctx w = Some s) rest -> Some s
      | Some _ | None -> None)

(* Element [i], known to be inside it, of the list [xs], for what holds it as [r]. *)
let element ctx (r : Nir.rep) xs i =
  let of_kind f = Printf.sprintf "%s(%s, %s)" f (var xs) i in
  match r with
  | Int -> Borrowed (Printf.sprintf "MORI_FIELDS(%s)[%s]" (var xs) i)
  | Sized s -> Number (Whole_sized s, of_kind "mori_sized_at")
  | Float -> f64 (of_kind "mori_float_at")
  | Boxed | Immediate | Fields _ ->
      Owned (of_kind (if maybe_raw ctx xs then "mori_element" else "mori_list_at"))

(* An integer's method that gives an integer of its type back (D0129), on plain numbers. *)
let on_integer (width : Mori_core.Ir.sized option) method_ args site =
  let number, which =
    match width with Some s -> (Whole_sized s, which s) | None -> (Whole, "MS_INT")
  in
  let call name args = Printf.sprintf "mori_%s(%s)" name (String.concat ", " (which :: args)) in
  let source =
    match (method_, args) with
    | "bit_and", [ a; b ] -> Printf.sprintf "%s & %s" a b
    | "bit_or", [ a; b ] -> Printf.sprintf "%s | %s" a b
    | "bit_xor", [ a; b ] -> Printf.sprintf "%s ^ %s" a b
    | ("wrapping_add" | "wrapping_sub" | "wrapping_mul" | "bit_not"), _ -> call method_ args
    | ("shl" | "shr"), _ -> call method_ (args @ [ site ])
    | "from", _ -> call "sized_from" (args @ [ site ])
    | _ -> Ice.fail "Emit.on_integer: `%s` gives no integer" method_
  in
  Number (number, source)

(* A primitive on numbers, all of kind [n], as C on plain ones; [None] when it is no arithmetic.
   [a] and [b] are its operands as [n], and [exponent] the second as the Int `**` takes. *)
let arithmetic n name a b ~exponent ~site =
  let sprintf = Printf.sprintf in
  let call f args = sprintf "%s(%s)" f (String.concat ", " args) in
  let source =
    match (n, name) with
    | Double, "+" | Double, "-" | Double, "*" | Double, "/" -> Some (sprintf "%s %s %s" a name b)
    | Double, "%" -> Some (call "fmod" [ a; b ])
    | Double, "**" -> Some (sprintf "pow(%s, (double)%s)" a (exponent ()))
    | Whole, "**" -> Some (call "mori_ipow" [ a; exponent (); site () ])
    | Whole_sized s, "**" -> Some (call "mori_sized_ipow" [ which s; a; exponent (); site () ])
    | Whole, _ ->
        Option.map
          (fun op -> call ("mori_i" ^ op) [ a; b; site () ])
          (List.assoc_opt name int_arithmetic)
    | Whole_sized s, _ ->
        Option.map
          (fun op -> call ("mori_sized_" ^ op) [ which s; a; b; site () ])
          (List.assoc_opt name int_arithmetic)
    | Double, _ -> None
  in
  Option.map (fun s -> Number (n, s)) source

let negated n a ~site =
  Number
    ( n,
      match n with
      | Double -> "-" ^ a
      | Whole -> Printf.sprintf "mori_ineg(%s, %s)" a (site ())
      | Whole_sized s -> Printf.sprintf "mori_sized_neg(%s, %s, %s)" (which s) a (site ()) )

(* An ordering or equality of two plain numbers. *)
let comparison n a b op =
  match n with
  | Double -> float_comparison a b op
  | Whole | Whole_sized (I8 | I16 | I32 | U8 | U16 | U32) -> Printf.sprintf "%s %s %s" a op b
  | Whole_sized U64 -> Printf.sprintf "(uint64_t)%s %s (uint64_t)%s" a op b

(* The output of a filter over raw numbers. Its type also says how to
   store the input element, even where the predicate takes a boxed one. *)
let filter_slot ctx xs =
  match Nir.element_static ctx.statics_of xs with
  | S_float -> ("MORI_DOUBLES", fun v -> Printf.sprintf "mori_double_bits(%s)" (as_float ctx v))
  | S_sized s ->
      ( Printf.sprintf "MORI_SIZED_LIST(%s)" (which s),
        fun v -> Printf.sprintf "(mv)%s" (as_number ctx (Whole_sized s) v) )
  | S_int | S_string | S_list _ | S_compound | S_immediate | S_other ->
      Ice.fail "Emit: expected a filter of raw numbers"

(* A primitive the runtime has an unboxed form of, given its operands' reps; [None] when the
   Mori-value form is needed. *)
let unboxed ctx x (p : Prim_table.entry) vs at =
  let site () = site ctx at in
  let static (v : Nir.var) =
    Option.value ~default:Nir.S_other (Nir.Ints.find_opt v.id ctx.statics_of)
  in
  let is_string v = static v = Nir.S_string in
  let is_list v =
    match static v with
    | S_list _ -> true
    | S_int | S_sized _ | S_float | S_immediate | S_string | S_compound | S_other -> false
  in
  (* The number [v] is, plain or, as a closure's parameter is, still a Mori value. *)
  let number v =
    match (Number.of_rep (rep ctx v), static v) with
    | (Some _ as n), _ -> n
    | None, S_float -> Some Double
    | None, S_sized s -> Some (Whole_sized s)
    | None, (S_int | S_immediate | S_string | S_list _ | S_compound | S_other) -> None
  in
  (* What arithmetic is on, by its operands or by what Rep found its result to be. *)
  let on =
    Option.bind (Rep.deciding p.name vs) (fun operands ->
        match Number.of_rep (rep ctx x) with
        | Some _ as n -> n
        | None -> List.find_map number operands)
  in
  let sprintf = Printf.sprintf in
  match (p.name, vs) with
  | "neg", [ a ] when Option.is_some on ->
      Option.map (fun n -> negated n (as_number ctx n a) ~site) on
  | ("+" | "-" | "*" | "/" | "%" | "**"), [ a; b ] when Option.is_some on ->
      Option.bind on (fun n ->
          let second = if p.name = "**" then "" else as_number ctx n b in
          let exponent () = as_int ctx b in
          arithmetic n p.name (as_number ctx n a) second ~exponent ~site)
  | ("min (Float)" | "max (Float)"), [ a; b ] ->
      Some (f64 (sprintf "%s(%s, %s)" p.c (as_float ctx a) (as_float ctx b)))
  | ("min (Int)" | "max (Int)"), [ a; b ] ->
      Some (i64 (sprintf "%s(%s, %s)" p.c (as_int ctx a) (as_int ctx b)))
  | ("min (sized)" | "max (sized)"), [ a; b ] -> (
      match Number.of_rep (rep ctx x) with
      | Some (Whole_sized s as n) ->
          let a = as_number ctx n a and b = as_number ctx n b in
          Some (Number (n, sprintf "%s(%s, %s, %s)" p.c (which s) a b))
      | Some (Whole | Double) | None ->
          Ice.fail "Emit.unboxed: `%s` for `%s`, which is no sized integer" p.name (var x))
  | name, [ a; b ]
    when List.mem name Rep.orderings && (Option.is_some (number a) || Option.is_some (number b)) ->
      (* Both operands have one type, so what one is, the other is too. *)
      let n = Option.get (match number a with Some _ as n -> n | None -> number b) in
      Some (boolean (comparison n (as_number ctx n a) (as_number ctx n b) name))
  | name, [ a ] when List.mem_assoc name Prim_table.on_float ->
      Some (f64 (sprintf "%s(%s)" (List.assoc name Prim_table.on_float) (as_float ctx a)))
  | "Float.atan2(_:)", [ y; x ] ->
      Some (f64 (sprintf "mori_atan2(%s, %s)" (as_float ctx y) (as_float ctx x)))
  | "Float.to_int()", [ a ] ->
      Some (i64 (sprintf "mori_float_to_int(%s, %s)" (as_float ctx a) (site ())))
  | "Int.to_float()", [ n ] -> Some (f64 (sprintf "(double)%s" (as_int ctx n)))
  | ("Float.show" | "Float.debug"), [ a ] when is_float ctx a ->
      Some (Owned (sprintf "mori_show_float_value(%s)" (var a)))
  | name, _ when Option.is_some (Prim_table.on_integer name) ->
      let width, method_ = Option.get (Prim_table.on_integer name) in
      let of_type = match width with Some s -> Whole_sized s | None -> Whole in
      (* A shift's count and what `from` takes are Ints; every other operand is of the type. *)
      let operand i v =
        match method_ with
        | "from" -> as_int ctx v
        | ("shl" | "shr") when i = 1 -> as_int ctx v
        | _ -> as_number ctx of_type v
      in
      Some (on_integer width method_ (List.mapi operand vs) (site ()))
  | name, [ a ] when List.mem name (Rep.sized_to ".to_int()") -> (
      match number a with
      | Some (Whole_sized s as n) ->
          Some
            (i64 (sprintf "mori_sized_to_int(%s, %s, %s)" (which s) (as_number ctx n a) (site ())))
      | Some Whole -> Some (i64 (var a))
      | Some Double | None -> None)
  | name, [ a ] when List.mem name (Rep.sized_to ".to_float()") -> (
      match number a with
      | Some (Whole_sized s as n) ->
          Some (f64 (sprintf "mori_sized_to_float(%s, %s)" (which s) (as_number ctx n a)))
      | Some Whole -> Some (f64 (sprintf "(double)%s" (var a)))
      | Some Double | None -> None)
  | ("==" | "!="), [ a; b ] when is_string a && is_string b ->
      Some
        (boolean
           (sprintf "%smori_strings_equal(%s, %s)"
              (if p.name = "!=" then "!" else "")
              (var a) (var b)))
  (* A loop over a list steps through indexes it knows are inside it. *)
  | "iter.empty", [ c ] when is_list c -> Some (boolean (sprintf "mori_length(%s) == 0" (var c)))
  | "iter.first", [ c ] when is_list c -> Some (i64 "0")
  | "iter.last", [ c ] when is_list c -> Some (i64 (sprintf "(int64_t)mori_length(%s) - 1" (var c)))
  | "iter.at", [ c; i ] when is_list c -> Some (element ctx (rep ctx x) c (as_int ctx i))
  | "iter.succ", [ i ] when is_int ctx i -> Some (i64 (sprintf "%s + 1" (var i)))
  | "Bytes.length()", [ s ] -> Some (i64 (sprintf "(int64_t)MORI_STRING(%s)->len" (var s)))
  | "byte.last", [ s ] -> Some (i64 (sprintf "mori_byte_last(%s)" (var s)))
  | "byte.at", [ s; i ] ->
      Some (Number (Whole_sized U8, sprintf "mori_byte_at(%s, %s)" (var s) (as_int ctx i)))
  | "List.index", [ xs; i ] when is_int ctx x ->
      Some (i64 (sprintf "mori_list_index_int(%s, %s, %s)" (var xs) (as_int ctx i) (site ())))
  | "List.index", [ xs; i ] when is_float ctx x ->
      Some (f64 (sprintf "mori_list_index_float(%s, %s, %s)" (var xs) (as_int ctx i) (site ())))
  | "List.index", [ xs; i ] when Option.is_some (sized_rep ctx x) ->
      Some
        (Number
           ( Whole_sized (Option.get (sized_rep ctx x)),
             sprintf "mori_list_index_sized(%s, %s, %s)" (var xs) (as_int ctx i) (site ()) ))
  | "List.index", [ xs; i ] when is_int ctx i ->
      let read = if maybe_raw ctx xs then "mori_list_index_any" else "mori_list_index_i" in
      Some (Owned (sprintf "%s(%s, %s, %s)" read (var xs) (var i) (site ())))
  | "List.index (borrowed)", [ xs; i ] when is_int ctx i ->
      Some (Borrowed (sprintf "mori_list_index_borrow_i(%s, %s, %s)" (var xs) (var i) (site ())))
  | ("List.get(_:)" | "List.last()"), xs :: at when Option.is_some (forms ctx x) ->
      let place =
        match at with
        | i :: _ -> sprintf "mori_list_place(%s, %s)" (var xs) (as_int ctx i)
        | [] -> sprintf "(int64_t)mori_length(%s) - 1" (var xs)
      in
      let forms = Option.get (forms ctx x) in
      let inside r = converted ctx x r (element ctx r xs "k") in
      Some
        (Loose
           ( forms,
             sprintf "({ int64_t k = %s; %s; })" place (option ctx forms ~test:"k >= 0" ~inside) ))
  | "List.take_room", [ xs; i ] ->
      Some (Owned (sprintf "mori_list_take_room(%s, %s)" (var xs) (as_int ctx i)))
  | "List.set", [ xs; i; v ] when is_float ctx v ->
      Some
        (Owned
           (sprintf "mori_list_set_float(%s, %s, %s, %s)" (var xs) (as_int ctx i) (var v) (site ())))
  | "List.set", [ xs; i; v ] when Option.is_some (sized_rep ctx v) ->
      let s = Option.get (sized_rep ctx v) in
      Some
        (Owned
           (sprintf "mori_list_set_sized(%s, %s, %s, %s, %s)" (which s) (var xs) (as_int ctx i)
              (var v) (site ())))
  | "List.set", [ xs; i; v ] when Option.is_some (forms ctx v) ->
      let forms = Option.get (forms ctx v) in
      Some
        (Owned (Loose.set ctx.loose forms ~xs:(var xs) ~k:(as_int ctx i) ~site:(site ()) (var v)))
  | "List.set", [ xs; i; v ] when is_int ctx i ->
      Some
        (Owned (sprintf "mori_list_set_i(%s, %s, %s, %s)" (var xs) (var i) (boxed ctx v) (site ())))
  | "List.of", _ :: _ when List.for_all (is_float ctx) vs ->
      let items = String.concat ", " (List.map var vs) in
      Some (Owned (sprintf "mori_list_of_doubles(%d, (const double[]){%s})" (List.length vs) items))
  | "List.of", _ when Option.is_some (all_sized ctx vs) ->
      let s = Option.get (all_sized ctx vs) in
      let items = String.concat ", " (List.map var vs) in
      Some
        (Owned
           (sprintf "mori_list_of_sized(%s, %d, (const int64_t[]){%s})" (which s) (List.length vs)
              items))
  | "List.filter_put", [ xs; n; v; keep ] ->
      let _, bits = filter_slot ctx xs in
      Some (i64 (sprintf "%s(%s, %s, %s, %s)" p.c (var xs) (as_int ctx n) (bits v) (var keep)))
  | "List.filter_end", [ xs; n ] ->
      let aux, _ = filter_slot ctx xs in
      Some (Owned (sprintf "%s(%s, %s, %s)" p.c (var xs) (as_int ctx n) aux))
  | "List.fill", [ xs; v ] when is_int ctx v ->
      Some (Owned (sprintf "mori_list_fill_number(%s, MORI_FLAT, %s)" (var xs) (boxed ctx v)))
  | "List.fill", [ xs; v ] when is_float ctx v ->
      Some
        (Owned
           (sprintf "mori_list_fill_number(%s, MORI_DOUBLES, mori_double_bits(%s))" (var xs) (var v)))
  | "List.fill", [ xs; v ] when Option.is_some (sized_rep ctx v) ->
      let s = Option.get (sized_rep ctx v) in
      Some
        (Owned
           (sprintf "mori_list_fill_number(%s, MORI_SIZED_LIST(%s), (mv)%s)" (var xs) (which s)
              (var v)))
  | "List.appended(_:)", [ xs; v ] when is_float ctx v ->
      Some (Owned (sprintf "mori_list_appended_float(%s, %s)" (var xs) (var v)))
  | "List.appended(_:)", [ xs; v ] when Option.is_some (sized_rep ctx v) ->
      let s = Option.get (sized_rep ctx v) in
      Some (Owned (sprintf "mori_list_appended_sized(%s, %s, %s)" (which s) (var xs) (var v)))
  | "trace.enter", [] -> Some (i64 (sprintf "mori_enter(calls, %s)" (site ())))
  | "trace.leave", [ depth ] ->
      Some (Owned (sprintf "(mori_leave(calls, (unsigned)%s), MORI_UNIT)" (as_int ctx depth)))
  | "List.length()", [ xs ] -> Some (i64 (sprintf "(int64_t)mori_length(%s)" (var xs)))
  | "Map.set", [ m; k; v ] when is_int ctx k ->
      Some (Owned (sprintf "mori_map_set_i(%s, %s, %s)" (var m) (var k) (boxed ctx v)))
  | "Map.set", [ m; k; v ] when is_string k ->
      Some (Owned (sprintf "mori_map_set_s(%s, %s, %s)" (var m) (var k) (boxed ctx v)))
  | "Map.get(_:)", [ m; k ] when is_string k ->
      Some (Option (sprintf "mori_map_get_s(%s, %s)" (var m) (var k)))
  | "Map.index", [ m; k ] when is_string k ->
      Some (Owned (sprintf "mori_map_index_s(%s, %s, %s)" (var m) (var k) (site ())))
  | "Map.prepare", [ m; k ] when is_int ctx k ->
      Some (Owned (sprintf "mori_map_prepare_i(%s, %s)" (var m) (var k)))
  | "Map.take", [ m; k ] when is_int ctx k ->
      Some (Option (sprintf "mori_map_take_i(%s, %s)" (var m) (var k)))
  | ("Int.show" | "Int.debug"), [ n ] when is_int ctx n ->
      Some (Owned (sprintf "mori_show_i(%s)" (var n)))
  | name, [ v ] when List.mem name (Rep.sized_to ".show" @ Rep.sized_to ".debug") -> (
      match Number.of_rep (rep ctx v) with
      | Some Whole -> Some (Owned (sprintf "mori_show_i(%s)" (var v)))
      | Some (Whole_sized s) -> Some (Owned (sprintf "mori_show_sized(%s, %s)" (which s) (var v)))
      | Some Double | None -> None)
  | _ -> None

(* A primitive on Mori values. A plain number it consumes becomes one afresh for it; one it only
   borrows becomes a temporary, which is dropped after the call. *)
let generic ctx (x : Nir.var) (p : Prim_table.entry) vs at =
  let given, temps =
    List.fold_left
      (fun (given, temps) (i, v) ->
        if is_plain ctx v && not (Prim_table.consumed p i) then
          let t = Printf.sprintf "b%d" (List.length temps) in
          (t :: given, (t, v) :: temps)
        else (boxed ctx v :: given, temps))
      ([], [])
      (List.mapi (fun i v -> (i, v)) vs)
  in
  let given = List.rev given and temps = List.rev temps in
  let given =
    if p.variadic then
      match given with
      | [] -> [ "0"; "NULL" ]
      | _ ->
          [
            string_of_int (List.length given);
            Printf.sprintf "(const mv[]){%s}" (String.concat ", " given);
          ]
    else given
  in
  let given = if p.site then given @ [ site ctx at ] else given in
  (* A local result still needs ordinary argument handling, in particular
     boxing and dropping a number passed to json.encode. *)
  let callee, given =
    match p.name with
    | "json.encode(_:)" when ctx.local_text = Some x.id ->
        ("mori_json_encode_local", given @ [ "&text_space" ])
    | "Bytes.to_hex()" when ctx.local_text = Some x.id ->
        ("mori_bytes_to_hex_local", given @ [ "&text_space" ])
    | "List[String].join(_:)" when ctx.local_text = Some x.id ->
        ("mori_list_join_local", given @ [ "&text_space" ])
    | "json.decode(_:)" when ctx.local_json = Some x.id ->
        ("mori_json_decode_local", given @ [ "&json_space" ])
    | _ -> (p.c, given)
  in
  let call = Printf.sprintf "%s(%s)" callee (String.concat ", " given) in
  let value =
    if p.name = Prim_table.index_borrowed.name then Borrowed call
    else if p.option then Option call
    else Owned call
  in
  if temps = [] then assign ctx x value
  else begin
    pr ctx "  {\n";
    List.iter (fun (t, v) -> pr ctx "  mv %s = %s;\n" t (boxed ctx v)) temps;
    assign ctx x value;
    List.iter (fun (t, _) -> pr ctx "  mori_drop(%s);\n" t) temps;
    pr ctx "  }\n"
  end

(** {1 A loop's fast copy} *)

(* A plain Int loaded from a flat list is always a small Int. Keeping
   its tagged word lets us order and move such elements directly. *)
let tagged ctx (p : Bounds.plan) (v : Nir.var) = is_int ctx v && Nir.Vars.mem v.id p.direct

(* Whether [x]'s let is a write the fast copy of [p] can leave after: one of a value that may
   be a block, to a list of values. *)
let leaves ctx (p : Bounds.plan) (x : Nir.var) (e : Nir.expr) =
  match Bounds.prim_of e with
  | Some ("List.set", [ _; _; v ]) when not (Nir.Ints.mem x.id p.raw) -> (
      match rep ctx v with
      | Int -> not (tagged ctx p v)
      | Sized _ | Float | Boxed -> true
      | Immediate -> false
      | Fields _ -> not_a_value v)
  | Some _ | None -> false

(* [x]'s let in the fast copy of [p], when it differs from the general copy: a read or write
   with fewer checks, or a comparison made directly on the loaded words.
   Says whether it wrote one. *)
let fast ctx (p : Bounds.plan) x (e : Nir.expr) =
  (match e with
  | Prim { args = xs :: i :: _; site = at; _ } when Nir.Vars.mem x.Nir.id p.checked ->
      pr ctx "  mori_list_check(%s, %s, %s);\n" (var xs) (var i) (site ctx at)
  | _ -> ());
  let int_read xs i =
    (match p.descent with
    | Some { read; _ } when read = x ->
        (* Two levels below siblings k and k+1 are slots 4*k+3 through
           4*k+10. Fetch the first of them while choosing a child. *)
        pr ctx "  uint64_t ahead%d = 4 * (uint64_t)%s + 3;\n" x.id (var i);
        pr ctx "  if (ahead%d < mori_length(%s)) __builtin_prefetch(MORI_FIELDS(%s) + ahead%d);\n"
          x.id (var xs) (var xs) x.id
    | _ -> ());
    pr ctx "  mv word%d = MORI_FIELDS(%s)[%s];\n" x.Nir.id (var xs) (as_int ctx i);
    i64 (Printf.sprintf "mori_small_value(word%d)" x.id)
  in
  match Bounds.prim_of e with
  | Some ("List.index", [ xs; i ]) when Nir.Vars.mem x.Nir.id p.direct ->
      assign ctx x
        (if is_int ctx x then int_read xs i
         else
           match (Nir.Ints.find_opt x.id p.raw, rep ctx x) with
           | Some Doubles, Float ->
               f64 (Printf.sprintf "mori_double_at(%s, %s)" (var xs) (as_int ctx i))
           | Some (Sized s), Sized _ ->
               Number
                 ( Whole_sized s,
                   Printf.sprintf "(int64_t)MORI_FIELDS(%s)[%s]" (var xs) (as_int ctx i) )
           | ( (Some (Doubles | Sized _) | None),
               (Boxed | Int | Sized _ | Float | Immediate | Fields _) ) ->
               element ctx (rep ctx x) xs (as_int ctx i));
      true
  | Some ("List.index (borrowed)", [ xs; i ]) when Nir.Vars.mem x.id p.direct ->
      assign ctx x
        (if is_int ctx x then int_read xs i
         else Borrowed (Printf.sprintf "MORI_FIELDS(%s)[%s]" (var xs) (as_int ctx i)));
      true
  | Some ("List.set", [ xs; i; v ]) when Nir.Ints.mem x.id p.raw ->
      let bits =
        match Nir.Ints.find x.id p.raw with
        | Doubles -> Printf.sprintf "mori_double_bits(%s)" (passed ctx Float v)
        | Sized s -> Printf.sprintf "(mv)%s" (passed ctx (Sized s) v)
      in
      pr ctx "  MORI_FIELDS(%s)[%s] = %s;\n  %s = %s;\n" (var xs) (as_int ctx i) bits (var x)
        (var xs);
      true
  | Some ("List.set", [ xs; i; v ]) when Nir.Vars.mem x.id p.direct ->
      (* The list is unique and holds no block, so the old element needs no drop. A value
         that would make it hold one is written, and the loop goes on in the general copy. *)
      let field = Printf.sprintf "MORI_FIELDS(%s)[%s]" (var xs) (as_int ctx i) in
      (* The check comes after the write: gcc keeps a loop's values in registers only when
         nothing between a read and the write after it can leave the loop. *)
      (match rep ctx v with
      | Int when tagged ctx p v -> pr ctx "  %s = word%d;\n  %s = %s;\n" field v.id (var x) (var xs)
      | Int ->
          pr ctx "  %s = mori_small(%s);\n  %s = %s;\n" field (var v) (var x) (var xs);
          pr ctx "  if (MORI_UNLIKELY(!mori_fits(%s))) {\n" (var v);
          pr ctx "    %s = mori_int(%s);\n    MORI_BLOCK(%s)->aux = 0;\n" field (var v) (var xs);
          pr ctx "    goto A%d;\n  }\n" x.id
      | Sized _ | Float | Boxed ->
          pr ctx "  %s = %s;\n  %s = %s;\n" field (boxed ctx v) (var x) (var xs);
          pr ctx "  if (MORI_UNLIKELY(mori_is_ptr(%s))) {\n" field;
          pr ctx "    MORI_BLOCK(%s)->aux = 0;\n    goto A%d;\n  }\n" (var xs) x.id
      | Immediate -> pr ctx "  %s = %s;\n  %s = %s;\n" field (var v) (var x) (var xs)
      | Fields _ -> not_a_value v);
      true
  | Some (op, [ a; b ]) when List.mem op Rep.orderings && tagged ctx p a && tagged ctx p b ->
      (* Signed 2*n+1 has the same order as n across the full tagged range. *)
      assign ctx x (boolean (Printf.sprintf "(int64_t)word%d %s (int64_t)word%d" a.id op b.id));
      true
  | Some ((("==" | "!=") as op), [ a; b ]) when Nir.Vars.mem x.id p.strings ->
      (* gcc must assume an ordinary call writes memory, which would keep it from holding
         the loop's values in registers; this one it knows does not (mori.h). *)
      pr ctx "  %s = MORI_BOOL(%smori_strings_equal_in_loop(%s, %s));\n" (var x)
        (if op = "!=" then "!" else "")
        (var a) (var b);
      true
  | Some _ | None -> false

(* The plan's precondition, as C, tested as its loop starts. *)
let precondition ctx (p : Bounds.plan) =
  let sprintf = Printf.sprintf in
  let holds (r, (elements : Bounds.elements)) =
    sprintf "MORI_BLOCK(%s)->aux == %s" (var r)
      (match elements with
      | Values -> "MORI_FLAT"
      | Raw Doubles -> "MORI_DOUBLES"
      | Raw (Sized s) -> sprintf "MORI_SIZED_LIST(%s)" (which s))
  in
  let span (s : Bounds.span) =
    let lo, hi =
      match s.base with
      | Counter -> (as_int ctx p.counter, as_int ctx p.last)
      | Fixed v -> (as_int ctx v, as_int ctx v)
      | Zero -> ("0", "0")
    in
    sprintf "mori_span(%s, %s, %s, %s)" lo hi (int64_decimal s.offset) (var s.root)
  in
  String.concat "\n      && "
    (sprintf "%s <= %s" (as_int ctx p.counter) (as_int ctx p.last)
     :: List.map (fun (r, e) -> sprintf "mori_unique(%s) && %s" (var r) (holds (r, e))) p.written
    @ List.map holds p.flat @ List.map span p.spans)

(** {1 Expressions} *)

(* [x]'s variable for code that fills a block in place, which only a Mori value can be. *)
let block_var ctx x =
  if is_plain ctx x then Ice.fail "Emit.expr: a block bound to the number `%s`" (var x)
  else if Option.is_some (forms ctx x) then not_a_value x
  else var x

(* What reads field [index] of [target], held as [r] in the C expression [field], gives [x]. *)
let read_field ctx x (r : Nir.rep) ~borrow field =
  match Number.of_rep r with
  | Some n -> Number (n, field)
  | None ->
      (* A number read out is copied, so it needs no reference of its own. *)
      if borrow || is_plain ctx x || not (Nir.counted r) then Borrowed field
      else Owned (Printf.sprintf "mori_shared(%s)" field)

(* The record [target], held as the fields of [forms], with [value] in its field [index]. *)
let update_fields ctx x target forms index ~double value =
  let f = form_at ctx target forms in
  let held : Nir.rep =
    if double then Float
    else
      match rep ctx value with
      | (Int | Sized _ | Float | Boxed | Immediate) as r -> r
      | Fields _ -> not_a_value value
  in
  let old = Loose.field forms f (var target) in
  let changed = { f with held = List.mapi (fun i r -> if i = index then held else r) f.held } in
  let given = List.mapi (fun i _ -> if i = index then passed ctx held value else old i) f.held in
  assign ctx x (Loose ([ changed ], Loose.make ctx.loose [ changed ] changed given));
  if Nir.counted (List.nth f.held index) then pr ctx "  mori_drop(%s);\n" (old index)

(* [x]'s let when it makes, reads, changes or lets go of a value held as its fields. Says whether
   it wrote one. *)
let loose ctx x (e : Nir.expr) =
  let on v write =
    match forms ctx v with
    | Some forms ->
        write forms;
        true
    | None -> false
  in
  match e with
  | Make { shape; args } ->
      on x (fun forms ->
          let f = List.find (fun (f : Nir.form) -> f.shape = shape) forms in
          let given = List.map2 (passed ctx) f.held args in
          assign ctx x (Loose (forms, Loose.make ctx.loose forms f given)))
  | Proj { target; index; double = _; borrow } ->
      on target (fun forms ->
          let f = form_at ctx target forms in
          let field = Loose.field forms f (var target) index in
          assign ctx x (read_field ctx x (List.nth f.held index) ~borrow field))
  | Update { target; index; double; value } ->
      on target (fun forms -> update_fields ctx x target forms index ~double value)
  | Vacate { container; at = Field i; held } ->
      on container (fun forms ->
          (* The struct's reference to [held] is its own, so it can always give it up. *)
          let f = form_at ctx container forms in
          pr ctx "  %s = %s;\n" (var x) (var container);
          if Nir.counted (List.nth f.held i) then
            pr ctx "  if (%s.f%d == %s) {\n    mori_drop(%s);\n    %s.f%d = MORI_UNIT;\n  }\n"
              (var x) i (var held) (var held) (var x) i)
  | Reset { target; read } ->
      on target (fun forms ->
          (* The fields [read] names belong to the variables that read them now, and there is no
             memory to give on. *)
          Hashtbl.replace ctx.tokens x.id ();
          pr ctx "  %s = 0;\n" (var x);
          match (form_here ctx target forms, read) with
          | Some f, _ ->
              let read = List.map fst read in
              pr ctx "  %s\n" (Loose.drop_except forms f (var target) ~read)
          | None, [] -> pr ctx "  %s\n" (Loose.drop ctx.loose forms (var target))
          | None, _ :: _ -> ignore (form_at ctx target forms))
  | Vacate { at = Element _; _ }
  | Reuse _ | Lit _ | Call _ | Apply _ | Closure _ | Fn_value _ | Prim _ | Global _ | Captured _ ->
      false

let block_expr ctx (f : Nir.fn) x (e : Nir.expr) =
  let fields ?(doubles = []) first vs =
    List.iteri
      (fun i v ->
        let value =
          if List.mem i doubles then Printf.sprintf "mori_double_bits(%s)" (passed ctx Float v)
          else boxed ctx v
        in
        pr ctx "  MORI_FIELDS(%s)[%d] = %s;\n" (var x) (first + i) value)
      vs
  in
  match e with
  | Lit (Int n) when is_int ctx x -> assign ctx x (i64 (int64_decimal n))
  | Lit ((Float _ | Sized _) as l) when is_plain ctx x ->
      Hashtbl.replace ctx.block_lits x.id l;
      assign ctx x
        (match l with
        | Float f -> f64 (double f)
        | Sized (s, n) -> Number (Whole_sized s, int64_decimal n)
        | Int _ | Decimal _ | Big _ | Duration _ | Bool _ | Unit | String _ | Binary _ | Regex _ ->
            Ice.fail "Emit.expr: a literal in no block");
      (* Where a Mori value must hold it, its static block stands in for the variable. *)
      pr ctx "  (void)%s;\n" (var x)
  | Lit l -> assign ctx x (Owned (lit ctx l))
  | Make { shape = Con tag; args = [] } ->
      assign ctx x (Owned (Printf.sprintf "mori_nullary(%d)" tag))
  | Make { shape; args = vs } ->
      let kind, tag = Loose.kind_and_tag shape in
      pr ctx "  %s = mori_make(%s, %d, %d);\n" (block_var ctx x) kind tag (List.length vs);
      fields ~doubles:(Loose.doubles shape) 0 vs
  | Vacate { container; at; held } ->
      assign ctx x
        (Owned
           (match at with
           | Element i ->
               Printf.sprintf "mori_list_vacate(%s, %s, %s)" (var container) (as_int ctx i)
                 (var held)
           | Field i -> Printf.sprintf "mori_vacate(%s, %d, %s)" (var container) i (var held)))
  | Reset { target; read } ->
      (* The fields [read] names were read without a count (Reuse): a block nothing else
         holds hands them over, and a shared one counts them now. *)
      Hashtbl.replace ctx.tokens x.id ();
      let mask = List.fold_left (fun m (i, _) -> Int64.logor m (Int64.shift_left 1L i)) 0L read in
      pr ctx "  if (mori_unique(%s)) {\n" (var target);
      pr ctx "    mori_drop_fields_except(%s, UINT64_C(0x%Lx));\n" (var target) mask;
      pr ctx "    %s = %s;\n  } else {\n" (var x) (var target);
      List.iter (fun (_, v) -> pr ctx "    mori_dup(%s);\n" (var v)) read;
      pr ctx "    mori_release_shared(%s);\n    %s = 0;\n  }\n" (var target) (var x)
  | Reuse { token; shape; args = vs } ->
      let kind, tag = Loose.kind_and_tag shape in
      pr ctx "  %s = mori_reuse(%s, %s, %d, %d);\n" (block_var ctx x) (var token) kind tag
        (List.length vs);
      fields ~doubles:(Loose.doubles shape) 0 vs
  | Proj { target; index; double = true; borrow = _ } ->
      assign ctx x (f64 (Printf.sprintf "mori_double_field(%s, %d)" (var target) index))
  | Proj { target; index; double = false; borrow } ->
      assign ctx x
        (read_field ctx x Boxed ~borrow (Printf.sprintf "MORI_FIELDS(%s)[%d]" (var target) index))
  | Update { target; index; double = true; value } ->
      assign ctx x
        (Owned
           (Printf.sprintf "mori_update_double(%s, %d, %s)" (var target) index
              (passed ctx Float value)))
  | Update { target; index; double = false; value } when is_float ctx value ->
      assign ctx x
        (Owned (Printf.sprintf "mori_update_float(%s, %d, %s)" (var target) index (var value)))
  | Update { target; index; double = false; value } ->
      assign ctx x
        (Owned (Printf.sprintf "mori_update(%s, %d, %s)" (var target) index (boxed ctx value)))
  | Call { fn; args = vs; _ } ->
      let g = find_fn ctx fn in
      if List.length g.params <> List.length vs then
        Ice.fail "Emit.expr: a call to f%d with the wrong number of arguments" fn;
      (* A plain number passed to a parameter the callee only borrows becomes a temporary Mori
         value, dropped after the call. *)
      let temps = ref [] in
      let given =
        List.mapi
          (fun i (p, v) ->
            if Nir.borrows_param g i && is_plain ctx v then begin
              let t = Printf.sprintf "b%d" (List.length !temps) in
              temps := (t, v) :: !temps;
              t
            end
            else passed ctx (rep ctx p) v)
          (List.combine g.params vs)
      in
      let call = Printf.sprintf "%s(%s)" (fn_name g) (String.concat ", " given) in
      let value = returned g.returns call in
      let temps = List.rev !temps in
      if temps = [] then assign ctx x value
      else begin
        pr ctx "  {\n";
        List.iter (fun (t, v) -> pr ctx "  mv %s = %s;\n" t (boxed ctx v)) temps;
        assign ctx x value;
        List.iter (fun (t, _) -> pr ctx "  mori_drop(%s);\n" t) temps;
        pr ctx "  }\n"
      end
  | Apply { closure; args = vs; _ } ->
      let types = String.concat ", " (List.init (List.length vs + 1) (fun _ -> "mv")) in
      assign ctx x
        (Owned
           (Printf.sprintf "((mv (*)(%s))MORI_CODE(%s))(%s)" types (var closure)
              (String.concat ", " (var closure :: List.map (boxed ctx) vs))))
  | Closure { fn; captured } ->
      pr ctx "  %s = mori_closure((void *)%s, %d);\n" (block_var ctx x)
        (fn_name (find_fn ctx fn))
        (List.length captured);
      fields 1 captured
  | Fn_value fn -> assign ctx x (Owned (fn_value ctx fn))
  | Prim { prim; args = [ s ]; _ } when prim == Prim_table.line_last ->
      assign ctx x (i64 (Printf.sprintf "mori_line_last(%s)" (var s)))
  | Prim { prim; args = [ s; i ]; _ } when prim == Prim_table.line_stop ->
      assign ctx x (i64 (Printf.sprintf "mori_line_stop(%s, %s)" (var s) (as_int ctx i)))
  | Prim { prim; args = [ s; i; stop ]; _ } when prim == Prim_table.line_at ->
      let buffer = if ctx.local_text = Some x.id then "&text_space" else "NULL" in
      assign ctx x
        (Owned
           (Printf.sprintf "mori_line_at(%s, %s, %s, %s)" (var s) (as_int ctx i) (as_int ctx stop)
              buffer))
  | Prim { prim; args = vs; site = at } -> (
      match unboxed ctx x prim vs at with
      | Some v -> assign ctx x v
      | None ->
          (* A primitive that calls Mori already has its site on the trace. *)
          generic ctx x prim vs (if prim.callback then None else at))
  | Global g ->
      let name = (Hashtbl.find ctx.globals g).gname in
      (* Borrowed (Rc): the global's cell holds its value until the program ends. *)
      assign ctx x
        (Borrowed (Printf.sprintf "mori_global_get(&global%d, init%d, %s)" g g (c_string name)))
  | Captured i -> (
      match f.self with
      | Some s -> assign ctx x (Borrowed (Printf.sprintf "MORI_FIELDS(%s)[%d]" (var s) (i + 1)))
      | None -> Ice.fail "Emit.expr: a captured value outside a closure's code")

let expr ctx f x e = if not (loose ctx x e) then block_expr ctx f x e

(* The site a crash trace names while [e] runs, if [e] is a call it keeps. A callback from
   a primitive such as List.map is called from the map's site. *)
let traced_site (e : Nir.expr) =
  match e with
  | Call { site; _ } | Prim { prim = { callback = true; _ }; site; _ } -> site
  | Apply { site; _ } -> Some site
  | Lit _ | Make _ | Proj _ | Update _ | Closure _ | Fn_value _ | Prim _ | Global _ | Captured _
  | Vacate _ | Reset _ | Reuse _ ->
      None

(* Whether [b] keeps any call's site, and so needs the function's [calls]. *)
let rec traces (b : Nir.body) =
  match b with
  | Let (_, Prim { prim = { name = "trace.enter"; _ }; _ }, _) -> true
  | Let (_, e, rest) -> Option.is_some (traced_site e) || traces rest
  | Join { handler; body; params = _; label = _ } -> traces handler || traces body
  | If { then_; else_; cond = _ } -> traces then_ || traces else_
  | Switch { cases; default; scrutinee = _ } ->
      List.exists (fun (_, b) -> traces b) cases || Option.fold ~none:false ~some:traces default
  | Inc (_, rest) | Dec (_, rest) -> traces rest
  | Jump _ | Return _ | Panic _ -> false

(* Keep each call's site while it runs, in the calls the function found as it started.
   Arguments are already evaluated, so a crash in one cannot name a call it never made. A
   self tail call is a jump and leaves the trace alone. *)
let traced_expr ctx (f : Nir.fn) x (e : Nir.expr) =
  match traced_site e with
  | None -> expr ctx f x e
  | Some _ as at ->
      let at = if ctx.runtime_entry = Some f.index then None else at in
      pr ctx "  {\n  unsigned depth = mori_enter(calls, %s);\n" (site ctx at);
      expr ctx f x e;
      pr ctx "  mori_leave(calls, depth);\n  }\n"

(* The variables a body binds, each once, for the function's declarations. *)
let rec bound acc (b : Nir.body) =
  match b with
  | Let (x, _, rest) -> bound (x :: acc) rest
  | Join { params; handler; body; label = _ } -> bound (bound (params @ acc) handler) body
  | If { then_; else_; cond = _ } -> bound (bound acc then_) else_
  | Switch { cases; default; scrutinee = _ } ->
      List.fold_left bound acc (List.map snd cases @ Option.to_list default)
  | Inc (_, rest) | Dec (_, rest) -> bound acc rest
  | Jump _ | Return _ | Panic _ -> acc

(* Whether [b] mentions [v] anywhere. *)
let rec mentions (v : Nir.var) (b : Nir.body) =
  let is (u : Nir.var) = u.id = v.id in
  match b with
  | Let (_, e, rest) -> List.exists is (Nir.expr_vars e) || mentions v rest
  | Join { handler; body; label = _; params = _ } -> mentions v handler || mentions v body
  | Jump { args; label = _ } -> List.exists is args
  | If { cond; then_; else_ } -> is cond || mentions v then_ || mentions v else_
  | Switch { scrutinee; cases; default } ->
      is scrutinee
      || List.exists (fun (_, b) -> mentions v b) cases
      || Option.fold ~none:false ~some:(mentions v) default
  | Return x | Panic { message = x; site = _ } -> is x
  | Inc (x, rest) | Dec (x, rest) -> is x || mentions v rest

let rec labels acc (b : Nir.body) =
  match b with
  | Join { label; params; handler; body } -> labels (labels ((label, params) :: acc) handler) body
  | Let (_, _, rest) | Inc (_, rest) | Dec (_, rest) -> labels acc rest
  | If { then_; else_; cond = _ } -> labels (labels acc then_) else_
  | Switch { cases; default; scrutinee = _ } ->
      List.fold_left labels acc (List.map snd cases @ Option.to_list default)
  | Jump _ | Return _ | Panic _ -> acc

(* Whether [b] restarts its function: a self tail call jumps to label 0. *)
let rec restarts (b : Nir.body) =
  match b with
  | Jump { label; args = _ } -> label = 0
  | Join { handler; body; label = _; params = _ } -> restarts handler || restarts body
  | Let (_, _, rest) | Inc (_, rest) | Dec (_, rest) -> restarts rest
  | If { then_; else_; cond = _ } -> restarts then_ || restarts else_
  | Switch { cases; default; scrutinee = _ } ->
      List.exists restarts (List.map snd cases @ Option.to_list default)
  | Return _ | Panic _ -> false

(* Whether [scrutinee] is the literal [l]. An Int too wide to be tagged is a block, compared by
   value. *)
let lit_test ctx scrutinee (l : Nir.lit) =
  let s = var scrutinee in
  match l with
  | Bool true -> Printf.sprintf "%s == MORI_TRUE" s
  | Bool false -> Printf.sprintf "%s == MORI_FALSE" s
  | Int n when is_int ctx scrutinee -> Printf.sprintf "%s == %s" s (int64_decimal n)
  | Int n when n >= small_min && n <= small_max -> Printf.sprintf "%s == %s" s (lit ctx l)
  | Unit -> Printf.sprintf "%s == %s" s (lit ctx l)
  | Float f when is_float ctx scrutinee -> Printf.sprintf "%s == %s" s (double f)
  | Sized (_, n) when is_plain ctx scrutinee -> Printf.sprintf "%s == %s" s (int64_decimal n)
  | Int _ | Sized _ | Float _ | Decimal _ | Big _ | Duration _ | String _ ->
      Printf.sprintf "mori_equal(%s, %s)" s (lit ctx l)
  | Binary _ | Regex _ -> Ice.fail "Emit.lit_test: a switch cannot test a compiled pattern"

(* How many searches run together, whatever the width of the processor's vectors. *)
let search_lanes = 8

(* The C function [name] that runs [search_lanes] searches of [q], given each input's value for
   every lane, and counts each one's steps before its hit. Its vectors hold [width] doubles, so
   it keeps its state in as many of each as the lanes need: gcc splits a vector wider than the
   processor's poorly. A processor's instructions are allowed only in a function with its
   [target], and gcc splits vectors before it inlines, so each target gets the code whole.

   A mask lane is -1 until the first hit. Subtracting it counts exactly
   the unsuccessful tests, including all of them when the limit is reached.
   A stopped lane never reenters, whatever its subsequent arithmetic does. *)
let search_kernel b (q : Float_search.search) ~limit ~name ~target ~width =
  let write fmt = Printf.bprintf b fmt in
  let parts = List.init (search_lanes / width) Fun.id in
  let each f = List.iter f parts in
  let var x k = Printf.sprintf "%s_%d" (var x) k in
  let expression k (op : Float_search.op) =
    match op with
    | Constant f -> "{" ^ String.concat ", " (List.init width (fun _ -> double f)) ^ "}"
    | Convert _ -> Ice.fail "Emit.search_kernel: a search converts no Int"
    | Negate v -> "-" ^ var v k
    | Binary (op, a, b) -> Printf.sprintf "%s %s %s" (var a k) op (var b k)
  in
  let vectors code =
    List.iter
      (fun (x, op) -> each (fun k -> write "    vf %s = %s;\n" (var x k) (expression k op)))
      code
  in
  let mask (op, a, b) k =
    write "    vi hit_%d = (vi)(%s);\n" k (float_comparison (var a k) (var b k) op)
  in
  write "%sstatic void %s(const double (*in)[%d], int64_t *counts) {\n" target name search_lanes;
  write "  typedef double vf __attribute__((vector_size(%d)));\n" (8 * width);
  write "  typedef int64_t vi __attribute__((vector_size(%d)));\n" (8 * width);
  List.iteri
    (fun i (param, _) ->
      each (fun k ->
          write "  vf %s;\n  memcpy(&%s, in[%d] + %d, sizeof(vf));\n" (var param k) (var param k) i
            (k * width)))
    q.inputs;
  vectors q.init;
  List.iter (fun (x, v, _) -> each (fun k -> write "  vf %s = %s;\n" (var x k) (var v k))) q.state;
  each (fun k -> write "  vi count_%d = {0}, live_%d = ~count_%d;\n" k k k);
  write "  for (int step = 0; step < %d; step++) {\n" limit;
  vectors q.test;
  each (mask q.comparison);
  each (fun k -> write "    live_%d &= ~hit_%d;\n    count_%d -= live_%d;\n" k k k k);
  write "    vi any = %s;\n" (String.concat " | " (List.map (Printf.sprintf "live_%d") parts));
  write "    if (!(%s)) break;\n" (String.concat " | " (List.init width (Printf.sprintf "any[%d]")));
  vectors q.update;
  List.iter
    (fun (x, _, v) -> each (fun k -> write "    vf next_%s = %s;\n" (var x k) (var v k)))
    q.state;
  List.iter
    (fun (x, _, _) -> each (fun k -> write "    %s = next_%s;\n" (var x k) (var x k)))
    q.state;
  write "  }\n";
  each (fun k -> write "  memcpy(counts + %d, &count_%d, sizeof(vi));\n" (k * width) k);
  write "}\n"

(* Runs a sum's searches [search_lanes] at a time, for as long as there are that many, in the
   kernel for the best vectors this processor has (mori.h, D0139). *)
let float_search ctx (p : Float_search.plan) =
  let q = p.search and i = var p.counter and last = var p.last in
  let write fmt = pr ctx fmt in
  let id = ctx.next_static in
  ctx.next_static <- id + 1;
  let kernel macro suffix ~target ~width =
    Printf.bprintf ctx.statics "#if %s\n" macro;
    search_kernel ctx.statics q ~limit:p.limit
      ~name:(Printf.sprintf "search%d_%s" id suffix)
      ~target ~width;
    Printf.bprintf ctx.statics "#endif\n"
  in
  kernel "MORI_AVX2_SEARCH" "avx2" ~target:"__attribute__((target(\"avx2\"))) " ~width:4;
  kernel "MORI_WIDE_SEARCH" "wide" ~target:"" ~width:search_lanes;
  let scalar (op : Float_search.op) =
    match op with
    | Constant f -> double f
    | Convert v ->
        if v = p.counter then Printf.sprintf "(double)(%s + lane)" i else "(double)" ^ var v
    | Negate v -> "-" ^ var v
    | Binary (op, a, b) -> Printf.sprintf "%s %s %s" (var a) op (var b)
  in
  write "#if MORI_AVX2_SEARCH || MORI_WIDE_SEARCH\n";
  (* Unsigned distance avoids overflow even for a range spanning both signs.
     Leave its last iteration to the original loop, so i + lanes always fits. *)
  write
    "  while (MORI_CAN_SEARCH && %s < %s && (uint64_t)%s - (uint64_t)%s >= %d && calls->depth < \
     MORI_MAX_CALLS) {\n"
    i last last i search_lanes;
  write "    double in[%d][%d];\n    int64_t count[%d];\n" (List.length q.inputs) search_lanes
    search_lanes;
  write "    for (int lane = 0; lane < %d; lane++) {\n" search_lanes;
  List.iter (fun (x, op) -> write "      %s = %s;\n" (var x) (scalar op)) p.prepare;
  List.iteri (fun k (_, v) -> write "      in[%d][lane] = %s;\n" k (var v)) q.inputs;
  write "    }\n    MORI_SEARCH(search%d, in, count);\n" id;
  write "    for (int lane = 0; lane < %d; lane++) {\n" search_lanes;
  if p.ticks then (
    (* Retire the outer loop step, then the function entry and one tick per
       test, successful test included, with the call on the trace. *)
    write "      mori_tick();\n";
    write "      unsigned depth = mori_enter(calls, %s);\n" (site ctx (Some p.call_site));
    write "      mori_ticks(1 + (int32_t)count[lane] + (count[lane] < %d));\n" p.limit;
    write "      mori_leave(calls, depth);\n");
  write "      %s = mori_iadd(%s, count[lane], %s);\n" (var p.total) (var p.total) (site ctx p.site);
  write "      ++%s;\n    }\n" i;
  write "  }\n#endif\n"

(* Read several Int fields of a block with one tag test. The low bit survives
   the AND exactly when every field is small. Look through a few operations
   on plain integers, which can neither change the fields nor free the block.
   Both branches do the same arithmetic in order, including overflow checks. *)
let int_fields ctx f (target : Nir.var) (b : Nir.body) =
  let rec gather left fields writes (b : Nir.body) =
    let finish () =
      match fields with
      | [] | [ _ ] -> None
      | _ ->
          let writes = List.rev writes in
          pr ctx "  if (MORI_LIKELY(mori_is_small(%s))) {\n" (String.concat " & " fields);
          List.iter (fun write -> write true) writes;
          pr ctx "  } else {\n";
          List.iter (fun write -> write false) writes;
          pr ctx "  }\n";
          Some b
    in
    match b with
    | Let (x, e, tail) when left > 0 && is_int ctx x -> (
        let normal () = traced_expr ctx f x e in
        let arithmetic () = gather (left - 1) fields ((fun _ -> normal ()) :: writes) tail in
        match e with
        | Proj { target = y; index; double = false; borrow = _ } when y.id = target.id ->
            let field = Printf.sprintf "MORI_FIELDS(%s)[%d]" (var target) index in
            let read small =
              if small then assign ctx x (i64 (Printf.sprintf "mori_small_value(%s)" field))
              else normal ()
            in
            let fields = if List.mem field fields then fields else field :: fields in
            gather (left - 1) fields (read :: writes) tail
        | Lit (Int _) -> arithmetic ()
        | Prim { prim; args; site = _ }
          when List.mem_assoc prim.name int_arithmetic && List.for_all (is_int ctx) args ->
            arithmetic ()
        | Proj _ | Lit _ | Prim _ | Make _ | Update _ | Call _ | Apply _ | Closure _ | Fn_value _
        | Global _ | Captured _ | Vacate _ | Reset _ | Reuse _ ->
            finish ())
    | Let _ | Join _ | Jump _ | If _ | Switch _ | Return _ | Panic _ | Inc _ | Dec _ -> finish ()
  in
  gather 8 [] [] b

(* Amortize packing over several passes, limiting temporary storage to
   8 MiB. A bounds failure stays in the normal loop, at its original read.
   Scratch belongs to this process and holds no counted references. *)
let record_sweep ctx f (p : Record_loop.plan) ~leave =
  let write fmt = pr ctx fmt in
  let xs = var p.xs and n = var p.length and i = var p.index in
  let step = var p.counter and last = var p.last in
  let forms = [ p.form ] in
  let t = Loose.ctype ctx.loose forms and size = List.length p.form.held in
  let rec operation (op : Record_loop.op) =
    match op with
    | Read (x, index) -> write "  %s = records[%s].f%d;\n" (var x) i index
    | Compute (x, e) -> traced_expr ctx f x e
    | Bind assignments -> List.iter (fun (x, v) -> write "  %s = %s;\n" (var x) (var v)) assignments
    | Branch (cond, yes, no) ->
        write "  if (%s == MORI_TRUE) {\n" (var cond);
        List.iter operation yes;
        write "  } else {\n";
        List.iter operation no;
        write "  }\n"
    | Store v -> write "  records[%s] = %s;\n" i (var v)
  in
  Option.iter (fun (x, e) -> traced_expr ctx f x e) p.prepare;
  write
    "  if (%s > 0 && %s <= %d && %s <= mori_length(%s) && %s <= %s && (uint64_t)%s - (uint64_t)%s \
     >= 7) {\n"
    n n (1048576 / size) n xs step last last step;
  write "    _Static_assert(sizeof(%s) == %d * sizeof(mv), \"plain Int fields\");\n" t size;
  write "    mv scratch = mori_list_alloc((uint32_t)%s * %d);\n    MORI_BLOCK(scratch)->n = 0;\n" n
    size;
  write "    %s *records = (%s *)MORI_FIELDS(scratch);\n" t t;
  write "    for (int64_t k = 0; k < %s; ++k) {\n      mv b = MORI_FIELDS(%s)[k];\n" n xs;
  List.iteri
    (fun j _ -> write "      records[k].f%d = mori_unbox_int(MORI_FIELDS(b)[%d]);\n" j j)
    p.form.held;
  write "    }\n    for (;;) {\n      for (%s = 0; %s < %s; ++%s) {\n" i i n i;
  List.iter operation p.update;
  write "      }\n      if (%s == %s) break;\n      ++%s;\n    }\n" step last step;
  write "    for (int64_t k = 0; k < %s; ++k) %s = %s;\n" n xs
    (Loose.set ctx.loose forms ~xs ~k:"k" ~site:(site ctx p.site) "records[k]");
  write "    mori_drop(scratch);\n";
  leave p.exit;
  write "  }\n"

let rec body ctx (f : Nir.fn) targets copy (b : Nir.body) =
  let recur = body ctx f targets copy in
  match b with
  | Let (x, (Proj { target; index = _; double = false; borrow = _ } as e), rest)
    when is_int ctx x && rep ctx target = Nir.Boxed -> (
      match int_fields ctx f target b with
      | Some tail -> recur tail
      | None ->
          traced_expr ctx f x e;
          recur rest)
  | Let (x, e, rest) ->
      (match copy with
      | General p ->
          traced_expr ctx f x e;
          if Nir.Vars.mem x.id p.direct && leaves ctx p x e then pr ctx " A%d:;\n" x.id
      | Fast p -> if not (fast ctx p x e) then traced_expr ctx f x e
      | Plain -> traced_expr ctx f x e);
      recur rest
  | Join { label; body = first; handler; params } -> (
      Option.iter
        (fun (m, lo, last) ->
          pr ctx "  mori_map_reserve_loop(%s, %s, %s);\n" (var m) (var lo) (var last))
        (Counted_loop.map_insert ctx.reps label params first handler);
      recur first;
      match (copy, Hashtbl.find_opt ctx.plans label) with
      | Plain, Some p ->
          (* gcc guesses each `&&` of the precondition even odds, so without the hint it can
             judge the fast copy cold and skip the optimizations it exists for, such as
             keeping the last cell written in a register. *)
          pr ctx " L%d:;\n  if (MORI_LIKELY(%s)) {\n" label (precondition ctx p);
          Option.iter
            (fun (xs, stride, mask) ->
              pr ctx "    %s = mori_list_store_masked(%s, %s, %s, %s, %s);\n" (var p.counter)
                (var xs) (var p.counter) (var p.last) (int64_decimal stride) (int64_decimal mask))
            (Counted_loop.masked_store p params handler);
          pr ctx "    goto L%df;\n  }\n L%ds:;\n" label label;
          body ctx f targets (General p) handler;
          pr ctx " L%df:;\n" label;
          (* Give C the range of the parent before it computes either
             child. If the guess fails, run the original iteration. *)
          Option.iter
            (fun (d : Bounds.descent) ->
              pr ctx "  if ((uint64_t)%s >= mori_length(%s)) goto L%ds;\n" (var d.parent)
                (var d.list) label)
            p.descent;
          body ctx f targets (Fast p) handler
      | (Plain | General _ | Fast _), _ ->
          pr ctx " %s:;\n" (label_name copy label);
          if copy = Plain then
            Option.iter
              (fun p -> record_sweep ctx f p ~leave:recur)
              (Record_loop.find ~mentions ctx.reps label params handler);
          Option.iter
            (fun (xs, i, last) ->
              pr ctx "  %s = mori_list_append_range(%s, &%s, %s);\n" (var xs) (var xs) (var i)
                (var last))
            (Counted_loop.append ctx.reps label params handler);
          let blocked =
            match copy with
            | General _ | Fast _ -> Some "it is in a loop that goes through a list by position"
            | Plain when not ctx.can_speculate_floats ->
                Some "the program uses C functions, which could see Floats computed ahead of time"
            | Plain -> None
          in
          Option.iter
            (fun (found : Float_search.finding) ->
              ctx.searches <- found :: ctx.searches;
              Result.iter (float_search ctx) found.outcome)
            (Float_search.examine ~reps:ctx.reps ~find:(find_fn ctx) ~blocked label params handler);
          recur handler)
  | Jump { label; args = vs } ->
      let targets_of =
        if label = 0 then f.params
        else
          match List.assoc_opt label targets with
          | Some ps -> ps
          | None -> Ice.fail "Emit.body: a jump to label %d, which is not defined" label
      in
      if List.length targets_of <> List.length vs then
        Ice.fail "Emit.body: a jump to label %d with the wrong number of arguments" label;
      pr ctx "  {\n";
      List.iteri
        (fun i (p, v) ->
          let r = rep ctx p in
          pr ctx "    %s t%d = %s;\n" (ctype ctx r) i (passed ctx r v))
        (List.combine targets_of vs);
      List.iteri (fun i p -> pr ctx "    %s = t%d;\n" (var p) i) targets_of;
      pr ctx "  }\n  goto %s;\n" (label_name copy label)
  | If { cond; then_; else_ } ->
      pr ctx "  if (%s == MORI_TRUE) {\n" (var cond);
      recur then_;
      pr ctx "  } else {\n";
      recur else_;
      pr ctx "  }\n"
  | Switch { scrutinee; cases; default } ->
      let s = var scrutinee in
      let lit_test = lit_test ctx scrutinee in
      let tags =
        List.for_all
          (fun (t, _) -> match (t : Nir.test) with Tag _ -> true | Lit _ -> false)
          cases
      in
      if tags then begin
        let loose = Option.is_some (forms ctx scrutinee) in
        if loose then pr ctx "  switch (%s.tag) {\n" s
        else pr ctx "  switch (MORI_BLOCK(%s)->tag) {\n" s;
        List.iter
          (fun ((t : Nir.test), b) ->
            (match t with
            | Tag n ->
                if loose then Hashtbl.replace ctx.tags scrutinee.id n;
                pr ctx "  case %d: {\n" n
            | Lit _ -> Ice.fail "Emit.body: a switch mixes tags and literals");
            recur b;
            Hashtbl.remove ctx.tags scrutinee.id;
            pr ctx "  }\n")
          cases;
        (match default with
        | Some d ->
            pr ctx "  default: {\n";
            recur d;
            pr ctx "  }\n"
        | None -> pr ctx "  default: __builtin_unreachable();\n");
        pr ctx "  }\n"
      end
      else
        let rec chain = function
          | [] -> (
              match default with Some d -> recur d | None -> pr ctx "  __builtin_unreachable();\n")
          | ((t : Nir.test), b) :: rest ->
              (match t with
              | Lit l -> pr ctx "  if (%s) {\n" (lit_test l)
              | Tag _ -> Ice.fail "Emit.body: a switch mixes tags and literals");
              recur b;
              pr ctx "  } else {\n";
              chain rest;
              pr ctx "  }\n"
        in
        chain cases
  | Return x -> pr ctx "  return %s;\n" (passed ctx f.returns x)
  | Panic { message; site = at } ->
      pr ctx "  mori_panic(%s, %s);\n" (var message) (site ctx (Some at))
  | Inc (x, rest) ->
      (match forms ctx x with
      | Some forms -> pr ctx "  %s\n" (Loose.dup ctx.loose forms (var x))
      | None -> pr ctx "  mori_dup(%s);\n" (var x));
      recur rest
  | Dec (x, rest) ->
      (match forms ctx x with
      | Some forms -> pr ctx "  %s\n" (Loose.drop ctx.loose forms (var x))
      | None when Hashtbl.mem ctx.tokens x.id ->
          (* A value held as fields hands over no memory. Let C erase the
             empty token's release, including inside a recursive call. *)
          pr ctx "  if (%s) mori_token_free(%s);\n" (var x) (var x)
      | None -> pr ctx "  mori_drop(%s);\n" (var x));
      recur rest

(* Inline one level of the proven-safe body. This exposes base cases and
   overlapping subcalls to the C optimizer without expanding a whole tree. *)
let recursion ctx f (p : Recursion.plan) =
  let worker = fn_name f ^ "_recur" and step = fn_name f ^ "_step" in
  let param = var p.param in
  let rec emit callee (b : Recursion.body) =
    match b with
    | Let (x, e, rest) ->
        let rhs =
          match e with
          | Literal n -> int64_decimal n
          | Binary (op, a, b) -> Printf.sprintf "%s %s %s" (var a) op (var b)
          | Self arg -> Printf.sprintf "%s(%s)" callee (var arg)
        in
        pr ctx "  int64_t %s = %s;\n" (var x) rhs;
        emit callee rest
    | If_equal (cond, value, yes, no) ->
        pr ctx "  if (%s == %s) {\n" (var cond) (int64_decimal value);
        emit callee yes;
        pr ctx "  } else {\n";
        emit callee no;
        pr ctx "  }\n"
    | Return x -> pr ctx "  return %s;\n" (var x)
  in
  pr ctx "\nstatic int64_t %s(int64_t %s);\n" worker param;
  pr ctx "static inline int64_t %s(int64_t %s) {\n" step param;
  emit worker p.body;
  pr ctx "}\nstatic int64_t %s(int64_t %s) {\n" worker param;
  emit step p.body;
  pr ctx "}\n"

let fn ctx (f : Nir.fn) =
  let recursive = Recursion.plan ~reps:ctx.reps f in
  Option.iter (recursion ctx f) recursive;
  pr ctx "\n%s {\n" (signature ctx f);
  let plans = Bounds.fn ~reps:ctx.reps ~statics:ctx.statics_of f in
  let const_comparisons =
    List.fold_left (fun ids (p : Bounds.plan) -> Nir.Vars.union ids p.strings) Nir.Vars.empty plans
  in
  let json, text = Local_storage.select ~reps:ctx.reps ~const_comparisons f.body in
  ctx.local_json <- json;
  ctx.local_text <- text;
  if Option.is_some text then pr ctx "  mori_short_string text_space;\n";
  if Option.is_some ctx.local_json then pr ctx "  mori_json_space json_space;\n";
  let locals = List.sort_uniq (fun (a : Nir.var) b -> compare a.id b.id) (bound [] f.body) in
  List.iter (fun v -> pr ctx "  %s %s;\n" (ctype ctx (rep ctx v)) (var v)) locals;
  if traces f.body then pr ctx "  mori_trace *calls = &mori_calls;\n";
  Option.iter
    (fun (p : Recursion.plan) ->
      let n = var p.param in
      pr ctx "  if ((uint64_t)%s <= %d && calls->depth <= MORI_MAX_CALLS - (unsigned)%s)\n" n
        p.limit n;
      pr ctx "    return %s_recur(%s);\n" (fn_name f) n)
    recursive;
  (* A closure's own value is not always used, nor is a parameter that is borrowed or not
     counted, and a C compiler run with -Werror must not fail on C we wrote. *)
  Option.iter (fun self -> pr ctx "  (void)%s;\n" (var self)) f.self;
  List.iter (fun v -> if not (mentions v f.body) then pr ctx "  (void)%s;\n" (var v)) f.params;
  if restarts f.body then pr ctx " L0:;\n";
  Hashtbl.reset ctx.plans;
  List.iter (fun (p : Bounds.plan) -> Hashtbl.replace ctx.plans p.label p) plans;
  body ctx f (labels [] f.body) Plain f.body;
  pr ctx "}\n"

(** The C for [p], whose source was [file], and what became of each loop that adds up searches. *)

(** {1 C functions} *)

let c_type = Mori_core.C_abi.c_type

(* The C value of the Mori value [v], a C function's argument of type [t]. *)
let to_c (t : Mori_core.Ir.c_type) v =
  match t with
  | C_sized _ | C_int64 | C_int | C_uint | C_long | C_ulong | C_size ->
      Printf.sprintf "(%s)mori_c_integer(%s)" (c_type t) v
  | C_double -> Printf.sprintf "mori_float_value(%s)" v
  | C_float -> Printf.sprintf "(float)mori_float_value(%s)" v
  | C_bool -> Printf.sprintf "(%s == MORI_TRUE)" v
  | C_ptr -> Printf.sprintf "mori_c_pointer(%s)" v
  | C_struct s -> Printf.sprintf "%s_to_c(%s)" (Mori_core.C_abi.struct_type s) v
  | C_void -> Ice.fail "Emit.to_c: a C function parameter of type void"
  | C_bytes -> Ice.fail "Emit.to_c: a `var` Bytes is a block C writes, not a C value"
  | C_fn _ -> Ice.fail "Emit.to_c: a function C calls back is a trampoline, not a C value"

(* The Mori value of [r], a C function's result of type [t] other than void. *)
let of_c (t : Mori_core.Ir.c_type) r =
  match t with
  | C_sized s -> Printf.sprintf "mori_sized_new(%s, (int64_t)%s)" (which s) r
  | C_int64 -> Printf.sprintf "mori_int(%s)" r
  | C_int -> Printf.sprintf "mori_sized_new(MS_I32, %s)" r
  | C_uint -> Printf.sprintf "mori_sized_new(MS_U32, %s)" r
  | C_long -> Printf.sprintf "mori_c_long(%s)" r
  | C_ulong -> Printf.sprintf "mori_c_ulong(%s)" r
  | C_size -> Printf.sprintf "mori_c_size(%s)" r
  | C_double -> Printf.sprintf "mori_float_new(%s)" r
  | C_float -> Printf.sprintf "mori_float_new((double)%s)" r
  | C_bool -> Printf.sprintf "MORI_BOOL(%s)" r
  | C_ptr -> Printf.sprintf "mori_c_address(%s)" r
  | C_struct s -> Printf.sprintf "%s_of_c(%s)" (Mori_core.C_abi.struct_type s) r
  | C_void -> Ice.fail "Emit.of_c: a void result has no value"
  | C_bytes -> Ice.fail "Emit.of_c: C gives no Bytes"
  | C_fn _ -> Ice.fail "Emit.of_c: C gives no function"

(* C struct [s]'s declaration, and what converts a record to it and back (D0118). A record's
   fields are in declaration order, as the struct's are, and one that is a C double holds it
   as it is. Converting to C borrows the record;
   converting back makes a new one. *)
let c_struct b (s : Mori_core.Ir.c_struct) =
  let name = Mori_core.C_abi.struct_type s in
  Buffer.add_string b (Mori_core.C_abi.struct_declaration s);
  Printf.bprintf b "static %s %s_to_c(mv v) {\n  %s s;\n" name name name;
  let doubles = List.filter (Nir.holds_double ~float:true) (Mori_core.C_abi.float_positions s) in
  List.iteri
    (fun i (_, t) ->
      Printf.bprintf b "  s.f%d = %s;\n" i
        (if List.mem i doubles then Printf.sprintf "mori_double_field(v, %d)" i
         else to_c t (Printf.sprintf "MORI_FIELDS(v)[%d]" i)))
    s.fields;
  Printf.bprintf b "  return s;\n}\n";
  Printf.bprintf b "static mv %s_of_c(%s s) {\n  mv v = mori_make(MK_RECORD, %d, %d);\n" name name
    (snd (Loose.kind_and_tag (Record doubles)))
    (List.length s.fields);
  List.iteri
    (fun i (_, t) ->
      let field = Printf.sprintf "s.f%d" i in
      Printf.bprintf b "  MORI_FIELDS(v)[%d] = %s;\n" i
        (if List.mem i doubles then Printf.sprintf "mori_double_bits(%s)" field else of_c t field))
    s.fields;
  Printf.bprintf b "  return v;\n}\n"

(* The wrapper of `blocking fn` [x] (D0114). The process converts the arguments, which are Mori
   values, into a record of C values, and the result back from it; between the two the C call
   runs on the blocking pool, which touches no Mori value. The record is on the heap, since the
   process may stop waiting for the call before it returns, if its life ends. *)
(* {2 Wrappers}

   A wrapper converts each argument to its C type and the result back, borrowing each. A [var]
   parameter (D0120) is a local C writes through a pointer, or for a Bytes, which the wrapper
   owns, the data of a block C may write (mori_c_writable); the wrapper then gives a tuple of
   the result and what C wrote to each, in order, which Core stores back in the arguments'
   places. *)

type param = { a : string; p : Mori_core.Ir.c_param }

let is_var { p; _ } = p.var

(* What holds [var] parameter [q] for C: [where] says where the call's C values are, as
   ["v_"] for locals or ["c->"] for a blocking call's record. *)
let var_arg ~where { a; p } =
  match p.param_type with
  | C_bytes -> Printf.sprintf "%s%s" where a
  | C_sized _ | C_int64 | C_double | C_float | C_bool | C_int | C_uint | C_long | C_ulong | C_size
  | C_ptr | C_void | C_struct _ | C_fn _ ->
      Printf.sprintf "&%s%s" where a

(* The tuple of [r] and what C wrote to each [var] parameter, read from [where]. *)
let wrote b params ~where ~r =
  let vars = List.filter is_var params in
  Printf.bprintf b "  mv t = mori_make(MK_TUPLE, 0, %d);\n  MORI_FIELDS(t)[0] = %s;\n"
    (1 + List.length vars)
    r;
  List.iteri
    (fun i { a; p } ->
      Printf.bprintf b "  MORI_FIELDS(t)[%d] = %s;\n" (i + 1)
        (match p.param_type with
        | C_bytes -> "w_" ^ a
        | ( C_sized _ | C_int64 | C_double | C_float | C_bool | C_int | C_uint | C_long | C_ulong
          | C_size | C_ptr | C_void | C_struct _ | C_fn _ ) as t ->
            of_c t (where ^ a)))
    vars

(* Makes the block a [var] Bytes parameter's C writes, as [w_a]. *)
let writable b params =
  List.iter
    (fun { a; p } ->
      match p.param_type with
      | C_bytes when p.var -> Printf.bprintf b "  mv w_%s = mori_c_writable(%s);\n" a a
      | C_bytes | C_sized _ | C_int64 | C_double | C_float | C_bool | C_int | C_uint | C_long
      | C_ulong | C_size | C_ptr | C_void | C_struct _ | C_fn _ ->
          ())
    params

let bytes_data a = Printf.sprintf "(unsigned char *)mori_c_pointer(w_%s)" a

(* The wrapper of `blocking fn` [x] (D0114). The process converts the arguments, which are Mori
   values, into a record of C values, and the result back from it; between the two the C call
   runs on the blocking pool, or on the main thread for an actor kept there (D0115). The record
   holds a [var] parameter's memory (D0120). *)
let blocking_wrapper b (x : Mori_core.Ir.extern_fn) ~wrapper ~symbol params =
  let record = wrapper ^ "_call" in
  let result =
    match x.c_result with
    | C_void -> []
    | C_sized _ | C_int64 | C_double | C_float | C_bool | C_int | C_uint | C_long | C_ulong | C_size
    | C_ptr | C_struct _ | C_bytes | C_fn _ ->
        [ "  " ^ c_type x.c_result ^ " result;\n" ]
  in
  let fields =
    List.map
      (fun { a; p } ->
        match p.param_type with
        | C_bytes -> Printf.sprintf "  unsigned char *%s;\n" a
        | ( C_sized _ | C_int64 | C_double | C_float | C_bool | C_int | C_uint | C_long | C_ulong
          | C_size | C_ptr | C_void | C_struct _ | C_fn _ ) as t ->
            Printf.sprintf "  %s %s;\n" (c_type t) a)
      params
    @ result
  in
  Printf.bprintf b "typedef struct {\n%s} %s;\n"
    (match fields with [] -> "  char none;\n" | _ :: _ -> String.concat "" fields)
    record;
  let call =
    Printf.sprintf "%s(%s)" symbol
      (String.concat ", "
         (List.map (fun q -> if is_var q then var_arg ~where:"c->" q else "c->" ^ q.a) params))
  in
  Printf.bprintf b "static void %s_run(void *data) {\n  %s *c = data;\n  (void)c;\n  %s;\n}\n"
    wrapper record
    (match result with [] -> call | _ :: _ -> "c->result = " ^ call);
  Printf.bprintf b "static mv %s(%s) {\n" wrapper
    (match params with
    | [] -> "void"
    | _ -> String.concat ", " (List.map (fun { a; _ } -> "mv " ^ a) params));
  writable b params;
  Printf.bprintf b "  %s *c = mori_c_call_new(sizeof *c);\n" record;
  List.iter
    (fun { a; p } ->
      match p.param_type with
      | C_bytes -> Printf.bprintf b "  c->%s = %s;\n" a (bytes_data a)
      | ( C_sized _ | C_int64 | C_double | C_float | C_bool | C_int | C_uint | C_long | C_ulong
        | C_size | C_ptr | C_void | C_struct _ | C_fn _ ) as t ->
          Printf.bprintf b "  c->%s = %s;\n" a (to_c t a))
    params;
  Printf.bprintf b "  mori_c_blocking(%s_run, c);\n" wrapper;
  let r =
    match x.c_result with
    | C_void -> "MORI_UNIT"
    | C_sized _ | C_int64 | C_double | C_float | C_bool | C_int | C_uint | C_long | C_ulong | C_size
    | C_ptr | C_struct _ | C_bytes | C_fn _ ->
        of_c x.c_result "c->result"
  in
  Printf.bprintf b "  mv r = %s;\n" r;
  if List.exists is_var params then begin
    wrote b params ~where:"c->" ~r:"r";
    Printf.bprintf b "  mori_c_call_free(c);\n  return t;\n}\n"
  end
  else Printf.bprintf b "  mori_c_call_free(c);\n  return r;\n}\n"

(* {2 Callbacks}

   C calls back a Mori function through a trampoline, one for each function parameter of each
   C function, which finds the call's frame by the wrapper's id and runs the function the
   wrapper put there (rt_callback.c, D0121). The trampoline gives C a zeroed result after a
   crash, which jumps back to it, and for each callback of the call after that. *)

let callback_id wrapper = wrapper ^ "_id"
let trampoline wrapper i = Printf.sprintf "%s_cb%d" wrapper i

(* The trampoline of the [k]th function parameter, the [i]th parameter, of [wrapper]. *)
let callback b ~wrapper i k (f : Mori_core.Ir.c_fn) =
  let args = List.mapi (fun j t -> (Printf.sprintf "x%d" j, t)) f.fn_params in
  let void =
    match f.fn_result with
    | C_void -> true
    | C_sized _ | C_int64 | C_double | C_float | C_bool | C_int | C_uint | C_long | C_ulong | C_size
    | C_ptr | C_struct _ | C_bytes | C_fn _ ->
        false
  in
  let zero = if void then "return;" else Printf.sprintf "return (%s){0};" (c_type f.fn_result) in
  Printf.bprintf b "static %s %s(%s) {\n" (c_type f.fn_result) (trampoline wrapper i)
    (match args with
    | [] -> "void"
    | _ -> String.concat ", " (List.map (fun (x, t) -> c_type t ^ " " ^ x) args));
  Printf.bprintf b "  mori_c_frame *f = mori_c_frame_of(&%s);\n" (callback_id wrapper);
  Printf.bprintf b "  if (f->crashed) %s\n  mori_c_callback cb;\n  if (setjmp(cb.jump) != 0) %s\n"
    zero zero;
  Printf.bprintf b "  mori_c_callback_enter(&cb, f);\n";
  let apply =
    Printf.sprintf "((mv (*)(%s))MORI_CODE(f->fns[%d]))(%s)"
      (String.concat ", " (List.init (1 + List.length args) (fun _ -> "mv")))
      k
      (String.concat ", " (Printf.sprintf "f->fns[%d]" k :: List.map (fun (x, t) -> of_c t x) args))
  in
  if void then Printf.bprintf b "  mori_drop(%s);\n  mori_c_callback_leave(&cb);\n}\n" apply
  else
    Printf.bprintf b
      "  mv r = %s;\n  %s c = %s;\n  mori_drop(r);\n  mori_c_callback_leave(&cb);\n  return c;\n}\n"
      apply (c_type f.fn_result) (to_c f.fn_result "r")

(* The function parameters among [params], each with its parameter's index. *)
let functions params =
  List.concat
    (List.mapi
       (fun i { p; _ } ->
         match p.param_type with
         | C_fn f -> [ (i, f) ]
         | C_sized _ | C_int64 | C_double | C_float | C_bool | C_int | C_uint | C_long | C_ulong
         | C_size | C_ptr | C_void | C_struct _ | C_bytes ->
             [])
       params)

(* The C argument for parameter [q], the [i]th, of a plain wrapper. *)
let argument ~wrapper i ({ a; p } as q) =
  match p.param_type with
  | C_bytes -> bytes_data a
  | C_fn _ -> trampoline wrapper i
  | ( C_sized _ | C_int64 | C_double | C_float | C_bool | C_int | C_uint | C_long | C_ulong | C_size
    | C_ptr | C_void | C_struct _ ) as t ->
      if p.var then var_arg ~where:"v_" q else to_c t a

(* C function [x]'s declaration, bound to its symbol, and the wrapper the program calls it
   through (Nir.c_wrapper), which takes and gives Mori values and borrows its arguments. *)
let c_function b (x : Mori_core.Ir.extern_fn) =
  let wrapper = Nir.c_wrapper x in
  let symbol = wrapper ^ "_symbol" in
  let params = List.mapi (fun i p -> { a = Printf.sprintf "a%d" i; p }) x.c_params in
  Printf.bprintf b "/* `%s`, from %s (D0054%s). */\n%s\n" x.c_name
    (match x.library with Some l -> Printf.sprintf "the library `%s`" l | None -> "the C library")
    (if x.blocking then ", run on the blocking pool" else "")
    (Mori_core.C_abi.declaration ~name:symbol x);
  let fns = functions params in
  if fns <> [] then begin
    Printf.bprintf b "static const char %s = 0;\n" (callback_id wrapper);
    List.iteri (fun k (i, f) -> callback b ~wrapper i k f) fns
  end;
  if x.blocking then blocking_wrapper b x ~wrapper ~symbol params
  else begin
    Printf.bprintf b "static mv %s(%s) {\n" wrapper
      (match params with
      | [] -> "void"
      | _ -> String.concat ", " (List.map (fun { a; _ } -> "mv " ^ a) params));
    writable b params;
    List.iter
      (fun { a; p } ->
        match p.param_type with
        | C_bytes | C_fn _ -> ()
        | ( C_sized _ | C_int64 | C_double | C_float | C_bool | C_int | C_uint | C_long | C_ulong
          | C_size | C_ptr | C_void | C_struct _ ) as t ->
            if p.var then Printf.bprintf b "  %s v_%s = %s;\n" (c_type t) a (to_c t a))
      params;
    if fns <> [] then
      Printf.bprintf b
        "  const mv fns[%d] = {%s};\n  mori_c_frame frame;\n  mori_c_enter(&frame, &%s, fns);\n"
        (List.length fns)
        (String.concat ", " (List.map (fun (i, _) -> (List.nth params i).a) fns))
        (callback_id wrapper);
    let call =
      Printf.sprintf "%s(%s)" symbol
        (String.concat ", " (List.mapi (fun i q -> argument ~wrapper i q) params))
    in
    let r =
      match x.c_result with
      | C_void -> None
      | C_sized _ | C_int64 | C_double | C_float | C_bool | C_int | C_uint | C_long | C_ulong
      | C_size | C_ptr | C_struct _ | C_bytes | C_fn _ ->
          Some (of_c x.c_result call)
    in
    match (r, fns, List.exists is_var params) with
    | None, [], false -> Printf.bprintf b "  %s;\n  return MORI_UNIT;\n}\n" call
    | Some r, [], false -> Printf.bprintf b "  return %s;\n}\n" r
    | _, _, vars ->
        (match r with
        | None -> Printf.bprintf b "  %s;\n  mv r = MORI_UNIT;\n" call
        | Some r -> Printf.bprintf b "  mv r = %s;\n" r);
        if fns <> [] then Printf.bprintf b "  mori_c_leave(&frame);\n";
        if vars then begin
          wrote b params ~where:"v_" ~r:"r";
          Printf.bprintf b "  return t;\n}\n"
        end
        else Printf.bprintf b "  return r;\n}\n"
  end

(* Pointer function [f] (D0118), which borrows its argument as a C function's wrapper does. A
   struct's copy is a Bytes block, so the pointer holds it, and `mori_c_pointer` finds its data,
   eight-byte aligned as the block's header is. A read copies the bytes, which may lie anywhere. *)
let pointer_fn b (f : Mori_core.Ir.pointer_fn) =
  let name = Nir.pointer_fn_name f in
  match f.op with
  | Copy_struct s ->
      let t = Mori_core.C_abi.struct_type s in
      Printf.bprintf b
        "/* `%s.ptr()` (D0118). */\n\
         static mv %s(mv v) {\n\
        \  %s s = %s;\n\
        \  return mori_bytes_new((const char *)&s, sizeof s);\n\
         }\n"
        s.struct_name name t (to_c (C_struct s) "v")
  | Read t ->
      Printf.bprintf b
        "/* `p.read()` of a `%s` (D0118). */\n\
         static mv %s(mv p) {\n\
        \  %s x;\n\
        \  memcpy(&x, mori_c_pointer(p), sizeof x);\n\
        \  return %s;\n\
         }\n"
        (c_type t) name (c_type t) (of_c t "x")

let program ~file (p : Nir.program) =
  let p = { p with fns = Countdown.functions ~reps:p.reps ~mentions p.fns } in
  let ctx =
    {
      out = Buffer.create 65536;
      statics = Buffer.create 4096;
      next_static = 0;
      sites = Hashtbl.create 64;
      runtime_entry = (if p.runs_main then Some p.entry else None);
      fns = Hashtbl.create 64;
      values = Hashtbl.create 8;
      globals = Hashtbl.create 16;
      reps = p.reps;
      statics_of = p.statics;
      block_lits = Hashtbl.create 16;
      tokens = Hashtbl.create 16;
      plans = Hashtbl.create 8;
      loose = Loose.create ();
      tags = Hashtbl.create 16;
      can_speculate_floats = p.externs = [] && p.pointer_fns = [];
      searches = [];
      local_json = None;
      local_text = None;
    }
  in
  List.iter (fun (g : Nir.global) -> Hashtbl.replace ctx.globals g.gindex g) p.globals;
  List.iter (fun (f : Nir.fn) -> Hashtbl.replace ctx.fns f.index f) p.fns;
  List.iter (fn ctx) p.fns;
  let signatures = List.map (signature ctx) p.fns in
  let b = Buffer.create (Buffer.length ctx.out + 8192) in
  Printf.bprintf b
    "/* Generated by `mori build` from %s. */\n\n#include \"mori.h\"\n#include <math.h>\n\n" file;
  Buffer.add_buffer b ctx.loose.out;
  List.iter (Printf.bprintf b "%s;\n") signatures;
  Buffer.add_char b '\n';
  List.iter (c_struct b) Mori_core.C_abi.(structs (types p.externs p.pointer_fns));
  List.iter (c_function b) p.externs;
  List.iter (pointer_fn b) p.pointer_fns;
  List.iter
    (fun (g : Nir.global) ->
      Printf.bprintf b "static mori_global global%d;\n#define init%d %s\n" g.gindex g.gindex
        (fn_name (find_fn ctx g.init)))
    p.globals;
  Buffer.add_buffer b ctx.statics;
  Buffer.add_buffer b ctx.out;
  Printf.bprintf b "\nstatic void release_globals(void) {\n";
  List.iter
    (fun (g : Nir.global) -> Printf.bprintf b "  mori_global_release(&global%d);\n" g.gindex)
    p.globals;
  Printf.bprintf b
    "}\n\nint main(int argc, char **argv) {\n  mori_start(argc, argv, %s, release_globals);\n}\n"
    (fn_name (find_fn ctx p.entry));
  (Buffer.contents b, List.rev ctx.searches)
