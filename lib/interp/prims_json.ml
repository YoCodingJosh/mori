(* The primitives of std/json, and the conversions the built-in types and derives use. A
   `Json` dictionary is [(to_json, from_json)] (D0071): [from_json] gives a [Result] whose
   error says which field failed. *)

open Prim
module V = Value
module J = Json_rt

let to_json rt dict v =
  match dict with
  | V.Tuple [| to_json; _ |] -> Rt.call rt to_json [| v |]
  | d -> V.wrong "a Json dictionary" d

let from_json rt dict v =
  match dict with
  | V.Tuple [| _; from_json |] -> Rt.call rt from_json [| v |]
  | d -> V.wrong "a Json dictionary" d

(* The values [convert] gives for each element, or the first error, at its position. *)
let all_ok convert items ~path =
  let rec go acc i = function
    | [] -> V.ok (V.of_list (List.rev acc))
    | item :: rest -> (
        match convert item with
        | V.Con { tag = 0; args = [| v |]; _ } -> go (v :: acc) (i + 1) rest
        | V.Con { tag = 1; args = [| e |]; _ } -> V.err (J.within (path i) e)
        | v -> V.wrong "a Result" v)
  in
  go [] 0 items

let tuple = function V.Tuple xs -> xs | v -> V.wrong "a tuple" v

let object_of (pairs : (V.t * V.t) list) =
  J.con 6 "Object"
    (V.Map
       { keys = Array.of_list (List.map fst pairs); values = Array.of_list (List.map snd pairs) })

(* A decoding error from inside constructor or field [name]. *)
let inside name = function
  | V.Con { tag = 1; args = [| e |]; _ } -> V.err (J.within name e)
  | r -> r

let entries : entry list =
  [
    pure "json.parse(_:)" (A1 (fun text -> J.parse (V.to_string text)));
    with_rt "json.encode(_:)" (fun rt -> A2 (fun d v -> str (J.to_text (to_json rt d v))));
    with_rt "json.from_value(_:)" (fun rt -> A2 (fun d v -> from_json rt d v));
    with_rt "json.decode(_:)" (fun rt ->
        A2
          (fun d text ->
            match J.parse (V.to_string text) with
            | V.Con { tag = 0; args = [| v |]; _ } -> from_json rt d v
            | e -> e));
    pure "json.Error.show" (A1 (fun e -> str (J.error_text e)));
    pure "json.Error.debug" (A1 (fun e -> str (J.error_text e)));
    pure "Int.to_json" (A1 (fun n -> J.con 2 "Int" n));
    pure "Int.from_json" (A1 J.int_of);
    pure "Float.to_json" (A1 (fun f -> J.con 3 "Float" f));
    pure "Float.from_json" (A1 J.float_of);
    pure "Bool.to_json" (A1 (fun b -> J.con 1 "Bool" b));
    pure "Bool.from_json" (A1 J.bool_of);
    pure "String.to_json" (A1 (fun s -> J.con 4 "String" s));
    pure "String.from_json" (A1 J.string_of);
    with_rt "List.to_json" (fun rt ->
        A2 (fun d xs -> J.con 5 "Array" (V.List (Array.map (to_json rt d) (V.to_list xs)))));
    with_rt "List.from_json" (fun rt ->
        A2
          (fun d v ->
            match v with
            | V.Con { tag = 5; args = [| List items |]; _ } ->
                all_ok (from_json rt d) (Array.to_list items) ~path:(Printf.sprintf "[%d]")
            | v -> J.expected "an array" v));
    with_rt "Map.to_json" (fun rt ->
        A3
          (fun _ d m ->
            match m with
            | V.Map m ->
                J.con 6 "Object" (V.Map { m with values = Array.map (to_json rt d) m.values })
            | v -> V.wrong "a Map" v));
    with_rt "Map.from_json" (fun rt ->
        A3
          (fun _ d v ->
            match v with
            | V.Con { tag = 6; args = [| Map m |]; _ } -> (
                let keys = Array.to_list (Array.map V.to_string m.keys) in
                match all_ok (from_json rt d) (Array.to_list m.values) ~path:(List.nth keys) with
                | V.Con { tag = 0; args = [| List values |]; _ } -> V.ok (V.Map { m with values })
                | e -> e)
            | v -> J.expected "an object" v));
    (* An option is its value, or null. *)
    with_rt "Option.to_json" (fun rt ->
        A2
          (fun d o ->
            match o with V.Con { tag = 0; args = [| v |]; _ } -> to_json rt d v | _ -> J.null));
    with_rt "Option.from_json" (fun rt ->
        A2
          (fun d v ->
            match v with
            | V.Con { tag = 0; name = "Null"; _ } -> V.ok V.none
            | v -> (
                match from_json rt d v with
                | V.Con { tag = 0; args = [| x |]; _ } -> V.ok (V.some x)
                | e -> e)));
    (* A record: an object of its fields, in declaration order. *)
    pure "json.object"
      (An
         (fun kvs ->
           let n = Array.length kvs / 2 in
           J.con 6 "Object"
             (V.Map
                {
                  keys = Array.init n (fun i -> kvs.(2 * i));
                  values = Array.init n (fun i -> kvs.((2 * i) + 1));
                })));
    (* A variant type's constructor (D0074), from its name and its fields' JSON. *)
    pure "json.variant"
      (A2
         (fun name parts ->
           match tuple parts with
           | [||] -> J.con 4 "String" name
           | [| part |] -> object_of [ (name, part) ]
           | parts -> object_of [ (name, J.con 5 "Array" (V.List parts)) ]));
    (* Reads a constructor back from any form "json.variant" writes. Each of [specs] holds
       a constructor's name, field converters and a function that builds it. *)
    with_rt "json.variant_of" (fun rt ->
        A2
          (fun v specs ->
            let specs =
              Array.to_list
                (Array.map
                   (fun s ->
                     match tuple s with
                     | [| name; converters; make |] -> (V.to_string name, tuple converters, make)
                     | _ -> V.wrong "a constructor's spec" s)
                   (tuple specs))
            in
            let find name = List.find_opt (fun (n, _, _) -> n = name) specs in
            let names = String.concat ", " (List.map (fun (n, _, _) -> n) specs) in
            let unknown name =
              V.err (J.error (Printf.sprintf "`%s` is not one of %s" name names))
            in
            (* Converts each part, building the constructor if all succeed. *)
            let build name converters make (parts : (string * V.t) list) =
              let rec go acc i = function
                | [] -> V.ok (Rt.call rt make (Array.of_list (List.rev acc)))
                | (where, part) :: rest -> (
                    match Rt.call rt converters.(i) [| part |] with
                    | V.Con { tag = 0; args = [| x |]; _ } -> go (x :: acc) (i + 1) rest
                    | V.Con { tag = 1; args = [| e |]; _ } ->
                        V.err (J.within name (if where = "" then e else J.within where e))
                    | r -> V.wrong "a Result" r)
              in
              go [] 0 parts
            in
            match v with
            | V.Con { tag = 4; args = [| Str name |]; _ } -> (
                match find name with
                | Some (_, [||], make) -> build name [||] make []
                | Some _ -> V.err (J.error ~path:name "its fields are missing")
                | None -> unknown name)
            | V.Con { tag = 6; args = [| Map { keys = [| Str name |]; values = [| body |] } |]; _ }
              -> (
                match find name with
                | None -> unknown name
                | Some (_, [||], _) ->
                    V.err (J.error ~path:name "takes no fields, so it is written as a string")
                | Some (_, ([| _ |] as converters), make) ->
                    build name converters make [ ("", body) ]
                | Some (_, converters, make) -> (
                    match body with
                    | V.Con { tag = 5; args = [| List parts |]; _ }
                      when Array.length parts = Array.length converters ->
                        build name converters make
                          (Array.to_list (Array.mapi (fun i p -> (string_of_int i, p)) parts))
                    | V.Con { tag = 5; args = [| List parts |]; _ } ->
                        V.err
                          (J.error ~path:name
                             (Printf.sprintf "expected %d fields, found %d"
                                (Array.length converters) (Array.length parts)))
                    | body -> inside name (J.expected "an array of fields" body)))
            | v -> J.expected "a string or an object with one key" v));
    (* Decodes a record: [fields] holds each field's name and [from_json], in declaration
       order, and [make] builds the record from their values. *)
    with_rt "json.record" (fun rt ->
        A3
          (fun v fields make ->
            match v with
            | V.Con { tag = 6; args = [| Map m |]; _ } ->
                let fields =
                  match fields with
                  | V.Tuple fs ->
                      List.init
                        (Array.length fs / 2)
                        (fun i -> (V.to_string fs.(2 * i), fs.((2 * i) + 1)))
                  | v -> V.wrong "a tuple of fields" v
                in
                let rec go acc = function
                  | [] -> V.ok (Rt.call rt make (Array.of_list (List.rev acc)))
                  | (name, convert) :: rest -> (
                      match Compare.find m (V.Str name) with
                      | None -> V.err (J.error ~path:name "missing")
                      | Some field -> (
                          match Rt.call rt convert [| field |] with
                          | V.Con { tag = 0; args = [| x |]; _ } -> go (x :: acc) rest
                          | V.Con { tag = 1; args = [| e |]; _ } -> V.err (J.within name e)
                          | v -> V.wrong "a Result" v))
                in
                go [] fields
            | v -> J.expected "an object" v));
  ]
