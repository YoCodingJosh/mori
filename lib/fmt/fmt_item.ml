(* Items (grammar §4), their members, and imports. *)

open Mori_syntax
open Ast
open Doc
module L = Layout
module Tr = Trivia
module Ty = Fmt_type
module E = Fmt_expr

(** {1 Parameters and functions} *)

let label = function Label n -> text (n.text ^ " ") | No_label _ -> text "_ "

let param ctx (p : param) =
  match p.param with
  | Self_param { var_ = false } -> text "self"
  | Self_param { var_ = true } -> text "var self"
  | Param { var_; label = l; name; annot } ->
      let var_ = match var_ with Some _ -> text "var " | None -> empty in
      let l = match l with Some l -> label l | None -> empty in
      var_ ^^ l ^^ Leaf.name name ^^ text ": " ^^ Ty.type_ ctx annot

(** [(a: A, b: B)], opening at the first `(` from [offset]. A list too long for one line puts each
    parameter on its own line, with a trailing comma (grammar §4). *)
let params ctx ~from (ps : param list) =
  let lparen = Tr.find_from ctx from (Punct Lparen) in
  let last = match List.rev ps with p :: _ -> p.span.stop | [] -> lparen.span.stop in
  L.delimited ctx ~opener:"(" ~closer:")" ~stop:(Tr.closer_from ctx last)
    (List.map (fun (p : param) -> L.item p.span (fun () -> param ctx p)) ps)

let result ctx = function Some t -> text " -> " ^^ Ty.type_ ctx t | None -> empty

let fn_name = function
  | Fn_plain n -> Leaf.name n
  | Fn_in_type { type_name; name } -> text (type_name.text ^ "." ^ name.text)
  | Fn_sigil n -> text ("~" ^ n.text)

let fn_name_stop = function Fn_plain n | Fn_in_type { name = n; _ } | Fn_sigil n -> n.span.stop

(* A signature too long for one line breaks its parameters before anything after them,
   so `) -> Result[...] {` stays together. *)
let signature head params result =
  alt [ head ^^ params ^^ result; head ^^ force_break params ^^ result ]

let fn_def ctx (f : fn_def) =
  let name = fn_name f.fn_name in
  let type_params = Ty.type_params ctx f.type_params in
  let params = params ctx ~from:(fn_name_stop f.fn_name) f.params in
  let result = result ctx f.result in
  let body = match f.fn_body with Some b -> text " " ^^ E.broken_body ctx b | None -> empty in
  let symbol =
    match f.c_symbol with Some (_, span) -> text " = " ^^ text (Tr.slice ctx span) | None -> empty
  in
  let head =
    (if f.comptime then text "comptime " else empty)
    ^^ (match f.blocking with Some _ -> text "blocking " | None -> empty)
    ^^ text "fn " ^^ name ^^ type_params
  in
  signature head params (result ^^ symbol) ^^ body

(** {1 Types} *)

let variant_field ctx (f : variant_field) =
  let t = Ty.type_ ctx f.field_type in
  match f.field_label with Some l -> text (l.text ^ ": ") ^^ t | None -> t

let variant ctx (v : variant) =
  let fields =
    match v.fields with
    | [] -> empty
    | fields ->
        L.delimited ctx ~opener:"(" ~closer:")" ~stop:(v.span.stop - 1)
          (List.map
             (fun (f : variant_field) -> L.item f.span (fun () -> variant_field ctx f))
             fields)
  in
  text "| " ^^ Leaf.name v.variant_name ^^ fields

let derives ctx (names : name list) =
  match names with
  | [] -> empty
  | names ->
      let last = List.nth names (List.length names - 1) in
      text "derive"
      ^^ L.delimited ctx ~opener:"(" ~closer:")"
           ~stop:(Tr.closer_from ctx last.span.stop)
           (List.map (fun (n : name) -> L.item n.span (fun () -> Leaf.name n)) names)

(* Where the `derive` after a type body starts, or [stop], where the type ends. *)
let derive_start ctx ~stop ~after = function
  | [] -> stop
  | _ :: _ -> (Tr.find_from ctx after (Keyword Derive)).span.start

(* A type that ends at [stop]: an item, or a C struct in an extern block (D0118). *)
let type_def ctx ~stop { opaque; type_name; type_params; type_body; derives = ds; c_struct = _ } =
  let head =
    let tps = Ty.type_params ctx type_params in
    (if opaque then text "opaque " else empty) ^^ text "type " ^^ Leaf.name type_name ^^ tps
  in
  match type_body with
  | Variants vs ->
      (* One variant per line, and a `derive` on a line of its own after them. *)
      let after = match List.rev vs with v :: _ -> v.span.stop | [] -> type_name.span.stop in
      let stop = derive_start ctx ~stop ~after ds in
      let opening, variants =
        L.sequence ctx ~stop
          (List.map (fun (v : variant) -> L.item v.span (fun () -> variant ctx v)) vs)
      in
      let ds = derives ctx ds in
      head ^^ text " =" ^^ opening
      ^^ nest 2 (hardline ^^ variants ^^ if is_empty ds then empty else hardline ^^ ds)
  | Record fields ->
      let lbrace = Tr.find_from ctx type_name.span.stop (Punct Lbrace) in
      let last = match List.rev fields with f :: _ -> f.span.stop | [] -> lbrace.span.stop in
      let body =
        L.delimited ctx ~padded:true ~opener:"{" ~closer:"}" ~stop:(Tr.closer_from ctx last)
          (List.map
             (fun (f : record_field) ->
               L.item f.span (fun () ->
                   Leaf.name f.field_name ^^ text ": " ^^ Ty.type_ ctx f.field_type))
             fields)
      in
      let ds = derives ctx ds in
      head ^^ text " = " ^^ body ^^ if is_empty ds then empty else text " " ^^ ds
  | Alias target ->
      let target = Ty.type_ ctx target in
      let ds = derives ctx ds in
      head ^^ text " = " ^^ target ^^ if is_empty ds then empty else text " " ^^ ds
  | Built_in -> head

(** {1 Members} *)

let member ctx (m : member) =
  let pub = match m.pub with Some _ -> text "pub " | None -> empty in
  let doc =
    match m.member with
    | M_fn f -> fn_def ctx f
    | M_handler { handler_name; params = ps; result = r; body } ->
        let ps = params ctx ~from:handler_name.span.stop ps in
        let r = result ctx r in
        let body = match body with Some b -> text " " ^^ E.broken_body ctx b | None -> empty in
        signature (text "on " ^^ Leaf.name handler_name) ps r ^^ body
    | M_state { state_name; annot; init } ->
        let annot = Ty.type_ ctx annot in
        let init = E.expr ctx init in
        text "state " ^^ Leaf.name state_name ^^ text ": " ^^ annot ^^ text " = " ^^ init
    | M_type t -> type_def ctx ~stop:m.span.stop t
    | M_error -> Leaf.ice "Fmt_item.member: a member with a syntax error"
  in
  pub ^^ doc

(* The braces of a protocol, impl, derive, extension, actor or extern block, which
   close at [stop]. *)
let members ctx ~stop ms =
  L.broken_braces
    (L.sequence ctx ~stop
       (List.map (fun (m : member) -> L.item m.span (fun () -> member ctx m)) ms))

(** {1 Items} *)

let protocols ctx = function
  | [] -> empty
  | qs ->
      text ": "
      ^^ join (text ", ")
           (List.map
              (fun (q : qualified) ->
                let c = L.inline_comments ctx q.span.start in
                c ^^ Leaf.qualified q)
              qs)

let item ctx (item : item) =
  let pub = match item.pub with Some _ -> text "pub " | None -> empty in
  let closer = item.span.stop - 1 in
  let doc =
    match item.item with
    | I_fn f -> fn_def ctx f
    | I_type t -> type_def ctx ~stop:item.span.stop t
    | I_protocol { protocol_name; type_params; members = ms } ->
        let tps = Ty.type_params ctx type_params in
        let ms = members ctx ~stop:closer ms in
        text "protocol " ^^ Leaf.name protocol_name ^^ tps ^^ text " " ^^ ms
    | I_impl { protocol; target; members = ms } ->
        let protocol = Ty.type_ ctx protocol in
        let target = Ty.type_ ctx target in
        let ms = members ctx ~stop:closer ms in
        text "impl " ^^ protocol ^^ text " for " ^^ target ^^ text " " ^^ ms
    | I_derive { derived; target; members = ms } ->
        let ms = members ctx ~stop:closer ms in
        text "derive " ^^ Leaf.name derived ^^ text " for " ^^ Leaf.name target ^^ text " " ^^ ms
    | I_extend { extended; members = ms } ->
        let extended = Ty.type_ ctx extended in
        let ms = members ctx ~stop:closer ms in
        text "extend " ^^ extended ^^ text " " ^^ ms
    | I_actor { actor_name; header; protocols = ps; members = ms } ->
        let header =
          match header with Some h -> params ctx ~from:actor_name.span.stop h | None -> empty
        in
        let ps = protocols ctx ps in
        let ms = members ctx ~stop:closer ms in
        text "actor " ^^ Leaf.name actor_name ^^ header ^^ ps ^^ text " " ^^ ms
    | I_test { name_span; test_body; _ } ->
        let body = E.broken_body ctx test_body in
        text "test " ^^ text (Tr.slice ctx name_span) ^^ text " " ^^ body
    | I_const { const_owner; const_name; annot; value } ->
        let annot = E.annotation ctx annot in
        let value = match value with Some v -> text " = " ^^ E.expr ctx v | None -> empty in
        let owner = match const_owner with Some o -> text (o.text ^ ".") | None -> empty in
        text "const " ^^ owner ^^ Leaf.name const_name ^^ annot ^^ value
    | I_extern { library; functions; _ } ->
        (* The tree keeps the ABI and library as text; their tokens give the source. *)
        let extern = Tr.find_from ctx item.span.start (Keyword Extern) in
        let abi = Tr.token_from ctx extern.span.stop in
        let library =
          match library with
          | Some _ ->
              let from = Tr.token_from ctx abi.span.stop in
              let lib = Tr.token_from ctx from.span.stop in
              text " from " ^^ text (Tr.slice ctx lib.span)
          | None -> empty
        in
        let ms = members ctx ~stop:closer functions in
        text "extern " ^^ text (Tr.slice ctx abi.span) ^^ library ^^ text " " ^^ ms
    | I_error -> Leaf.ice "Fmt_item.item: an item with a syntax error"
  in
  pub ^^ doc

let import ctx (i : import) =
  let path = text "import " ^^ join (text "/") (List.map Leaf.name i.path) in
  match i.names with
  | None -> path
  | Some [ n ] when not i.braces -> path ^^ text "." ^^ Leaf.name n
  | Some names ->
      let last = match List.rev names with n :: _ -> n.span.stop | [] -> i.span.stop in
      path ^^ text "."
      ^^ L.delimited ctx ~opener:"{" ~closer:"}" ~stop:(Tr.closer_from ctx last)
           (List.map (fun (n : name) -> L.item n.span (fun () -> Leaf.name n)) names)
