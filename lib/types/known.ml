(* The standard library's definitions that the checker itself needs: the types literals
   have, the types that syntax builds (`T?`, lists, maps, ranges), and the integer types an
   integer literal may take (D0031). They are found by name in std/prelude, which every
   program loads (D0057), and in std/fs, which the prelude imports. *)

open Mori_diag
module Def = Mori_resolve.Def
module P = Mori_resolve.Program

type t = {
  int : Def.t;
  float : Def.t;
  decimal : Def.t;
  bool : Def.t;
  string : Def.t;
  bytes : Def.t;
  regex : Def.t;
  match_ : Def.t;  (** a regex match, whose fields are its regex's captures (D0067) *)
  list : Def.t;
  map : Def.t;
  range : Def.t;
  stream : Def.t;  (** what `stdin.lines()` gives (D0169) *)
  option : Def.t;
  result : Def.t;
  duration : Def.t;
  instant : Def.t;
  ref_ : Def.t;
  task : Def.t;
  call_error : Def.t;
  actor : Def.t;  (** the protocol every actor implements (D0047) *)
  main_thread : Def.t;  (** the protocol of actors kept on the main thread (D0115) *)
  env : Def.t;  (** the root capabilities, which `main` takes (D0027) *)
  dir : Def.t;  (** std/fs's directory handle, whose argument may be left off (D0063) *)
  read_write : Def.t;
  integers : Def.t list;  (** what an integer literal can be (D0031) *)
  c_scalars : Def.t list;
      (** the types a C function takes and gives besides [Ptr]: the sized integers, [Float], [Bool]
          and the C integer types such as [CUInt] (D0054) *)
  ptr : Def.t;  (** a raw C pointer, [Ptr[T]] *)
  ptr_read : Def.t;  (** [p.read()], which reads through a pointer and so needs `unsafe` (D0118) *)
  eq : Def.t;
  ord : Def.t;
  show : Def.t;
  to_json : Def.t;
  from_json : Def.t;
  json : Def.t;  (** a name for both of those (D0153); nothing implements it itself *)
  json_key : Def.t;  (** what can name a member of a JSON object (D0076) *)
  add : Def.t;
  subtract : Def.t;
  negate : Def.t;
  multiply : Def.t;
  divide : Def.t;
  remainder : Def.t;
}

(** The protocols an operator calls (D0045), whose methods code writes as operators. *)
let operators k = [ k.eq; k.ord; k.add; k.subtract; k.negate; k.multiply; k.divide; k.remainder ]

let find (prelude : P.module_) name =
  match Hashtbl.find_opt prelude.types name with
  | Some d -> d
  | None -> Ice.fail "the prelude declares no type `%s`" name

(* The function [name] in type [t]'s namespace, which the prelude declares once. *)
let in_namespace (prog : P.t) (t : Def.t) name =
  match P.values_of (P.namespace prog t) name with
  | [ d ] -> d
  | [] | _ :: _ :: _ -> Ice.fail "the prelude declares no one `%s.%s`" t.name name

let make (prog : P.t) =
  let std path =
    match P.find_module prog path with Some m -> m | None -> Ice.fail "%s was not loaded" path
  in
  let fs = find (std "std/fs") in
  let find = find (std "std/prelude") in
  let ptr = find "Ptr" in
  {
    int = find "Int";
    float = find "Float";
    decimal = find "Decimal";
    bool = find "Bool";
    string = find "String";
    bytes = find "Bytes";
    regex = find "Regex";
    match_ = find "Match";
    list = find "List";
    map = find "Map";
    range = find "Range";
    stream = find "Stream";
    option = find "Option";
    result = find "Result";
    duration = find "Duration";
    instant = find "Instant";
    ref_ = find "Ref";
    task = find "Task";
    call_error = find "CallError";
    actor = find "Actor";
    main_thread = find "MainThread";
    env = find "Env";
    dir = fs "Dir";
    read_write = fs "ReadWrite";
    integers =
      List.map find
        [
          "Int"; "Int8"; "Int16"; "Int32"; "Int64"; "UInt8"; "UInt16"; "UInt32"; "UInt64"; "BigInt";
        ];
    c_scalars =
      List.map find
        [
          "Int8";
          "Int16";
          "Int32";
          "Int64";
          "UInt8";
          "UInt16";
          "UInt32";
          "UInt64";
          "Float";
          "Bool";
          "CInt";
          "CUInt";
          "CLong";
          "CULong";
          "CSize";
          "CFloat";
        ];
    ptr;
    ptr_read = in_namespace prog ptr "read";
    eq = find "Eq";
    ord = find "Ord";
    show = find "Show";
    to_json = find "ToJson";
    from_json = find "FromJson";
    json = find "Json";
    json_key = find "JsonKey";
    add = find "Add";
    subtract = find "Subtract";
    negate = find "Negate";
    multiply = find "Multiply";
    divide = find "Divide";
    remainder = find "Remainder";
  }

let is (d : Def.t) (k : Def.t) = d.id = k.id

(** The protocols that naming [d] asks for: [Json] is [ToJson] and [FromJson] (D0153). *)
let meant k (d : Def.t) = if is d k.json then [ k.to_json; k.from_json ] else [ d ]

(** Whether [t] holds an error, so a message about it would say less than the one that caused it,
    and a check of it could stop short. A written `Regex` or `Match` leaves its captures untracked
    with the same [Error] (Annot.named), but that is no mistake, so it does not count: otherwise a
    wrong type would pass a check that nothing else reports. *)
let rec has_error k t =
  match Ty.repr t with
  | Error -> true
  | Con (d, [ captures ]) when (is d k.regex || is d k.match_) && Ty.is_error captures -> false
  | Con (_, args) | Tuple args -> List.exists (has_error k) args
  | Fn (params, result) -> List.exists (has_error k) params || has_error k result
  | Var _ | Param _ -> false

let is_integer k (d : Def.t) = List.exists (is d) k.integers

(** The integer type named [name], such as [UInt16]. *)
let integer k name =
  match List.find_opt (fun (d : Def.t) -> d.name = name) k.integers with
  | Some d -> d
  | None -> Ice.fail "the prelude declares no integer type `%s`" name

(** The types the arithmetic operators are built in for, each with itself only (D0031). *)
let is_number k (d : Def.t) = is_integer k d || is d k.float || is d k.decimal

(** {1 Types that syntax builds} *)

let con d = Ty.Con (d, [])
let option k t = Ty.Con (k.option, [ t ])
let list k t = Ty.Con (k.list, [ t ])
let map k key value = Ty.Con (k.map, [ key; value ])
