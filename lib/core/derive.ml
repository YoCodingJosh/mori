(* Dictionaries for the built-in derives (design: Protocols and generics). `Eq` and `Ord`
   compare structurally at run time, so their dictionaries are empty (D0071). `Show` writes
   the code that builds the value: `Ship("TEA-01", count: 9)` or `Point { x: 1, y: 2 }`,
   with each field in its `debug` form, so a string field is quoted (coverage.md).
   `IntoResponse` answers 400 Bad Request with a text body that names the variant and shows
   its fields in their `show` form: "BadUrl: `forest` has no scheme" (D0050). A derive's
   requirements, such as `T: Show` for `Option[T]`, are the dictionary's parameters. *)

open Mori_diag
module Def = Mori_resolve.Def
module Ty = Mori_types.Ty
module Known = Mori_types.Known
module Proto = Mori_types.Proto
module Decl = Mori_types.Decl
module L = Lctx

let mk = Ir.mk

(* The parts of [value], a [con]'s fields or a record's, shown with their own dictionaries'
   [debug], or [show] when [method_] says so. *)
let debug_fields ?(method_ = "debug") (ctx : L.t) span (value : Ir.expr)
    (fields : (string option * Ty.t) list) ~floats ~record =
  let k = L.known ctx in
  List.mapi
    (fun i (label, ty) ->
      let part =
        if record then
          mk span
            (Ir.Field
               {
                 target = value;
                 index = i;
                 name = Option.value label ~default:"";
                 ty;
                 float = List.mem i floats;
               })
        else mk span (Ir.Proj { target = value; index = i })
      in
      let shown = Dicts.call ctx span k.show (Dicts.for_type ctx span k.show ty) method_ [ part ] in
      match label with Some l -> [ L.string span (l ^ ": "); shown ] | None -> [ shown ])
    fields

let join span separator (pieces : Ir.expr list list) =
  List.concat (List.mapi (fun i p -> if i = 0 then p else L.string span separator :: p) pieces)

let concat span pieces =
  match pieces with [ single ] -> single | _ -> L.prim span "String.concat" pieces

(* The text of one value of the type [decl] declares, with [args] for its parameters. *)
let show_body (ctx : L.t) span (decl : Decl.t) args (value : Ir.expr) =
  let subst t = Ty.subst (List.map2 (fun (p : Ty.param) a -> (p.pid, a)) decl.params args) t in
  match decl.body with
  | Variants vs ->
      let case ((c : Def.t), tys) =
        let labels =
          match c.kind with
          | Constructor { labels; _ } -> labels
          | Module _ | Type _ | Protocol | Actor _ | Type_param | Fn _ | Const | Sigil | Local _
          | Field ->
              List.map (fun _ -> None) tys
        in
        let text =
          match tys with
          | [] -> L.string span c.name
          | _ ->
              let fields = List.combine labels (List.map subst tys) in
              concat span
                (L.string span (c.name ^ "(")
                 :: join span ", " (debug_fields ctx span value fields ~floats:[] ~record:false)
                @ [ L.string span ")" ])
        in
        (Ir.Tag (L.con_info ctx.st c).con, text)
      in
      mk span (Ir.Switch { scrutinee = value; cases = List.map case vs; default = None })
  | Record fields ->
      let floats = L.float_positions ctx.st fields in
      let fields = List.map (fun ((f : Def.t), t) -> (Some f.name, subst t)) fields in
      if fields = [] then L.string span (decl.def.name ^ " {}")
      else
        concat span
          (L.string span (decl.def.name ^ " { ")
           :: join span ", " (debug_fields ctx span value fields ~floats ~record:true)
          @ [ L.string span " }" ])
  | Opaque t ->
      let k = L.known ctx in
      concat span
        [
          L.string span (decl.def.name ^ "(");
          Dicts.call ctx span k.show (Dicts.for_type ctx span k.show (subst t)) "debug" [ value ];
          L.string span ")";
        ]
  | Built_in | Other -> Ice.fail "Derive.show_body: `%s` cannot derive `Show`" decl.def.name

(* The body of the answer `IntoResponse` gives for one value of the type [decl] declares:
   the variant's name, or the type's for a record or an opaque type, then after a colon each
   field's `show`, labelled as the type declares it. *)
let answer_text (ctx : L.t) span (decl : Decl.t) args (value : Ir.expr) =
  let subst t = Ty.subst (List.map2 (fun (p : Ty.param) a -> (p.pid, a)) decl.params args) t in
  let text ?(floats = []) name fields ~record =
    match fields with
    | [] -> L.string span name
    | _ ->
        concat span
          (L.string span (name ^ ": ")
          :: join span ", " (debug_fields ~method_:"show" ctx span value fields ~floats ~record))
  in
  match decl.body with
  | Variants vs ->
      let case ((c : Def.t), tys) =
        let labels =
          match c.kind with
          | Constructor { labels; _ } -> labels
          | Module _ | Type _ | Protocol | Actor _ | Type_param | Fn _ | Const | Sigil | Local _
          | Field ->
              List.map (fun _ -> None) tys
        in
        ( Ir.Tag (L.con_info ctx.st c).con,
          text c.name (List.combine labels (List.map subst tys)) ~record:false )
      in
      mk span (Ir.Switch { scrutinee = value; cases = List.map case vs; default = None })
  | Record fields ->
      text decl.def.name
        (List.map (fun ((f : Def.t), t) -> (Some f.name, subst t)) fields)
        ~floats:(L.float_positions ctx.st fields) ~record:true
  | Opaque t ->
      let k = L.known ctx in
      concat span
        [
          L.string span (decl.def.name ^ ": ");
          Dicts.call ctx span k.show (Dicts.for_type ctx span k.show (subst t)) "show" [ value ];
        ]
  | Built_in | Other ->
      Ice.fail "Derive.answer_text: `%s` cannot derive `IntoResponse`" decl.def.name

(* `Json` for a record: an object of its fields, and back, checking them in declaration
   order (coverage.md, std/json). An option is its value or `null`. *)
let rec json_dict (ctx : L.t) span (decl : Decl.t) args ~needs =
  let k = L.known ctx in
  let subst t = Ty.subst (List.map2 (fun (p : Ty.param) a -> (p.pid, a)) decl.params args) t in
  let convert name ty value =
    Dicts.call ctx span k.json (Dicts.for_type ctx span k.json ty) name [ value ]
  in
  match decl.body with
  | Variants _ when decl.def.name = "Option" && decl.def.module_path = "std/prelude" ->
      let methods =
        List.map
          (fun name ->
            Lexpr.eta ctx span name [ Ty.Error ] (fun xs ->
                L.prim span ("Option." ^ name) (List.map (fun (_, _, v) -> L.var span v) needs @ xs)))
          [ "to_json"; "from_json" ]
      in
      mk span (Ir.Tuple methods)
  | Record fields ->
      let floats = L.float_positions ctx.st fields in
      let fields = List.map (fun ((f : Def.t), t) -> (f.name, subst t)) fields in
      let to_json =
        Lexpr.eta ctx span "to_json" [ Ty.Error ] (fun xs ->
            let x = List.hd xs in
            L.prim span "json.object"
              (List.concat
                 (List.mapi
                    (fun i (name, ty) ->
                      [
                        L.string span name;
                        convert "to_json" ty
                          (mk span
                             (Ir.Field
                                { target = x; index = i; name; ty; float = List.mem i floats }));
                      ])
                    fields)))
      in
      let make =
        Lexpr.eta ctx span "make" (List.map snd fields) (fun values ->
            mk span (Ir.Record { type_name = decl.def.name; fields = values; floats }))
      in
      let from_json =
        Lexpr.eta ctx span "from_json" [ Ty.Error ] (fun xs ->
            (* Each field's name, whether it is declared `Float`, and its converter. *)
            let converters =
              List.concat
              @@ List.mapi
                   (fun i (name, ty) ->
                     [
                       L.string span name;
                       mk span (Ir.Lit (Bool (List.mem i floats)));
                       Lexpr.eta ctx span name [ Ty.Error ] (fun vs ->
                           convert "from_json" ty (List.hd vs));
                     ])
                   fields
            in
            L.prim span "json.record" [ List.hd xs; mk span (Ir.Tuple converters); make ])
      in
      mk span (Ir.Tuple [ to_json; from_json ])
  | Variants vs -> variants_json ctx span vs ~subst ~convert
  | Opaque inner -> Dicts.for_type ctx span k.json (subst inner)
  | Built_in | Other -> Ice.fail "Derive.json_dict: `%s` cannot derive `Json`" decl.def.name

(* `Json` for a variant type (D0074): a constructor is its name, or an object from its name
   to its field or its fields' array. One primitive builds each form, and one reads them
   back, given each constructor's name, field converters and a function that builds it. *)
and variants_json (ctx : L.t) span vs ~subst ~convert =
  let to_json =
    Lexpr.eta ctx span "to_json" [ Ty.Error ] (fun xs ->
        let x = List.hd xs in
        let case ((c : Def.t), tys) =
          let parts =
            List.mapi
              (fun i ty ->
                convert "to_json" (subst ty) (mk span (Ir.Proj { target = x; index = i })))
              tys
          in
          ( Ir.Tag (L.con_info ctx.st c).con,
            L.prim span "json.variant" [ L.string span c.name; mk span (Ir.Tuple parts) ] )
        in
        mk span (Ir.Switch { scrutinee = x; cases = List.map case vs; default = None }))
  in
  let spec ((c : Def.t), tys) =
    let converters =
      List.mapi
        (fun i ty ->
          Lexpr.eta ctx span (Printf.sprintf "field%d" i) [ Ty.Error ] (fun ws ->
              convert "from_json" (subst ty) (List.hd ws)))
        tys
    in
    let make =
      Lexpr.eta ctx span "make" (List.map subst tys) (fun values ->
          mk span (Ir.Construct { con = (L.con_info ctx.st c).con; args = values }))
    in
    mk span (Ir.Tuple [ L.string span c.name; mk span (Ir.Tuple converters); make ])
  in
  let from_json =
    Lexpr.eta ctx span "from_json" [ Ty.Error ] (fun xs ->
        L.prim span "json.variant_of" [ List.hd xs; mk span (Ir.Tuple (List.map spec vs)) ])
  in
  mk span (Ir.Tuple [ to_json; from_json ])

(** The dictionary of the derived impl [i]. *)
let dict (ctx : L.t) span (i : Proto.impl) =
  let k = L.known ctx in
  let needs =
    List.map
      (fun ((p : Ty.param), (b : Def.t)) ->
        (p, b, L.fresh ctx (String.lowercase_ascii b.name ^ "_" ^ p.name) Ty.Error))
      i.requires
  in
  let ctx =
    {
      ctx with
      dicts = List.map (fun ((p : Ty.param), (b : Def.t), v) -> ((p.pid, b.id), L.var span v)) needs;
    }
  in
  let decl, args =
    match Ty.repr i.target with
    | Con (d, args) -> (L.decl ctx.st d, args)
    | Tuple _ | Fn _ | Var _ | Param _ | Error ->
        Ice.fail "Derive.dict: a derive's target is not a type"
  in
  let body =
    if Known.is i.protocol k.eq || Known.is i.protocol k.ord then mk span (Ir.Tuple [])
    else if Known.is i.protocol k.show then
      let x = L.fresh ctx "value" i.target in
      let f = L.fresh ctx "show" Ty.Error in
      L.let_ span f
        (mk span
           (Ir.Lam
              {
                params = [ x ];
                body = show_body ctx span decl args (L.var span x);
                name = "Show for " ^ decl.def.name;
              }))
        (mk span (Ir.Tuple [ L.var span f; L.var span f ]))
    else if Known.is i.protocol k.json then json_dict ctx span decl args ~needs
    else if Dicts.is_into_response i.protocol then
      let x = L.fresh ctx "value" i.target in
      mk span
        (Ir.Tuple
           [
             mk span
               (Ir.Lam
                  {
                    params = [ x ];
                    body =
                      L.prim span "http.bad_request"
                        [ answer_text ctx span decl args (L.var span x) ];
                    name = "IntoResponse for " ^ decl.def.name;
                  });
           ])
    else Lbasic.unsupported span ("deriving `" ^ i.protocol.name ^ "`")
  in
  match needs with
  | [] -> body
  | _ ->
      mk span
        (Ir.Lam { params = List.map (fun (_, _, v) -> v) needs; body; name = i.protocol.name })
