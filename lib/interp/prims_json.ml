(* The primitives of std/json, and the conversions the built-in types and derives use. A
   `ToJson` dictionary is [(to_json)] and a `FromJson` one [(from_json)] (D0071, D0153), whose
   method gives a [Result] whose error says which field failed. A `JsonKey` dictionary is [(to_json_key, from_json_key)],
   between a map's key and the name of its JSON object's member (D0076). *)

open Prim
module V = Value
module J = Json_rt

let to_json rt dict v =
  match dict with
  | V.Tuple [| to_json |] -> Rt.call rt to_json [| v |]
  | d -> V.wrong "a ToJson dictionary" d

let from_json rt dict v =
  match dict with
  | V.Tuple [| from_json |] -> Rt.call rt from_json [| v |]
  | d -> V.wrong "a FromJson dictionary" d

let member rt dict key =
  match dict with
  | V.Tuple [| to_member; _ |] -> Rt.call rt to_member [| key |]
  | d -> V.wrong "a JsonKey dictionary" d

let key_of_member rt dict name =
  match dict with
  | V.Tuple [| _; of_member |] -> Rt.call rt of_member [| name |]
  | d -> V.wrong "a JsonKey dictionary" d

(* An error's path is copied again at each level it comes up through. *)
let within (rt : Rt.t) name e =
  (match e with
  | V.Con { args = [| Str path; _ |]; _ } -> Rt.work rt.st (String.length path)
  | _ -> ());
  J.within name e

(* The values [convert] gives for each element, or the first error, at its position. *)
let all_ok rt convert items ~path =
  let rec go acc i = function
    | [] -> V.ok (V.of_list (List.rev acc))
    | item :: rest -> (
        match convert item with
        | V.Con { tag = 0; args = [| v |]; _ } -> go (v :: acc) (i + 1) rest
        | V.Con { tag = 1; args = [| e |]; _ } -> V.err (within rt (path i) e)
        | v -> V.wrong "a Result" v)
  in
  go [] 0 items

let tuple = function V.Tuple xs -> xs | v -> V.wrong "a tuple" v

let object_of (rt : Rt.t) (pairs : (V.t * V.t) list) =
  let add m (k, v) =
    Cost.key rt.st m k;
    Vmap.set m k v
  in
  J.con 6 "Object" (V.Map (List.fold_left add Vmap.empty pairs))

(* Reading a byte of JSON makes values and looks up members, so it costs more than reading a byte.
   Each call pays for one of these units already. *)
let parsing (rt : Rt.t) text =
  let text = V.to_string text in
  Rt.work rt.st (15 * String.length text);
  text

(** [v] as JSON text, by its `ToJson` dictionary. *)
let encode (rt : Rt.t) dict v =
  let json = to_json rt dict v in
  Cost.go_through rt.st json;
  J.to_text json

(* A decoding error from inside constructor or field [name]. *)
let inside rt name = function
  | V.Con { tag = 1; args = [| e |]; _ } -> V.err (within rt name e)
  | r -> r

let entries : entry list =
  [
    with_rt "json.parse(_:)" (fun rt -> A1 (fun text -> J.parse (parsing rt text)));
    with_rt "json.encode(_:)" (fun rt -> A2 (fun d v -> str (encode rt d v)));
    with_rt "json.from_value(_:)" (fun rt -> A2 (fun d v -> from_json rt d v));
    with_rt "json.decode(_:)" (fun rt ->
        A2
          (fun d text ->
            match J.parse_exact (parsing rt text) with
            | V.Con { tag = 0; args = [| v |]; _ } -> from_json rt d v
            | e -> e));
    (* A number whose digits a constant keeps (Reify). *)
    pure "json.number" (A1 (fun text -> J.raw_number (V.to_string text)));
    pure "json.invalid(_:)" (A1 (fun message -> J.error (V.to_string message)));
    pure "json.Error.show" (A1 (fun e -> str (J.error_text e)));
    pure "json.Error.debug" (A1 (fun e -> str (J.error_text e)));
    pure "Int.to_json" (A1 (fun n -> J.con 2 "Int" n));
    pure "Int.from_json" (A1 (J.int_of "Int"));
    pure "Float.to_json" (A1 (fun f -> J.con 3 "Float" f));
    pure "Float.from_json" (A1 J.float_of);
    pure "Bool.to_json" (A1 (fun b -> J.con 1 "Bool" b));
    pure "Bool.from_json" (A1 J.bool_of);
    pure "String.to_json" (A1 (fun s -> J.con 4 "String" s));
    pure "String.from_json" (A1 J.string_of);
    pure "String.to_json_key" (A1 Fun.id);
    pure "String.from_json_key" (A1 V.ok);
    pure "Int.to_json_key" (A1 (fun n -> J.member_of_number (J.con 2 "Int" n)));
    pure "Int.from_json_key" (A1 (J.number_of_member (J.int_of "Int")));
    with_rt "List.to_json" (fun rt ->
        A2 (fun d xs -> J.con 5 "Array" (V.list (Array.map (to_json rt d) (V.to_list xs)))));
    with_rt "List.from_json" (fun rt ->
        A2
          (fun d v ->
            match v with
            | V.Con { tag = 5; args = [| List items |]; _ } ->
                all_ok rt (from_json rt d) (Pvec.to_list items) ~path:(Printf.sprintf "[%d]")
            | v -> J.expected "an array" v));
    (* A map is an object, in the map's order, whose members its keys name (D0076). *)
    with_rt "Map.to_json" (fun rt ->
        A3
          (fun kd vd m ->
            match m with
            | V.Map m ->
                object_of rt
                  (List.map (fun (k, v) -> (member rt kd k, to_json rt vd v)) (Vmap.to_list m))
            | v -> V.wrong "a Map" v));
    with_rt "Map.from_json" (fun rt ->
        A3
          (fun kd vd v ->
            match v with
            | V.Con { tag = 6; args = [| Map m |]; _ } -> (
                let entries = Vmap.to_list m in
                (* Each key's member name so far, since two names can spell one key, as "1"
                   and "01" do; the second is an error rather than a silent overwrite (D0090). *)
                let named = ref Vmap.empty in
                let entry (name, value) =
                  match key_of_member rt kd name with
                  | V.Con { tag = 0; args = [| key |]; _ } -> (
                      Cost.key rt.Rt.st !named key;
                      match Vmap.find !named key with
                      | Some first ->
                          V.err
                            (J.error
                               (Printf.sprintf "expected each key once, found the same key as %S"
                                  (V.to_string first)))
                      | None -> (
                          named := Vmap.set !named key name;
                          match from_json rt vd value with
                          | V.Con { tag = 0; args = [| value |]; _ } ->
                              V.ok (V.Tuple [| key; value |])
                          | e -> e))
                  | e -> e
                in
                let names = List.map (fun (k, _) -> V.to_string k) entries in
                match all_ok rt entry entries ~path:(List.nth names) with
                | V.Con { tag = 0; args = [| List pairs |]; _ } ->
                    V.ok
                      (V.Map
                         (Vmap.of_list
                            (List.map
                               (fun pair ->
                                 match pair with
                                 | V.Tuple [| k; v |] -> (k, v)
                                 | p -> V.wrong "a key and value" p)
                               (Pvec.to_list pairs))))
                | e -> e)
            | v -> J.expected "an object" v));
    (* A tuple is an array of its elements in order, and [()] the empty array (D0064). Each
       element's dictionary comes before the value. *)
    with_rt "Tuple.to_json" (fun rt ->
        An
          (fun args ->
            let n = Array.length args - 1 in
            let xs = V.elements n args.(n) in
            J.con 5 "Array" (V.list (Array.init n (fun i -> to_json rt args.(i) xs.(i))))));
    with_rt "Tuple.from_json" (fun rt ->
        An
          (fun args ->
            let n = Array.length args - 1 in
            match args.(n) with
            | V.Con { tag = 5; args = [| List items |]; _ } when Pvec.length items = n -> (
                let convert (i, item) = from_json rt args.(i) item in
                let items = List.mapi (fun i item -> (i, item)) (Pvec.to_list items) in
                match all_ok rt convert items ~path:(Printf.sprintf "[%d]") with
                | V.Con { tag = 0; args = [| List values |]; _ } ->
                    V.ok (if n = 0 then V.Unit else V.Tuple (Pvec.to_array values))
                | e -> e)
            | V.Con { tag = 5; args = [| List items |]; _ } ->
                V.err
                  (J.error (Printf.sprintf "expected %d elements, found %d" n (Pvec.length items)))
            | v -> J.expected "an array" v));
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
    with_rt "json.object" (fun rt ->
        An
          (fun kvs ->
            let n = Array.length kvs / 2 in
            object_of rt (List.init n (fun i -> (kvs.(2 * i), kvs.((2 * i) + 1))))));
    (* A variant type's constructor (D0074), from its name and its fields' JSON. *)
    with_rt "json.variant" (fun rt ->
        A2
          (fun name parts ->
            match tuple parts with
            | [||] -> J.con 4 "String" name
            | [| part |] -> object_of rt [ (name, part) ]
            | parts -> object_of rt [ (name, J.con 5 "Array" (V.list parts)) ]));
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
                        V.err (within rt name (if where = "" then e else within rt where e))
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
            | V.Con { tag = 6; args = [| Map ({ size = 1; _ } as m) |]; _ } -> (
                let name, body =
                  match Vmap.to_list m with
                  | [ (k, body) ] -> (V.to_string k, body)
                  | _ -> Mori_diag.Ice.fail "json.variant_of: a map of one entry has another count"
                in
                match find name with
                | None -> unknown name
                | Some (_, [||], _) ->
                    V.err (J.error ~path:name "takes no fields, so it is written as a string")
                | Some (_, ([| _ |] as converters), make) ->
                    build name converters make [ ("", body) ]
                | Some (_, converters, make) -> (
                    match body with
                    | V.Con { tag = 5; args = [| List parts |]; _ }
                      when Pvec.length parts = Array.length converters ->
                        build name converters make
                          (List.mapi (fun i p -> (string_of_int i, p)) (Pvec.to_list parts))
                    | V.Con { tag = 5; args = [| List parts |]; _ } ->
                        V.err
                          (J.error ~path:name
                             (Printf.sprintf "expected %d fields, found %d"
                                (Array.length converters) (Pvec.length parts)))
                    | body -> inside rt name (J.expected "an array of fields" body)))
            | v -> J.expected "a string or an object with one key" v));
    (* Walk the triples (name, native double flag, converter) in declaration order,
       filling the constructor arguments directly. Only native code needs the flag. *)
    with_rt "json.record" (fun rt ->
        A3
          (fun v fields make ->
            match v with
            | V.Con { tag = 6; args = [| Map m |]; _ } ->
                let fields = tuple fields in
                let args = Array.make (Array.length fields / 3) V.Unit in
                let rec go i =
                  if i = Array.length args then V.ok (Rt.call rt make args)
                  else
                    let name = fields.(3 * i) and convert = fields.((3 * i) + 2) in
                    match Vmap.find m name with
                    | None -> V.err (J.error ~path:(V.to_string name) "missing")
                    | Some field -> (
                        match Rt.call rt convert [| field |] with
                        | V.Con { tag = 0; args = [| x |]; _ } ->
                            args.(i) <- x;
                            go (i + 1)
                        | V.Con { tag = 1; args = [| e |]; _ } ->
                            V.err (within rt (V.to_string name) e)
                        | v -> V.wrong "a Result" v)
                in
                go 0
            | v -> J.expected "an object" v));
  ]
