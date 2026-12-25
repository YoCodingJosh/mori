(* Every name written in a program's own files, and what each means.

   Each file of a project is checked as a program of its own, or as part of the programs that
   import it, and each check numbers its definitions afresh. So what a name means is told by a
   [key], which is where it is declared and is the same in every check (D0146). *)

open Mori_diag
open Mori_syntax
open Mori_resolve
open Mori_types
open Ast
module Pipeline = Mori_interp.Pipeline

type key = {
  path : string;  (** the file that declares it *)
  start : int;  (** where its name starts there; for a protocol's method, the protocol's name *)
  part : string;  (** a protocol's method, or [""] *)
}

(** How a name is written, which says how to write another in its place. *)
type form =
  | Plain
  | Pun_label  (** the field or label that a lone [x] stands for, beside the value *)
  | Pun_value  (** the value that a lone [x] is, beside the field or label *)
  | Import of { braces : bool }  (** in an import's names, where it may mean several things *)

type mention = {
  path : string;
  span : Span.t;
  keys : key list;  (** several for a name that means a function's overloads *)
  form : form;
  declares : bool;
}

type t = {
  mentions : mention list;  (** in file order *)
  meanings : (key, Query.meaning) Hashtbl.t;
  same : (key * key) list;
      (** what must keep one name: a protocol's message or label, and an implementation's *)
  sources : (string * Source.t) list;  (** the program's own files, by path *)
}

(** {1 Keys} *)

let key_at (r : Resolver.result) (span : Span.t) : key option =
  Option.map
    (fun (p : Query.place) -> ({ path = p.src.path; start = p.span.start; part = "" } : key))
    (Query.place_of r span)

let key_of (r : Resolver.result) (meaning : Query.meaning) =
  match meaning with
  | Definition d -> Option.bind d.site (key_at r)
  | Protocol_method (p, name) ->
      Option.map (fun k -> { k with part = name }) (Option.bind p.site (key_at r))
  | Handler h -> key_at r h.site

(** {1 Collecting} *)

type collector = {
  c : Pipeline.checked;
  own : (int, Source.t) Hashtbl.t;
      (** the source of each of the program's own files, and of a derive's copy of one, by id *)
  found : (string * int * form, mention) Hashtbl.t;
  known : (key, Query.meaning) Hashtbl.t;
  puns : (int * int, unit) Hashtbl.t;  (** the lone names that stand for a label or field too *)
  callees : (int * int, key) Hashtbl.t;  (** what each name of a function means, by its place *)
  labels : (key, Span.t option list) Hashtbl.t;  (** a function's labels, by the function *)
  mutable linked : (key * key) list;
}

let written (src : Source.t) (span : Span.t) =
  if span.stop <= String.length src.text then String.sub src.text span.start (Span.length span)
  else ""

(* Adds the name at [span] if [name] is what is written there. A derive's copies say much that its
   text does not, as the fields of the type that asks. *)
let add t ?(form = Plain) ?(declares = false) (span : Span.t) name keys =
  match Hashtbl.find_opt t.own span.file with
  | Some src when keys <> [] && written src span = name ->
      let keys = List.sort_uniq compare keys in
      let id = (src.path, span.start, form) in
      let before = Hashtbl.find_opt t.found id in
      let declares = declares || Option.fold ~none:false ~some:(fun m -> m.declares) before in
      Hashtbl.replace t.found id { path = src.path; span; keys; form; declares }
  | Some _ | None -> ()

let known t meaning =
  let key = key_of t.c.resolved meaning in
  Option.iter (fun k -> Hashtbl.replace t.known k meaning) key;
  key

let named (span : Span.t) name =
  Span.make ~file:span.file ~start:span.start ~stop:(span.start + String.length name)

(* What the resolver bound, declarations among them. *)
let resolved t =
  Hashtbl.iter
    (fun (file, start) ((span : Span.t), binding) ->
      if Hashtbl.mem t.own file then
        let ds = match binding with Program.One d -> [ d ] | Overloads ds -> ds in
        let keys = List.filter_map (fun d -> known t (Definition d)) ds in
        match ds with
        | [] -> ()
        | d :: _ ->
            (match keys with [ key ] -> Hashtbl.replace t.callees (file, start) key | _ -> ());
            let declares = List.exists (fun (d : Def.t) -> d.site = Some span) ds in
            let span, name =
              match d.kind with
              (* An import's path declares the module's name. *)
              | Module path when declares -> (span, path)
              | Sigil when not declares ->
                  let start = span.start + 1 in
                  ({ span with start; stop = start + String.length d.name }, d.name)
              | Module _ | Type _ | Protocol | Actor _ | Type_param | Constructor _ | Fn _ | Const
              | Sigil | Local _ | Field ->
                  (span, d.name)
            in
            let form = if Hashtbl.mem t.puns (file, start) then Pun_value else Plain in
            add t ~form ~declares span name keys)
    t.c.resolved.program.uses

(* What the types chose: methods, messages and fields. *)
let typed t (env : Env.t) =
  let each table name meaning =
    Hashtbl.iter
      (fun (file, start) x ->
        if Hashtbl.mem t.own file then
          Option.iter
            (fun key ->
              let form = if Hashtbl.mem t.puns (file, start) then Pun_label else Plain in
              Hashtbl.replace t.callees (file, start) key;
              add t ~form (named (Span.point ~file start) (name x)) (name x) [ key ])
            (known t (meaning x)))
      table
  in
  each env.methods
    (function Env.Function d -> d.name | Protocol_method (_, name) -> name)
    (function
      | Env.Function d -> Query.Definition d | Protocol_method (p, name) -> Protocol_method (p, name));
  each env.sends (fun (h : Proto.handler) -> h.name) (fun h -> Query.Handler h);
  each env.fields (fun (d : Def.t) -> d.name) (fun d -> Query.Definition d);
  (* A regex literal's captures are the fields of its own [Match], declared in its text (D0067). *)
  Hashtbl.iter
    (fun _ (decl : Decl.t) ->
      match decl.body with
      | Record fields ->
          List.iter
            (fun ((d : Def.t), _) ->
              Option.iter
                (fun site ->
                  add t ~declares:true site d.name (Option.to_list (known t (Definition d))))
                d.site)
            fields
      | Variants _ | Opaque _ | Built_in | Other -> ())
    env.decls

(* The labels of what [name] declares: their own names, and those of the calls to [key]. *)
let declared_labels t declarations (name : Span.t) key =
  match
    List.find_opt
      (fun (d : Declaration.t) -> d.name.start = name.start && d.name.file = name.file)
      declarations
  with
  | None -> ()
  | Some d -> (
      List.iter
        (Option.iter (fun (l : Span.t) ->
             Option.iter
               (fun src ->
                 add t ~declares:true l (written src l) (Option.to_list (key_at t.c.resolved l)))
               (Hashtbl.find_opt t.own l.file)))
        d.labels;
      match Hashtbl.find_opt t.labels key with
      | None -> Hashtbl.replace t.labels key d.labels
      (* An implementation's labels are its protocol's. *)
      | Some first when List.length first = List.length d.labels ->
          List.iter2
            (fun a b ->
              match (a, b) with
              | Some a, Some b -> (
                  match (key_at t.c.resolved a, key_at t.c.resolved b) with
                  | Some a, Some b when a <> b -> t.linked <- (a, b) :: t.linked
                  | (Some _ | None), (Some _ | None) -> ())
              | (Some _ | None), (Some _ | None) -> ())
            first d.labels
      | Some _ -> ())

let def_at t (span : Span.t) =
  match Hashtbl.find_opt t.c.resolved.program.uses (span.file, span.start) with
  | Some (_, One d) -> Some d
  | Some (_, Overloads _) | None -> None

(* The declarations that bind no name in the resolver: a protocol's methods, an implementation's,
   and handlers. *)
let declared t (env : Env.t option) (m : Program.module_) =
  let declarations = Declaration.of_file m.src m.file in
  let labels = declared_labels t declarations in
  let methods protocol ms =
    List.iter
      (fun (member : member) ->
        match member.member with
        | M_fn { fn_name = Fn_plain name; _ } ->
            Option.iter
              (fun key ->
                add t ~declares:true name.span name.text [ key ];
                labels name.span key)
              (known t (Query.Protocol_method (protocol, name.text)))
        | M_fn { fn_name = Fn_in_type _ | Fn_sigil _; _ }
        | M_handler _ | M_state _ | M_type _ | M_error ->
            ())
      ms
  in
  let handlers (d : Def.t) =
    Option.fold ~none:[]
      ~some:(fun (env : Env.t) -> Option.value (Hashtbl.find_opt env.handlers d.id) ~default:[])
      env
  in
  let handler (h : Proto.handler) =
    Option.iter
      (fun key ->
        add t ~declares:true h.site h.name [ key ];
        labels h.site key)
      (known t (Handler h))
  in
  let answers (h : Proto.handler) (p : Def.t) =
    List.iter
      (fun (message : Proto.handler) ->
        if message.name = h.name && message.labels = h.labels then
          match (known t (Handler message), known t (Handler h)) with
          | Some a, Some b ->
              t.linked <- (a, b) :: t.linked;
              let spans k = Option.value (Hashtbl.find_opt t.labels k) ~default:[] in
              let link x y =
                match
                  (Option.bind x (key_at t.c.resolved), Option.bind y (key_at t.c.resolved))
                with
                | Some x, Some y -> t.linked <- (x, y) :: t.linked
                | (Some _ | None), (Some _ | None) -> ()
              in
              if List.length (spans a) = List.length (spans b) then
                List.iter2 link (spans a) (spans b)
          | (Some _ | None), (Some _ | None) -> ())
      (handlers p)
  in
  List.iter
    (function
      | Top_stmt _ -> ()
      | Top_item (i : item) -> (
          match i.item with
          | I_protocol { protocol_name; members; _ } ->
              Option.iter
                (fun d ->
                  methods d members;
                  List.iter handler (handlers d))
                (def_at t protocol_name.span)
          | I_actor { actor_name; _ } ->
              Option.iter (fun d -> List.iter handler (handlers d)) (def_at t actor_name.span)
          | I_fn _ | I_type _ | I_impl _ | I_derive _ | I_extend _ | I_test _ | I_const _
          | I_extern _ | I_error ->
              ()))
    m.file.top;
  List.iter
    (fun (d : Declaration.t) ->
      Option.iter (labels d.name)
        (Option.bind (def_at t d.name) (fun def -> known t (Definition def))))
    declarations;
  (* Protocols come first, since what implements one is told by it. *)
  fun () ->
    List.iter
      (function
        | Top_stmt _ -> ()
        | Top_item (i : item) -> (
            match i.item with
            | I_impl { protocol = { ty = T_named { name; _ }; _ }; members; _ } ->
                Option.iter (fun p -> methods p members) (def_at t name.name.span)
            | I_derive { derived; members; _ } ->
                Option.iter (fun p -> methods p members) (def_at t derived.span)
            | I_actor { actor_name; protocols; _ } ->
                let protocols =
                  List.filter_map (fun (q : qualified) -> def_at t q.name.span) protocols
                in
                Option.iter
                  (fun d -> List.iter (fun h -> List.iter (answers h) protocols) (handlers d))
                  (def_at t actor_name.span)
            | I_impl
                {
                  protocol = { ty = T_option _ | T_unit | T_tuple _ | T_function _ | T_error; _ };
                  _;
                }
            | I_fn _ | I_type _ | I_protocol _ | I_extend _ | I_test _ | I_const _ | I_extern _
            | I_error ->
                ()))
      m.file.top

(** {1 Calls' labels} *)

(* The name that says what a call calls. *)
let rec callee_name (e : expr) =
  match e.expr with
  | E_name _ -> Some e.span
  | E_constructor q -> Some q.name.span
  | E_field { field; _ } -> Some field.span
  | E_index { target; _ } | E_paren target -> callee_name target
  | E_literal _ | E_string _ | E_self | E_todo | E_unit | E_tuple _ | E_list _ | E_map _
  | E_record _ | E_block _ | E_if _ | E_match _ | E_binary_literal _ | E_spawn _ | E_unsafe _
  | E_call _ | E_try _ | E_unary _ | E_message _ | E_within _ | E_binary _ | E_error ->
      None

(* Calls [f] with each call in [file]: the name of what it calls, and what it gives. *)
let iter_calls f (file : file) =
  let piped = Hashtbl.create 4 in
  let call (e : expr) (name : Span.t option) args ~trailing =
    Option.iter (fun n -> f n (Labels.supplied ~piped:(Hashtbl.mem piped e.id) args ~trailing)) name
  in
  Surround.iter_exprs
    (fun e ->
      match e.expr with
      | E_binary { op = Pipe; right; _ } -> Hashtbl.replace piped (fst (limited right)).id ()
      | E_call { callee; args; trailing } ->
          call e (callee_name callee) (Option.value args ~default:[])
            ~trailing:(Option.is_some trailing)
      | E_spawn { actor; args } -> call e (Some actor.name.span) args ~trailing:false
      | E_literal _ | E_string _ | E_name _ | E_constructor _ | E_self | E_todo | E_unit | E_paren _
      | E_tuple _ | E_list _ | E_map _ | E_record _ | E_block _ | E_if _ | E_match _
      | E_binary_literal _ | E_unsafe _ | E_index _ | E_field _ | E_try _ | E_unary _ | E_message _
      | E_within _ | E_binary _ | E_error ->
          ())
    file

(* A lone name may stand for a field and its value, or for a label and its argument (D0046). *)
let find_puns t (file : file) =
  let pun (span : Span.t) = Hashtbl.replace t.puns (span.file, span.start) () in
  Surround.iter_exprs
    (fun e ->
      match e.expr with
      | E_record { fields; _ } ->
          List.iter (fun (f : field_init) -> if f.value = None then pun f.field.span) fields
      | E_literal _ | E_string _ | E_name _ | E_constructor _ | E_self | E_todo | E_unit | E_paren _
      | E_tuple _ | E_list _ | E_map _ | E_block _ | E_if _ | E_match _ | E_binary_literal _
      | E_spawn _ | E_unsafe _ | E_call _ | E_index _ | E_field _ | E_try _ | E_unary _
      | E_message _ | E_within _ | E_binary _ | E_error ->
          ())
    file

(* The mention, in another form. *)
let becomes_value t (span : Span.t) =
  Option.iter
    (fun (src : Source.t) ->
      let id = (src.path, span.start, Plain) in
      Option.iter
        (fun m ->
          Hashtbl.remove t.found id;
          Hashtbl.replace t.found (src.path, span.start, Pun_value) { m with form = Pun_value })
        (Hashtbl.find_opt t.found id))
    (Hashtbl.find_opt t.own span.file)

(* The labels that calls to what [key] means are written with. *)
let label_names t key =
  match Hashtbl.find_opt t.known key with
  | Some (Query.Definition d) -> Option.value (Labels.labels_of d) ~default:[]
  | Some (Handler h) -> h.labels
  | Some (Protocol_method (p, name)) ->
      Option.bind t.c.typed (fun (r : Checker.result) -> Hashtbl.find_opt r.env.protos p.id)
      |> Option.fold ~none:[] ~some:(fun (p : Proto.protocol) -> p.methods)
      |> List.find_opt (fun (m : Proto.method_) -> m.name = name)
      |> Option.fold ~none:[] ~some:(fun (m : Proto.method_) -> m.labels)
  | None -> []

let call_labels t (file : file) =
  iter_calls
    (fun name supplied ->
      Option.iter
        (fun callee ->
          let names = label_names t callee in
          (* Where each label is declared, unless the standard library has it. *)
          let spans =
            match Hashtbl.find_opt t.labels callee with
            | Some spans when List.length spans = List.length names -> spans
            | Some _ | None -> List.map (fun _ -> None) names
          in
          if List.length names = List.length supplied then
            List.iter2
              (fun (label, span) (s : Labels.supplied) ->
                let keys = Option.to_list (Option.bind span (key_at t.c.resolved)) in
                match (label, s) with
                | Some _, Arg { label = Some l; _ } -> add t l.span l.text keys
                | Some label, Arg ({ label = None; value; _ } as a) when Labels.pun a = Some label
                  ->
                    becomes_value t value.span;
                    add t ~form:Pun_label value.span label keys
                | (Some _ | None), (Arg _ | Piped | Trailing) -> ())
              (List.combine names spans) supplied)
        (Hashtbl.find_opt t.callees (name.file, name.start)))
    file

let import_forms t (m : Program.module_) =
  List.iter
    (fun (import : import) ->
      List.iter
        (fun (n : name) ->
          let id = (m.src.path, n.span.start, Plain) in
          Option.iter
            (fun found ->
              Hashtbl.remove t.found id;
              let form = Import { braces = import.braces } in
              Hashtbl.replace t.found (m.src.path, n.span.start, form) { found with form })
            (Hashtbl.find_opt t.found id))
        (Option.value import.names ~default:[]))
    m.file.imports

(** Every name in [c]'s own files, not the standard library's. Where a program has errors, those
    that still mean something. *)
let of_checked (c : Pipeline.checked) =
  let program = c.resolved.program in
  let modules = List.filter (fun (m : Program.module_) -> not m.std) program.order in
  let own = Hashtbl.create 8 in
  List.iter (fun (m : Program.module_) -> Hashtbl.replace own m.src.id m.src) modules;
  Hashtbl.iter
    (fun id (copy : Program.copy) ->
      if Hashtbl.mem own copy.origin.id then Hashtbl.replace own id copy.origin)
    program.copies;
  let t =
    {
      c;
      own;
      found = Hashtbl.create 256;
      known = Hashtbl.create 256;
      puns = Hashtbl.create 8;
      callees = Hashtbl.create 64;
      labels = Hashtbl.create 32;
      linked = [];
    }
  in
  let files f = List.iter (fun (m : Program.module_) -> f m.file) modules in
  files (find_puns t);
  resolved t;
  let env = Option.map (fun (r : Checker.result) -> r.env) c.typed in
  Option.iter (typed t) env;
  List.map (declared t env) modules |> List.iter (fun implementations -> implementations ());
  files (call_labels t);
  List.iter (import_forms t) modules;
  {
    mentions =
      Hashtbl.fold (fun _ m acc -> m :: acc) t.found []
      |> List.sort (fun a b ->
          compare (a.path, a.span.start, a.form) (b.path, b.span.start, b.form));
    meanings = t.known;
    same = t.linked;
    sources = List.map (fun (m : Program.module_) -> (m.src.path, m.src)) modules;
  }

(** The mentions whose name is at [offset] in the file at [path]: two for a lone name that stands
    for a label or field too. *)
let at t ~path ~offset =
  List.filter
    (fun (m : mention) -> m.path = path && m.span.start <= offset && offset <= m.span.stop)
    t.mentions
