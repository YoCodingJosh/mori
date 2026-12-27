(* The protocols the built-in types implement (D0064). A built-in type has no Mori
   source to write an `impl` in, and an `impl` cannot be generic, so this table says
   which protocols each one has; a generic one, such as `List[T]`, has a protocol when
   its parameters do. Option, Result and the standard library's other variant and record
   types derive theirs in their source instead. docs/errors/E0075.md lists what is here for users. *)

module Def = Mori_resolve.Def
module P = Mori_resolve.Program

let integers =
  [ "Int"; "Int8"; "Int16"; "Int32"; "Int64"; "UInt8"; "UInt16"; "UInt32"; "UInt64"; "BigInt" ]

let numbers = integers @ [ "Float"; "Decimal" ]
let signed = [ "Int"; "Int8"; "Int16"; "Int32"; "Int64"; "BigInt"; "Float"; "Decimal" ]

(* How an entry's protocol arguments relate to the type: none, the type itself, as numbers
   multiply by themselves, or another prelude type, as a `Duration` multiplies by an `Int`. *)
type args = No_args | By_self | By of string

(* Each protocol, with the types that implement it. [Ref] compares by identity, so it needs
   nothing of its argument; the other generic types need the protocol of each parameter. An
   [Instant] has no [Show]: it counts from when its clock started, so it means something only
   beside another, and a program shows the [Duration] between them (D0082). *)
let table : (string * args * string list) list =
  let common = [ "Bool"; "String"; "Duration"; "Url"; "Version"; "Date" ] in
  let json = numbers @ [ "Bool"; "String"; "Url"; "Version"; "Date"; "List"; "Map" ] in
  [
    ( "Eq",
      No_args,
      numbers @ common
      @ [ "Instant"; "Bytes"; "Range"; "Ref"; "Monitor"; "List"; "Map"; "Limit"; "json.Error" ] );
    ("Ord", No_args, numbers @ common @ [ "Instant"; "List" ]);
    ( "Show",
      No_args,
      numbers @ common
      @ [
          "Bytes";
          "Range";
          "Regex";
          "Ref";
          "Monitor";
          "List";
          "Map";
          "UrlError";
          "VersionError";
          "DateError";
          "Limit";
          "json.Error";
        ] );
    ("ToJson", No_args, json);
    ("FromJson", No_args, json);
    ("JsonKey", No_args, "String" :: integers);
    ("Add", No_args, numbers @ [ "Duration" ]);
    ("Subtract", No_args, numbers @ [ "Duration" ]);
    ("Negate", No_args, signed @ [ "Duration" ]);
    ("Multiply", By_self, numbers);
    ("Divide", By_self, numbers);
    ("Remainder", By_self, numbers);
    ("Multiply", By "Int", [ "Duration" ]);
  ]

(* The types whose protocols need nothing of their arguments: a `Ref` compares by
   identity, and a `Regex` shows its pattern whatever its captures (D0067). *)
let needs_nothing = [ "Ref"; "Regex" ]

(* What a generic type's impl needs of its parameters: the same protocol of each, except
   that a [Map]'s keys name a JSON object's members (D0076), and the types in
   [needs_nothing]. *)
let requires ~find protocol_name type_name (protocol : Def.t) (params : Ty.param list) =
  match (protocol_name, type_name, params) with
  | ("ToJson" | "FromJson"), "Map", [ key; value ] -> [ (key, find "JsonKey"); (value, protocol) ]
  | _ when List.mem type_name needs_nothing -> []
  | _ -> List.map (fun p -> (p, protocol)) params

(** Adds the table's impls to [env]. *)
let register (env : Env.t) =
  let prelude =
    match P.find_module env.prog "std/prelude" with
    | Some m -> m
    | None -> Mori_diag.Ice.fail "std/prelude was not loaded"
  in
  let find name = Known.find prelude name in
  (* "json.Error" names a type of std/json, which a program may not load; a bare name is
     the prelude's. *)
  let find_type name =
    match String.index_opt name '.' with
    | None -> Some (find name)
    | Some i ->
        let path = "std/" ^ String.sub name 0 i in
        let type_name = String.sub name (i + 1) (String.length name - i - 1) in
        Option.map (fun m -> Known.find m type_name) (P.find_module env.prog path)
  in
  List.iter
    (fun (protocol_name, args, types) ->
      let protocol = find protocol_name in
      List.iter
        (fun type_name ->
          match find_type type_name with
          | None -> ()
          | Some d ->
              let params =
                match Hashtbl.find_opt env.decls d.id with Some decl -> decl.params | None -> []
              in
              let target = Ty.Con (d, List.map (fun p -> Ty.Param p) params) in
              let impl : Proto.impl =
                {
                  protocol;
                  params;
                  target;
                  args =
                    (match args with
                    | No_args -> []
                    | By_self -> [ target ]
                    | By other -> [ Ty.Con (find other, []) ]);
                  requires = requires ~find protocol_name type_name protocol params;
                  source = Built_in;
                  package = "std";
                }
              in
              Hashtbl.replace env.impls protocol.id
                (impl :: Option.value (Hashtbl.find_opt env.impls protocol.id) ~default:[]))
        types)
    table
