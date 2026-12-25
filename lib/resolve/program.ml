(* The state of one resolution: the modules loaded, the definitions made so far, what
   each use binds to, and the diagnostics found. This is the one mutable record the
   resolver threads through its passes, as CLAUDE.md asks of mutable state. *)

open Mori_diag
open Mori_syntax

(** What a use of a name binds to: one definition, or a function's overloads when a name is used
    without a call that picks one by its labels. *)
type binding = One of Def.t | Overloads of Def.t list

(** What a place in a program wants a name for. *)
type wanted = Value | Constructor | Type

type module_ = {
  path : string;
      (** [std/json], [lib/inflect], [@shapes/circle] of another package, or the checked file's name
          without [.mori] *)
  package : string;  (** ["std"], a package's name, or [""] for the program's own (D0149) *)
  src : Source.t;
  mutable file : Ast.file;  (** gains the impls that derives expand into (D0034) *)
  std : bool;
  types : (string, Def.t) Hashtbl.t;  (** its own items in the type namespace *)
  values : (string, Def.t list) Hashtbl.t;  (** its own items in the value namespace *)
  sigils : (string, Def.t) Hashtbl.t;
  mutable extensions : Def.t list;  (** the methods its [extend] blocks add (D0038) *)
  mutable items : Scope.frame;  (** its items with what its imports bring in *)
  mutable imports : module_ list;  (** the modules it imports, in any form *)
}

type copy = {
  copy_src : Source.t;
  origin : Source.t;  (** the file the derive is written in *)
  asked_by : Span.t;  (** the protocol's name in the [derive(...)] that asked for it *)
  for_type : string;
  field : string option;  (** the field a [comptime for] copy is for *)
}
(** A derive's functions copied for one type that asks for it (D0034), into a file of its own whose
    text is the derive's file's, so its offsets point into the derive. *)

type t = {
  root : string;  (** the source root that project imports are relative to (D0037) *)
  packages : Package.set option;  (** what the project's manifest says; [None] outside a project *)
  mutable next_def : int;
  mutable next_file : int;
  modules : (string, module_) Hashtbl.t;
  mutable order : module_ list;  (** in the order they were loaded, newest first *)
  namespaces : (int, (string, Def.t list) Hashtbl.t) Hashtbl.t;
      (** each type's functions, [fn T.name], keyed by the type's id *)
  uses : (int * int, Span.t * binding) Hashtbl.t;
      (** by file and the name's start offset; definitions bind their own names too *)
  unbound : (int * int, wanted * Scope.t) Hashtbl.t;
      (** what each name that means nothing could have meant: the names in scope there, by its file
          and start. An editor completes a name by putting such a one at the cursor (D0145) *)
  type_apps : (int * int, unit) Hashtbl.t;  (** [e[...]] nodes that apply types (D0005) *)
  on_types : (int * int, Def.t) Hashtbl.t;
      (** the type in [T.name] when no function of its own is called [name], by the name's file and
          start: [name] is then a protocol's function without [self], which types find (D0153) *)
  extended : (int, string) Hashtbl.t;
      (** the type each extension method extends, as written without spaces, by the method's id: one
          module may extend [List[Int]] and [List[Float]] with methods of one name (D0066) *)
  type_params : (int, Def.t list) Hashtbl.t;
      (** each generic type's parameters, by the type's id, which its methods see (D0066) *)
  selves : (int, Def.t) Hashtbl.t;
      (** each protocol's [Self], by the protocol's id; it has no name site of its own (D0044) *)
  states : (int, Def.t) Hashtbl.t;  (** each actor's [State] type, by the actor's id (D0053) *)
  self_aliases : (int, Ast.type_expr) Hashtbl.t;
      (** the type an [extend] block names, by the id of the [Self] it binds: [Self] there is that
          type with its arguments, as [Map[K, V]] (D0044) *)
  block_its : (int * int, Def.t) Hashtbl.t;
      (** the [it] each block without parameters binds, by the block's file and start (D0009) *)
  holes : (int * int, Def.t list) Hashtbl.t;
      (** the local bindings visible at each [todo], nearest first, by its file and node id *)
  pinned : (int * int, Def.t) Hashtbl.t;
      (** type names in derive copies that stand for a known definition rather than whatever their
          scope binds, by file and start: the type that asked, and the protocol (D0034) *)
  copies : (int, copy) Hashtbl.t;  (** each derive copy's file, by its id *)
  derive_targets : (int, unit) Hashtbl.t;
      (** the [T] of each [derive P for T], by id: its [T.fields] is the derive's to loop over, not
          a protocol's function (D0034) *)
  user_derives : (int, unit) Hashtbl.t;
      (** the protocols a program derives with its own [derive P for T], by id *)
  plugin : plugin option;
      (** for code that `Mori.eval` checks (D0049, D0085), what was granted to it *)
  mutable diagnostics : Diagnostic.t list;
}

and plugin = {
  granted : string list;  (** the fields its [env] holds, such as [stdio] *)
  script : string;  (** the text of its std/script, whose [env] holds only those (Plugin) *)
}

let create ?plugin ~root ~first_file () =
  {
    root;
    packages = None;
    plugin;
    next_def = 0;
    next_file = first_file;
    modules = Hashtbl.create 16;
    order = [];
    namespaces = Hashtbl.create 64;
    uses = Hashtbl.create 1024;
    unbound = Hashtbl.create 8;
    type_apps = Hashtbl.create 16;
    on_types = Hashtbl.create 8;
    extended = Hashtbl.create 32;
    type_params = Hashtbl.create 32;
    selves = Hashtbl.create 16;
    states = Hashtbl.create 16;
    self_aliases = Hashtbl.create 8;
    holes = Hashtbl.create 8;
    block_its = Hashtbl.create 64;
    pinned = Hashtbl.create 8;
    copies = Hashtbl.create 8;
    derive_targets = Hashtbl.create 4;
    user_derives = Hashtbl.create 4;
    diagnostics = [];
  }

let report prog d = prog.diagnostics <- d :: prog.diagnostics

let fresh_file prog =
  let id = prog.next_file in
  prog.next_file <- id + 1;
  id

let def prog (m : module_) ?site ?(pub = false) name kind : Def.t =
  let id = prog.next_def in
  prog.next_def <- id + 1;
  { id; name; kind; site; module_path = m.path; pub }

(** Records that the name at [span] means [binding]. A later record for the same name replaces an
    earlier one, as when a call picks one of the overloads a name first bound to. *)
let use prog (span : Span.t) binding =
  Hashtbl.replace prog.uses (span.file, span.start) (span, binding)

(** Records that the name at [span] means nothing in [scope]. *)
let unbound prog (span : Span.t) wanted scope =
  Hashtbl.replace prog.unbound (span.file, span.start) (wanted, Scope.snapshot scope)

(** Records a definition's own name, so a query at a definition finds it. *)
let defined prog (d : Def.t) = match d.site with Some span -> use prog span (One d) | None -> ()

(** The functions in type [t]'s namespace, made on first use. *)
let namespace prog (t : Def.t) =
  match Hashtbl.find_opt prog.namespaces t.id with
  | Some table -> table
  | None ->
      let table = Hashtbl.create 8 in
      Hashtbl.replace prog.namespaces t.id table;
      table

let find_module prog path = Hashtbl.find_opt prog.modules path

(** The names of the functions without [self] that the loaded modules' protocols declare (D0153). *)
let protocol_functions prog =
  let open Ast in
  let without_self (f : fn_def) =
    List.for_all
      (fun (p : param) -> match p.param with Param _ -> true | Self_param _ -> false)
      f.params
  in
  let of_member (m : member) =
    match m.member with
    | M_fn ({ fn_name = Fn_plain n; _ } as f) when without_self f -> Some n.text
    | M_fn _ | M_handler _ | M_state _ | M_type _ | M_error -> None
  in
  let of_top = function
    | Top_item { item = I_protocol { members; _ }; _ } -> List.filter_map of_member members
    | Top_item _ | Top_stmt _ -> []
  in
  Hashtbl.fold (fun _ m names -> List.concat_map of_top m.file.top @ names) prog.modules []

let values_of tbl name = Option.value (Hashtbl.find_opt tbl name) ~default:[]

(** A module's definitions of [name] in either namespace, public or not. *)
let defined_in (m : module_) name =
  Option.to_list (Hashtbl.find_opt m.types name) @ values_of m.values name

(** The name for qualified access: the last part of the path (D0037). *)
let qualifier_of path =
  match String.rindex_opt path '/' with
  | Some i -> String.sub path (i + 1) (String.length path - i - 1)
  | None -> path

(** Whether the module's source is a script: a file with no [module] header. *)
let is_script (m : module_) = Option.is_none m.file.module_name

(** The extension methods visible in [m]: its own, and the [pub] ones of each module it imports, in
    any form (D0038). M6 looks methods up here after the type's own namespace. *)
let visible_extensions (m : module_) =
  let imported = List.sort_uniq (fun (a : module_) b -> compare a.path b.path) m.imports in
  m.extensions
  @ List.concat_map
      (fun (i : module_) -> List.filter (fun (d : Def.t) -> d.pub) i.extensions)
      imported
