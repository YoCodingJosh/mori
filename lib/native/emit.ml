(* Nir to C. A function becomes a C function whose variables are declared at its top; a
   join point becomes a label after the code that jumps to it, and a jump assigns the
   label's parameters, through temporaries since an argument may be another parameter,
   then jumps with `goto`. Label 0 is the function's start, for a self tail call.

   Literals are static blocks, whose count of 0 means they are never counted or freed
   (mori.h). Every crash site is a static string, so a crash says where it happened. *)

open Mori_diag

type ctx = {
  out : Buffer.t;  (** the functions' definitions *)
  statics : Buffer.t;  (** literals, sites and globals *)
  mutable next_static : int;
  sites : (string, string) Hashtbl.t;  (** each crash site's C name *)
  fns : (int, Nir.fn) Hashtbl.t;
  values : (int, unit) Hashtbl.t;  (** the functions used as values *)
  globals : (int, Nir.global) Hashtbl.t;
}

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
let c_string s =
  let b = Buffer.create (String.length s + 2) in
  Buffer.add_char b '"';
  String.iter
    (fun c ->
      match c with
      | ' ' .. '~' when c <> '"' && c <> '\\' && c <> '?' -> Buffer.add_char b c
      | _ -> Printf.bprintf b "\\%03o" (Char.code c))
    s;
  Buffer.add_char b '"';
  Buffer.contents b

let int64 n = Printf.sprintf "(int64_t)UINT64_C(0x%Lx)" n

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

let sized_index : Mori_core.Ir.sized -> int = function
  | I8 -> 0
  | I16 -> 1
  | I32 -> 2
  | U8 -> 3
  | U16 -> 4
  | U32 -> 5
  | U64 -> 6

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
          Printf.sprintf "static mori_int64 %s = {{0, MK_SIZED, %d, 0, 0, 0}, %s};" name
            (sized_index s) (int64 n))
  | Float f ->
      let text =
        if Float.is_nan f then "NAN"
        else if Float.is_finite f then Printf.sprintf "%h" f
        else if f > 0.0 then "INFINITY"
        else "-INFINITY"
      in
      block (fun name ->
          Printf.sprintf "static mori_float %s = {{0, MK_FLOAT, 0, 0, 0, 0}, %s};" name text)
  | String s ->
      block (fun name ->
          Printf.sprintf
            "static struct { mori_block h; size_t len; char data[%d]; } %s = {{0, MK_STRING, 0, 0, \
             0, 0}, %d, %s};"
            (String.length s + 1)
            name (String.length s) (c_string s))

let args vs = String.concat ", " (List.map var vs)

(* A function's C parameter list: a closure's own value first. *)
let params (f : Nir.fn) =
  let all = Option.to_list f.self @ f.params in
  if all = [] then "void" else String.concat ", " (List.map (fun v -> "mv " ^ var v) all)

let signature (f : Nir.fn) = Printf.sprintf "static mv %s(%s)" (fn_name f) (params f)

(* The static closure for a top-level function used as a value, and its code, which passes
   the arguments on. *)
let fn_value ctx index =
  let f = find_fn ctx index in
  let name = Printf.sprintf "closure%d" index in
  if not (Hashtbl.mem ctx.values index) then begin
    Hashtbl.replace ctx.values index ();
    let ps = List.mapi (fun i _ -> Printf.sprintf "mv a%d" i) f.params in
    let pass = List.mapi (fun i _ -> Printf.sprintf "a%d" i) f.params in
    Printf.bprintf ctx.statics
      "static mv %s_code(%s) { (void)self; return %s(%s); }\n\
       static struct { mori_block h; void *code; } %s = {{0, MK_CLOSURE, 0, 0, 1, 0}, (void \
       *)%s_code};\n"
      name
      (String.concat ", " ("mv self" :: ps))
      (fn_name f) (String.concat ", " pass) name name
  end;
  Printf.sprintf "MORI_VALUE(&%s)" name

let expr ctx (self : Nir.var option) x (e : Nir.expr) =
  let x = var x in
  match e with
  | Lit l -> pr ctx "  %s = %s;\n" x (lit ctx l)
  | Make { shape = Con tag; args = [] } -> pr ctx "  %s = mori_nullary(%d);\n" x tag
  | Make { shape; args = vs } ->
      let kind, tag =
        match shape with
        | Con t -> ("MK_CON", t)
        | Record -> ("MK_RECORD", 0)
        | Tuple -> ("MK_TUPLE", 0)
      in
      pr ctx "  %s = mori_make(%s, %d, %d);\n" x kind tag (List.length vs);
      List.iteri (fun i v -> pr ctx "  MORI_FIELDS(%s)[%d] = %s;\n" x i (var v)) vs
  | Proj { target; index; borrow } ->
      pr ctx "  %s = MORI_FIELDS(%s)[%d];\n" x (var target) index;
      if not borrow then pr ctx "  mori_dup(%s);\n" x
  | Update { target; index; value } ->
      pr ctx "  %s = mori_update(%s, %d, %s);\n" x (var target) index (var value)
  | Call { fn; args = vs } -> pr ctx "  %s = %s(%s);\n" x (fn_name (find_fn ctx fn)) (args vs)
  | Apply { closure; args = vs } ->
      let types = String.concat ", " (List.init (List.length vs + 1) (fun _ -> "mv")) in
      pr ctx "  %s = ((mv (*)(%s))MORI_CODE(%s))(%s);\n" x types (var closure)
        (args (closure :: vs))
  | Closure { fn; captured } ->
      pr ctx "  %s = mori_closure((void *)%s, %d);\n" x
        (fn_name (find_fn ctx fn))
        (List.length captured);
      List.iteri (fun i v -> pr ctx "  MORI_FIELDS(%s)[%d] = %s;\n" x (i + 1) (var v)) captured
  | Fn_value fn -> pr ctx "  %s = %s;\n" x (fn_value ctx fn)
  | Prim { prim; args = vs; site = at } ->
      let given =
        if prim.variadic then
          match vs with
          | [] -> [ "0"; "NULL" ]
          | _ -> [ string_of_int (List.length vs); Printf.sprintf "(const mv[]){%s}" (args vs) ]
        else List.map var vs
      in
      let given = if prim.site then given @ [ site ctx at ] else given in
      pr ctx "  %s = %s(%s);\n" x prim.c (String.concat ", " given)
  | Global g ->
      let name = (Hashtbl.find ctx.globals g).gname in
      (* Borrowed (Rc): the global's cell holds its value until the program ends. *)
      pr ctx "  %s = mori_global_get(&global%d, init%d, %s);\n" x g g (c_string name)
  | Captured i -> (
      match self with
      | Some s -> pr ctx "  %s = MORI_FIELDS(%s)[%d];\n" x (var s) (i + 1)
      | None -> Ice.fail "Emit.expr: a captured value outside a closure's code")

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

let lit_test ctx s (l : Nir.lit) =
  match l with
  | Bool true -> Printf.sprintf "%s == MORI_TRUE" s
  | Bool false -> Printf.sprintf "%s == MORI_FALSE" s
  | Int _ | Unit -> Printf.sprintf "%s == %s" s (lit ctx l)
  | Sized _ | Float _ | String _ -> Printf.sprintf "mori_equal(%s, %s)" s (lit ctx l)

let rec body ctx (f : Nir.fn) targets (b : Nir.body) =
  let recur = body ctx f targets in
  match b with
  | Let (x, e, rest) ->
      expr ctx f.self x e;
      recur rest
  | Join { label; body = first; handler; params = _ } ->
      recur first;
      pr ctx " L%d:;\n" label;
      recur handler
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
      List.iteri (fun i v -> pr ctx "    mv t%d = %s;\n" i (var v)) vs;
      List.iteri (fun i p -> pr ctx "    %s = t%d;\n" (var p) i) targets_of;
      pr ctx "  }\n  goto L%d;\n" label
  | If { cond; then_; else_ } ->
      pr ctx "  if (%s == MORI_TRUE) {\n" (var cond);
      recur then_;
      pr ctx "  } else {\n";
      recur else_;
      pr ctx "  }\n"
  | Switch { scrutinee; cases; default } ->
      let s = var scrutinee in
      let tags =
        List.for_all
          (fun (t, _) -> match (t : Nir.test) with Tag _ -> true | Lit _ -> false)
          cases
      in
      if tags then begin
        pr ctx "  switch (MORI_BLOCK(%s)->tag) {\n" s;
        List.iter
          (fun ((t : Nir.test), b) ->
            (match t with
            | Tag n -> pr ctx "  case %d: {\n" n
            | Lit _ -> Ice.fail "Emit.body: a switch mixes tags and literals");
            recur b;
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
              | Lit l -> pr ctx "  if (%s) {\n" (lit_test ctx s l)
              | Tag _ -> Ice.fail "Emit.body: a switch mixes tags and literals");
              recur b;
              pr ctx "  } else {\n";
              chain rest;
              pr ctx "  }\n"
        in
        chain cases
  | Return x -> pr ctx "  return %s;\n" (var x)
  | Panic { message; site = at } ->
      pr ctx "  mori_panic(%s, %s);\n" (var message) (site ctx (Some at))
  | Inc (x, rest) ->
      pr ctx "  mori_dup(%s);\n" (var x);
      recur rest
  | Dec (x, rest) ->
      pr ctx "  mori_drop(%s);\n" (var x);
      recur rest

let fn ctx (f : Nir.fn) =
  pr ctx "\n%s {\n" (signature f);
  let locals = List.sort_uniq (fun (a : Nir.var) b -> compare a.id b.id) (bound [] f.body) in
  List.iter (fun v -> pr ctx "  mv %s;\n" (var v)) locals;
  (* Neither is always used, and a C compiler run with -Werror must not fail on C we wrote. *)
  Option.iter (fun self -> pr ctx "  (void)%s;\n" (var self)) f.self;
  if restarts f.body then pr ctx " L0:;\n";
  body ctx f (labels [] f.body) f.body;
  pr ctx "}\n"

(** The C for [p], whose source was [file]. *)
let program ~file (p : Nir.program) =
  let ctx =
    {
      out = Buffer.create 65536;
      statics = Buffer.create 4096;
      next_static = 0;
      sites = Hashtbl.create 64;
      fns = Hashtbl.create 64;
      values = Hashtbl.create 8;
      globals = Hashtbl.create 16;
    }
  in
  List.iter (fun (g : Nir.global) -> Hashtbl.replace ctx.globals g.gindex g) p.globals;
  List.iter (fun (f : Nir.fn) -> Hashtbl.replace ctx.fns f.index f) p.fns;
  List.iter (fn ctx) p.fns;
  let b = Buffer.create (Buffer.length ctx.out + 8192) in
  Printf.bprintf b
    "/* Generated by `mori build` from %s. */\n\n#include \"mori.h\"\n#include <math.h>\n\n" file;
  List.iter (fun (f : Nir.fn) -> Printf.bprintf b "%s;\n" (signature f)) p.fns;
  Buffer.add_char b '\n';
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
  Buffer.contents b
