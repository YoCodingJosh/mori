(* The prelude's types with sigils (coverage.md, Prelude types with sigils; D0024): `Url`,
   `Version` and `Date`. Their parsers share the checks the type checker runs on the sigil
   literals (Mori_types.Sigils), so a message reads the same at compile time and at run
   time. A value shows as its text, and so does its `debug` (D0071).

   A `Version` orders by semantic versioning's precedence: its numbers, then a release after
   any pre-release of it, then pre-release identifiers one by one, numbers before words and
   numbers by value. Its text comes last, so two versions differing only in build metadata
   are told apart. *)

open Prim
module V = Value
module Sigils = Mori_types.Sigils

let error type_name message = V.Record { type_name; fields = [| V.Str message |] }
let one_text type_name text = V.Record { type_name; fields = [| V.Str text |] }
let url text = match Sigils.url text with Ok () -> Ok (one_text "Url" text) | Error m -> Error m

let date text =
  match Sigils.date text with
  | Ok () -> (
      match String.split_on_char '-' text with
      | [ y; m; d ] ->
          Ok
            (V.Record
               {
                 type_name = "Date";
                 fields = Array.map (fun s -> V.Int (int_of_string s)) [| y; m; d |];
               })
      | _ -> Mori_diag.Ice.fail "Prims_sigils.date: an accepted date has three parts")
  | Error m -> Error m

let identifier s =
  if s <> "" && String.for_all (fun c -> c >= '0' && c <= '9') s then
    match Int64.of_string_opt s with
    | Some n -> V.Con { tag = 0; name = "Number"; args = [| V.int64 n |] }
    | None -> V.Con { tag = 1; name = "Word"; args = [| V.Str s |] }
  else V.Con { tag = 1; name = "Word"; args = [| V.Str s |] }

let version text =
  match Sigils.version text with
  | Error m -> Error m
  | Ok () -> (
      let without_build =
        match String.index_opt text '+' with Some i -> String.sub text 0 i | None -> text
      in
      let core, pre =
        match String.index_opt without_build '-' with
        | Some i ->
            ( String.sub without_build 0 i,
              V.Con
                {
                  tag = 0;
                  name = "Pre";
                  args =
                    [|
                      V.list
                        (Array.of_list
                           (List.map identifier
                              (String.split_on_char '.'
                                 (String.sub without_build (i + 1)
                                    (String.length without_build - i - 1)))));
                    |];
                } )
        | None -> (without_build, V.Con { tag = 1; name = "Release"; args = [||] })
      in
      match List.map Int64.of_string_opt (String.split_on_char '.' core) with
      | [ Some major; Some minor; Some patch ] ->
          Ok
            (V.Record
               {
                 type_name = "Version";
                 fields = [| V.int64 major; V.int64 minor; V.int64 patch; pre; V.Str text |];
               })
      | _ -> Error (Printf.sprintf "`%s` has a number too large for an `Int`" text))

let text_of = function
  | V.Record { type_name = "Url" | "UrlError" | "VersionError" | "DateError"; fields = [| Str s |] }
    ->
      s
  | V.Record { type_name = "Version"; fields = [| _; _; _; _; Str s |] } -> s
  | V.Record { type_name = "Date"; fields = [| Int y; Int m; Int d |] } ->
      Printf.sprintf "%04d-%02d-%02d" y m d
  | v -> V.wrong "a Url, Version or Date" v

let parse type_name make =
  A1
    (fun t ->
      match make (V.to_string t) with
      | Ok v -> V.ok v
      | Error m -> V.err (error (type_name ^ "Error") m))

(* A sigil's text was accepted while checking, so it parses. *)
let sigil make =
  A1
    (fun t ->
      match make (V.to_string t) with
      | Ok v -> v
      | Error m -> Mori_diag.Ice.fail "a sigil literal the checker accepted is rejected: %s" m)

let entries : entry list =
  List.concat_map
    (fun (type_name, sigil_name, make) ->
      [
        pure (type_name ^ ".parse(_:)") (parse type_name make);
        pure ("~" ^ sigil_name) (sigil make);
        pure (type_name ^ ".show") (A1 (fun v -> str (text_of v)));
        pure (type_name ^ ".debug") (A1 (fun v -> str (text_of v)));
        pure (type_name ^ "Error.show") (A1 (fun v -> str (text_of v)));
        pure (type_name ^ "Error.debug") (A1 (fun v -> str (text_of v)));
        pure (type_name ^ ".to_json") (A1 (fun v -> Json_rt.con 4 "String" (V.Str (text_of v))));
        pure (type_name ^ ".from_json")
          (A1
             (fun j ->
               match j with
               | V.Con { tag = 4; args = [| Str s |]; _ } -> (
                   match make s with Ok v -> V.ok v | Error m -> V.err (Json_rt.error m))
               | j -> Json_rt.expected "a string" j));
      ])
    [ ("Url", "u", url); ("Version", "v", version); ("Date", "d", date) ]
  @ [
      (* A program's own sigil, while the comptime phase runs code that uses it: its
         literal is the value in its [Ok] (D0024). *)
      at "comptime.unwrap" (fun at ->
          A1
            (function
            | V.Con { tag = 0; args = [| v |]; _ } -> v
            | V.Con { tag = 1; args = [| Str m |]; _ } -> V.crash at "%s" m
            | v -> V.wrong "a sigil's Result" v));
      pure "Bytes.raw" (A1 (fun s -> V.Bytes (V.to_string s)));
    ]
