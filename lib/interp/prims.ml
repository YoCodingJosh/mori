(* The primitives: what Core's [Prim] names and the prelude's built-in functions are
   (D0057). Each is looked up once, when the program is compiled, and given the span of
   its call, so the crash it may cause points at the source. Values arrive in parameter
   order, with any dictionaries first. *)

open Mori_diag
module V = Value
open Prim
module Smap = Map.Make (String)

(** {1 Text} *)

(* Unicode scalar values, as the byte offsets where each starts. *)
let scalar_starts s =
  let starts = ref [] in
  String.iteri (fun i c -> if Char.code c land 0xC0 <> 0x80 then starts := i :: !starts) s;
  Array.of_list (List.rev !starts)

let scalar_count s =
  let n = ref 0 in
  String.iter (fun c -> if Char.code c land 0xC0 <> 0x80 then incr n) s;
  !n

let scalars s =
  let starts = scalar_starts s in
  let n = Array.length starts in
  List.init n (fun i ->
      let stop = if i + 1 < n then starts.(i + 1) else String.length s in
      String.sub s starts.(i) (stop - starts.(i)))

(* The first [count] scalar values, or all of them. *)
let take_scalars s count =
  let starts = scalar_starts s in
  if count <= 0 then ""
  else if count >= Array.length starts then s
  else String.sub s 0 starts.(count)

let drop_last_scalars s count =
  let starts = scalar_starts s in
  let n = Array.length starts in
  if count <= 0 then s else if count >= n then "" else String.sub s 0 starts.(n - count)

(** A string as Mori code writes it, quoted with escapes, for a derived [Show] (coverage.md). *)
let quoted s =
  let b = Buffer.create (String.length s + 2) in
  Buffer.add_char b '"';
  String.iter
    (fun c ->
      match c with
      | '"' -> Buffer.add_string b "\\\""
      | '\\' -> Buffer.add_string b "\\\\"
      | '\n' -> Buffer.add_string b "\\n"
      | '\t' -> Buffer.add_string b "\\t"
      | '\r' -> Buffer.add_string b "\\r"
      | '#' -> Buffer.add_string b "#"
      | c when Char.code c < 0x20 || Char.code c = 0x7F -> Printf.bprintf b "\\u{%x}" (Char.code c)
      | c -> Buffer.add_char b c)
    s;
  Buffer.add_char b '"';
  Buffer.contents b

let is_space c = c = ' ' || c = '\t' || c = '\n' || c = '\r'

let trim_end s =
  let n = ref (String.length s) in
  while !n > 0 && is_space s.[!n - 1] do
    decr n
  done;
  String.sub s 0 !n

let split s sep =
  if sep = "" then scalars s
  else
    let n = String.length sep in
    let rec go start i acc =
      if i + n > String.length s then List.rev (String.sub s start (String.length s - start) :: acc)
      else if String.sub s i n = sep then go (i + n) (i + n) (String.sub s start (i - start) :: acc)
      else go start (i + 1) acc
    in
    go 0 0 []

let replace_all s target replacement =
  if target = "" then s else String.concat replacement (split s target)

(* The number a string reads as: optional sign, digits, no spaces. *)
let parse_int s =
  let valid =
    String.length s > 0
    &&
    let body = if s.[0] = '-' || s.[0] = '+' then String.sub s 1 (String.length s - 1) else s in
    body <> "" && String.for_all (fun c -> c >= '0' && c <= '9') body
  in
  if valid then Int64.of_string_opt s else None

let parse_float s =
  let ok =
    s <> ""
    && String.for_all
         (fun c -> (c >= '0' && c <= '9') || c = '.' || c = '-' || c = '+' || c = 'e' || c = 'E')
         s
  in
  if ok then float_of_string_opt s else None

(** {1 Showing} *)

(* A duration in the largest unit that holds it exactly (D0042). *)
let duration_text ns =
  if ns = 0L then "0s"
  else
    let units =
      [
        (3_600_000_000_000L, "h");
        (60_000_000_000L, "m");
        (1_000_000_000L, "s");
        (1_000_000L, "ms");
        (1_000L, "us");
      ]
    in
    match List.find_opt (fun (u, _) -> Int64.rem ns u = 0L) units with
    | Some (u, name) -> Int64.to_string (Int64.div ns u) ^ name
    | None -> Int64.to_string ns ^ "ns"

let show (v : V.t) =
  match v with
  | Unit -> "()"
  | Bool b -> string_of_bool b
  | Int n -> Int64.to_string n
  | Sized (s, n) -> Num.sized_text s n
  | Float f -> Num.float_text f
  | Decimal d -> Decimal.to_string d
  | Big n -> Z.to_string n
  | Str s -> s
  | Duration ns -> duration_text ns
  | Range { start; stop } -> Printf.sprintf "%Ld..<%Ld" start stop
  | v -> V.wrong "a value with a built-in Show" v

(* A dictionary's [debug] method: a [Show] dictionary is [(show, debug)] (D0071). *)
let debug_with rt dict v =
  match dict with
  | V.Tuple [| _; debug |] -> V.to_string (Rt.call rt debug [| v |])
  | d -> V.wrong "a Show dictionary" d

let show_list rt dict xs =
  "[" ^ String.concat ", " (Array.to_list (Array.map (debug_with rt dict) xs)) ^ "]"

let show_map rt kdict vdict (m : V.map) =
  if Array.length m.keys = 0 then "{}"
  else
    "{"
    ^ String.concat ", "
        (Array.to_list
           (Array.mapi
              (fun i k -> debug_with rt kdict k ^ ": " ^ debug_with rt vdict m.values.(i))
              m.keys))
    ^ "}"

(** {1 Numbers} *)

let arith at op (a : V.t) (b : V.t) : V.t =
  match (a, b) with
  | Int x, Int y ->
      Int
        (match op with
        | `Add -> Num.add at x y
        | `Sub -> Num.sub at x y
        | `Mul -> Num.mul at x y
        | `Div -> Num.div at x y
        | `Rem -> Num.rem at x y)
  | Sized (s, x), Sized (_, y) -> Sized (s, Num.sized at s op x y)
  | Decimal x, Decimal y -> (
      let zero () = V.crash at "division by zero" in
      match op with
      | `Add -> Decimal (Decimal.add x y)
      | `Sub -> Decimal (Decimal.sub x y)
      | `Mul -> Decimal (Decimal.mul x y)
      | `Div -> ( match Decimal.div x y with Some q -> Decimal q | None -> zero ())
      | `Rem -> ( match Decimal.rem x y with Some r -> Decimal r | None -> zero ()))
  | Big x, Big y -> (
      match op with
      | `Add -> Big (Z.add x y)
      | `Sub -> Big (Z.sub x y)
      | `Mul -> Big (Z.mul x y)
      | (`Div | `Rem) when Z.equal y Z.zero -> V.crash at "division by zero"
      | `Div -> Big (Z.div x y)
      | `Rem -> Big (Z.rem x y))
  | Float x, Float y ->
      Float
        (match op with
        | `Add -> x +. y
        | `Sub -> x -. y
        | `Mul -> x *. y
        | `Div -> x /. y
        | `Rem -> Float.rem x y)
  | Duration x, Duration y -> (
      match op with
      | `Add -> Duration (Num.add at x y)
      | `Sub -> Duration (Num.sub at x y)
      | `Div -> Int (Num.div at x y)
      | `Mul | `Rem -> V.wrong "a Duration operator" a)
  | Duration x, Int y -> (
      match op with
      | `Mul -> Duration (Num.mul at x y)
      | `Div -> Duration (Num.div at x y)
      | `Add | `Sub | `Rem -> V.wrong "a Duration operator" a)
  | Instant x, Duration y -> (
      match op with
      | `Add -> Instant (Num.add at x y)
      | `Sub -> Instant (Num.sub at x y)
      | `Mul | `Div | `Rem -> V.wrong "an Instant operator" a)
  | Instant x, Instant y -> (
      match op with
      | `Sub -> Duration (Num.sub at x y)
      | `Add | `Mul | `Div | `Rem -> V.wrong "an Instant operator" a)
  | a, _ -> V.wrong "a number" a

let neg at (v : V.t) : V.t =
  match v with
  | Int n -> Int (Num.neg at n)
  | Sized (s, n) -> Sized (s, Num.check at s (Int64.neg n))
  | Float f -> Float (Float.neg f)
  | Decimal d -> Decimal (Decimal.neg d)
  | Big n -> Big (Z.neg n)
  | Duration n -> Duration (Num.neg at n)
  | v -> V.wrong "a number" v

let pow at (a : V.t) (b : V.t) : V.t =
  match (a, b) with
  | Int x, Int n -> Int (Num.pow at x n)
  | Float x, Int n -> Float (Float.pow x (Int64.to_float n))
  | Big x, Int n when n >= 0L && n <= 1_000_000L -> Big (Z.pow x (Int64.to_int n))
  | Big _, Int n -> V.crash at "BigInt power %Ld is out of range" n
  | a, _ -> V.wrong "a number" a

(** {1 Lists and maps} *)

let index_crash at i n = V.crash at "index %Ld is out of bounds for a list of length %d" i n

let list_index at xs (i : int64) =
  let n = Array.length xs in
  if i < 0L || i >= Int64.of_int n then index_crash at i n else xs.(Int64.to_int i)

let list_get xs (i : int64) =
  if i < 0L || i >= Int64.of_int (Array.length xs) then V.none else V.some xs.(Int64.to_int i)

let clamp n (count : int64) =
  if count < 0L then 0 else if count > Int64.of_int n then n else Int64.to_int count

let map_find (m : V.map) key = Compare.find m key

let map_set (m : V.map) key value : V.map =
  let n = Array.length m.keys in
  let rec go i =
    if i = n then
      { V.keys = Array.append m.keys [| key |]; values = Array.append m.values [| value |] }
    else if Compare.equal m.keys.(i) key then begin
      let values = Array.copy m.values in
      values.(i) <- value;
      { m with values }
    end
    else go (i + 1)
  in
  go 0

let map_of_pairs pairs =
  List.fold_left (fun m (k, v) -> map_set m k v) { V.keys = [||]; values = [||] } pairs

let to_map = function V.Map m -> m | v -> V.wrong "a Map" v

let range_list (v : V.t) =
  match v with
  | Range { start; stop } ->
      let n = max 0 (Int64.to_int (Int64.sub stop start)) in
      Array.init n (fun i -> V.Int (Int64.add start (Int64.of_int i)))
  | List xs -> xs
  | v -> V.wrong "a range or a list" v

(* A stable sort by [key], which a [Ord] compares. *)
let sorted_by rt xs key =
  let keyed = Array.map (fun x -> (Rt.call rt key [| x |], x)) xs in
  let l = List.stable_sort (fun (a, _) (b, _) -> Compare.compare a b) (Array.to_list keyed) in
  V.of_list (List.map snd l)

(** {1 The table} *)

let entries : entry list =
  let shows =
    List.concat_map
      (fun t ->
        [
          pure (t ^ ".show") (A1 (fun v -> str (show v)));
          pure (t ^ ".debug") (A1 (fun v -> str (show v)));
        ])
      [
        "Int";
        "Int8";
        "Int16";
        "Int32";
        "Int64";
        "UInt8";
        "UInt16";
        "UInt32";
        "UInt64";
        "Float";
        "Decimal";
        "BigInt";
        "Bool";
        "Duration";
        "Range";
      ]
  in
  shows
  @ [
      (* Operators. *)
      at "+" (fun at -> A2 (arith at `Add));
      at "-" (fun at -> A2 (arith at `Sub));
      at "*" (fun at -> A2 (arith at `Mul));
      at "/" (fun at -> A2 (arith at `Div));
      at "%" (fun at -> A2 (arith at `Rem));
      at "**" (fun at -> A2 (pow at));
      at "neg" (fun at -> A1 (neg at));
      pure "not" (A1 (fun v -> bool (not (V.to_bool v))));
      pure "==" (A2 (fun a b -> bool (Compare.equal a b)));
      pure "!=" (A2 (fun a b -> bool (not (Compare.equal a b))));
      pure "<" (A2 (fun a b -> bool (Compare.compare a b < 0)));
      pure "<=" (A2 (fun a b -> bool (Compare.compare a b <= 0)));
      pure ">" (A2 (fun a b -> bool (Compare.compare a b > 0)));
      pure ">=" (A2 (fun a b -> bool (Compare.compare a b >= 0)));
      pure "Range.exclusive" (A2 (fun a b -> V.Range { start = V.to_int a; stop = V.to_int b }));
      pure "Range.inclusive"
        (A2 (fun a b -> V.Range { start = V.to_int a; stop = Int64.succ (V.to_int b) }));
      pure "Option.is_some" (A1 (function V.Con { tag = 0; _ } -> bool true | _ -> bool false));
      (* Showing. *)
      pure "String.show" (A1 Fun.id);
      pure "String.debug" (A1 (fun v -> str (quoted (V.to_string v))));
      pure "String.concat"
        (An (fun parts -> str (String.concat "" (Array.to_list (Array.map V.to_string parts)))));
      with_rt "List.show" (fun rt -> A2 (fun d xs -> str (show_list rt d (V.to_list xs))));
      with_rt "List.debug" (fun rt -> A2 (fun d xs -> str (show_list rt d (V.to_list xs))));
      with_rt "Map.show" (fun rt -> A3 (fun k v m -> str (show_map rt k v (to_map m))));
      with_rt "Map.debug" (fun rt -> A3 (fun k v m -> str (show_map rt k v (to_map m))));
      with_rt "Tuple.show" (fun rt ->
          An
            (fun args ->
              let n = Array.length args - 1 in
              match args.(n) with
              | Tuple xs ->
                  str
                    ("("
                    ^ String.concat ", " (List.init n (fun i -> debug_with rt args.(i) xs.(i)))
                    ^ ")")
              | v -> V.wrong "a tuple" v));
      with_rt "Tuple.debug" (fun rt ->
          An
            (fun args ->
              let n = Array.length args - 1 in
              match args.(n) with
              | Tuple xs ->
                  str
                    ("("
                    ^ String.concat ", " (List.init n (fun i -> debug_with rt args.(i) xs.(i)))
                    ^ ")")
              | v -> V.wrong "a tuple" v));
      (* Script scope and capabilities. *)
      pure "script.print(_:)"
        (A1
           (fun s ->
             print_string (V.to_string s);
             print_char '\n';
             V.Unit));
      pure "Stdio.print(_:)"
        (A2
           (fun _ s ->
             print_string (V.to_string s);
             print_char '\n';
             V.Unit));
      with_rt "Stdio.lines()" (fun rt ->
          A1 (fun _ -> V.of_list (List.map str (Rt.lines (Rt.input rt)))));
      with_rt "Stdio.read_all()" (fun rt -> A1 (fun _ -> str (Rt.input rt)));
      pure "script.stdin" (A0 (fun () -> V.Handle Stdio));
      with_rt "script.env" (fun rt ->
          A0
            (fun () ->
              V.Record
                {
                  type_name = "Env";
                  fields =
                    [|
                      V.Handle Fs;
                      V.Handle Net;
                      V.Handle Clock;
                      V.Handle Random;
                      V.Handle Stdio;
                      V.Handle Vars;
                      V.of_list (List.map str rt.Rt.args);
                    |];
                }));
      pure "main.failed"
        (A1
           (fun message ->
             flush stdout;
             prerr_endline ("error: " ^ V.to_string message);
             exit 1));
      (* Strings. *)
      pure "String.length()" (A1 (fun s -> int (scalar_count (V.to_string s))));
      pure "String.is_empty()" (A1 (fun s -> bool (V.to_string s = "")));
      pure "String.lower()" (A1 (fun s -> str (String.lowercase_ascii (V.to_string s))));
      pure "String.upper()" (A1 (fun s -> str (String.uppercase_ascii (V.to_string s))));
      pure "String.trim()" (A1 (fun s -> str (String.trim (V.to_string s))));
      pure "String.trim_end()" (A1 (fun s -> str (trim_end (V.to_string s))));
      pure "String.capitalized()" (A1 (fun s -> str (String.capitalize_ascii (V.to_string s))));
      pure "String.take(_:)"
        (A2 (fun s n -> str (take_scalars (V.to_string s) (Int64.to_int (V.to_int n)))));
      pure "String.drop_last(_:)"
        (A2 (fun s n -> str (drop_last_scalars (V.to_string s) (Int64.to_int (V.to_int n)))));
      pure "String.starts_with(_:)"
        (A2 (fun s p -> bool (String.starts_with ~prefix:(V.to_string p) (V.to_string s))));
      pure "String.ends_with(_:)"
        (A2 (fun s p -> bool (String.ends_with ~suffix:(V.to_string p) (V.to_string s))));
      pure "String.strip_suffix(_:)"
        (A2
           (fun s p ->
             let s = V.to_string s and p = V.to_string p in
             if String.ends_with ~suffix:p s then
               V.some (str (String.sub s 0 (String.length s - String.length p)))
             else V.none));
      pure "String.repeat(_:)"
        (A2
           (fun s n ->
             str
               (String.concat ""
                  (List.init (max 0 (Int64.to_int (V.to_int n))) (fun _ -> V.to_string s)))));
      pure "String.pad_right(_:)"
        (A2
           (fun s w ->
             let s = V.to_string s in
             let pad = Int64.to_int (V.to_int w) - scalar_count s in
             str (if pad > 0 then s ^ String.make pad ' ' else s)));
      pure "String.replace(_:with:)"
        (A3 (fun s t r -> str (replace_all (V.to_string s) (V.to_string t) (V.to_string r))));
      pure "String.chars()" (A1 (fun s -> V.of_list (List.map str (scalars (V.to_string s)))));
      pure "String.split(_:)"
        (A2 (fun s sep -> V.of_list (List.map str (split (V.to_string s) (V.to_string sep)))));
      pure "String.lines()" (A1 (fun s -> V.of_list (List.map str (Rt.lines (V.to_string s)))));
      pure "String.to_int()"
        (A1 (fun s -> V.of_option (Option.map (fun n -> V.Int n) (parse_int (V.to_string s)))));
      pure "String.to_float()"
        (A1 (fun s -> V.of_option (Option.map (fun f -> V.Float f) (parse_float (V.to_string s)))));
      (* Numbers. *)
      pure "Int.to_float()" (A1 (fun n -> V.Float (Int64.to_float (V.to_int n))));
      pure "Float.sqrt()"
        (A1 (function V.Float f -> V.Float (Float.sqrt f) | v -> V.wrong "a Float" v));
      (* C's `%.*f` rounds the exact binary value to nearest, ties to even (coverage.md). *)
      pure "Float.to_fixed(_:)"
        (A2
           (fun f n ->
             match f with
             | V.Float f -> str (Printf.sprintf "%.*f" (max 0 (Int64.to_int (V.to_int n))) f)
             | v -> V.wrong "a Float" v));
      rt_at "forall" (fun rt at ->
          A3
            (fun names sources body ->
              (match (names, sources) with
              | V.Tuple names, V.Tuple sources -> Forall.run rt ~at ~names ~sources body
              | _ -> V.wrong "a forall's names and sources" names);
              V.Unit));
      (* A failed comparison: its source, both sides, and whether it is a doc example,
         whose failure says what it expected (D0039, D0040). *)
      at "assert.failed" (fun at ->
          An
            (function
            | [| header; l; r; Str "example" |] ->
                V.crash at "> %s\nexpected: %s\nfound:    %s" (V.to_string header)
                  (Debug_text.value r) (Debug_text.value l)
            | [| header; l; r; _ |] ->
                V.crash at "assertion failed: %s\nleft:  %s\nright: %s" (V.to_string header)
                  (Debug_text.value l) (Debug_text.value r)
            | _ -> Mori_diag.Ice.fail "assert.failed takes four arguments"));
      with_rt "dbg(_:)" (fun rt ->
          A3
            (fun dict value where ->
              flush stdout;
              prerr_endline (V.to_string where ^ " = " ^ debug_with rt dict value);
              value));
      at "min(_:_:)" (fun _ -> A3 (fun _ a b -> if Compare.compare b a < 0 then b else a));
      at "max(_:_:)" (fun _ -> A3 (fun _ a b -> if Compare.compare b a > 0 then b else a));
      (* Lists. *)
      pure "List.of" (An (fun xs -> V.List xs));
      at "List.index" (fun at -> A2 (fun xs i -> list_index at (V.to_list xs) (V.to_int i)));
      at "List.set" (fun at ->
          A3
            (fun xs i v ->
              let xs = V.to_list xs in
              ignore (list_index at xs (V.to_int i));
              let copy = Array.copy xs in
              copy.(Int64.to_int (V.to_int i)) <- v;
              V.List copy));
      pure "List.length()" (A1 (fun xs -> int (Array.length (V.to_list xs))));
      pure "List.is_empty()" (A1 (fun xs -> bool (Array.length (V.to_list xs) = 0)));
      pure "List.get(_:)" (A2 (fun xs i -> list_get (V.to_list xs) (V.to_int i)));
      pure "List.last()"
        (A1
           (fun xs ->
             let xs = V.to_list xs in
             let n = Array.length xs in
             if n = 0 then V.none else V.some xs.(n - 1)));
      pure "List.take(_:)"
        (A2
           (fun xs c ->
             let xs = V.to_list xs in
             V.List (Array.sub xs 0 (clamp (Array.length xs) (V.to_int c)))));
      pure "List.drop(_:)"
        (A2
           (fun xs c ->
             let xs = V.to_list xs in
             let k = clamp (Array.length xs) (V.to_int c) in
             V.List (Array.sub xs k (Array.length xs - k))));
      pure "List.drop_last(_:)"
        (A2
           (fun xs c ->
             let xs = V.to_list xs in
             let k = clamp (Array.length xs) (V.to_int c) in
             V.List (Array.sub xs 0 (Array.length xs - k))));
      pure "List.reversed()"
        (A1
           (fun xs ->
             let xs = V.to_list xs in
             let n = Array.length xs in
             V.List (Array.init n (fun i -> xs.(n - 1 - i)))));
      pure "List.append(_:)"
        (A2 (fun xs x -> V.Tuple [| V.List (Array.append (V.to_list xs) [| x |]); V.Unit |]));
      pure "List.appended(_:)" (A2 (fun xs x -> V.List (Array.append (V.to_list xs) [| x |])));
      at "List.remove(at:)" (fun at ->
          A2
            (fun xs i ->
              let xs = V.to_list xs in
              let removed = list_index at xs (V.to_int i) in
              let k = Int64.to_int (V.to_int i) in
              let rest =
                Array.append (Array.sub xs 0 k) (Array.sub xs (k + 1) (Array.length xs - k - 1))
              in
              V.Tuple [| V.List rest; removed |]));
      with_rt "List.map(_:)" (fun rt ->
          A2 (fun xs f -> V.List (Array.map (call1 rt f) (V.to_list xs))));
      with_rt "List.filter(_:)" (fun rt ->
          A2
            (fun xs f ->
              V.of_list
                (List.filter (fun x -> V.to_bool (call1 rt f x)) (Array.to_list (V.to_list xs)))));
      with_rt "List.filter_map(_:)" (fun rt ->
          A2
            (fun xs f ->
              V.of_list
                (List.filter_map
                   (fun x ->
                     match call1 rt f x with
                     | V.Con { tag = 0; args = [| v |]; _ } -> Some v
                     | _ -> None)
                   (Array.to_list (V.to_list xs)))));
      with_rt "List.find(_:)" (fun rt ->
          A2
            (fun xs f ->
              V.of_option (Array.find_opt (fun x -> V.to_bool (call1 rt f x)) (V.to_list xs))));
      with_rt "List.count(_:)" (fun rt ->
          A2
            (fun xs f ->
              int
                (Array.fold_left
                   (fun n x -> if V.to_bool (call1 rt f x) then n + 1 else n)
                   0 (V.to_list xs))));
      with_rt "List.all(_:)" (fun rt ->
          A2 (fun xs f -> bool (Array.for_all (fun x -> V.to_bool (call1 rt f x)) (V.to_list xs))));
      with_rt "List.any(_:)" (fun rt ->
          A2 (fun xs f -> bool (Array.exists (fun x -> V.to_bool (call1 rt f x)) (V.to_list xs))));
      with_rt "List.fold(_:_:)" (fun rt ->
          A3 (fun xs init f -> Array.fold_left (call2 rt f) init (V.to_list xs)));
      pure "List.enumerate()"
        (A1 (fun xs -> V.List (Array.mapi (fun i x -> V.Tuple [| int i; x |]) (V.to_list xs))));
      pure "List.zip(_:)"
        (A2
           (fun xs ys ->
             let xs = V.to_list xs and ys = V.to_list ys in
             V.List
               (Array.init
                  (min (Array.length xs) (Array.length ys))
                  (fun i -> V.Tuple [| xs.(i); ys.(i) |]))));
      with_rt "List.sorted_by(_:)" (fun rt -> A3 (fun _ xs key -> sorted_by rt (V.to_list xs) key));
      with_rt "List.group_by(_:)" (fun rt ->
          A3
            (fun _ xs key ->
              let groups =
                Array.fold_left
                  (fun m x ->
                    let k = call1 rt key x in
                    let existing = match map_find m k with Some (V.List l) -> l | _ -> [||] in
                    map_set m k (V.List (Array.append existing [| x |])))
                  { V.keys = [||]; values = [||] } (V.to_list xs)
              in
              V.Map groups));
      pure "List.contains(_:)"
        (A3 (fun _ xs x -> bool (Array.exists (Compare.equal x) (V.to_list xs))));
      pure "List.index_of(_:)"
        (A3
           (fun _ xs x ->
             let xs = V.to_list xs in
             let rec go i =
               if i = Array.length xs then V.none
               else if Compare.equal xs.(i) x then V.some (int i)
               else go (i + 1)
             in
             go 0));
      pure "List.max()"
        (A2
           (fun _ xs ->
             V.of_option
               (Array.fold_left
                  (fun best x ->
                    match best with
                    | Some b when Compare.compare x b <= 0 -> best
                    | Some _ | None -> Some x)
                  None (V.to_list xs))));
      pure "List.min()"
        (A2
           (fun _ xs ->
             V.of_option
               (Array.fold_left
                  (fun best x ->
                    match best with
                    | Some b when Compare.compare x b >= 0 -> best
                    | Some _ | None -> Some x)
                  None (V.to_list xs))));
      pure "List[List[T]].flatten()"
        (A1 (fun xss -> V.List (Array.concat (List.map V.to_list (Array.to_list (V.to_list xss))))));
      pure "List[String].join(_:)"
        (A2
           (fun xs sep ->
             str
               (String.concat (V.to_string sep)
                  (List.map V.to_string (Array.to_list (V.to_list xs))))));
      at "List[Int].sum()" (fun at ->
          A1 (fun xs -> Array.fold_left (arith at `Add) (V.Int 0L) (V.to_list xs)));
      at "List[Float].sum()" (fun at ->
          A1 (fun xs -> Array.fold_left (arith at `Add) (V.Float 0.) (V.to_list xs)));
      (* Ranges. *)
      pure "Range.contains(_:)"
        (A2
           (fun r n ->
             match r with
             | V.Range { start; stop } ->
                 let n = V.to_int n in
                 bool (n >= start && n < stop)
             | v -> V.wrong "a Range" v));
      with_rt "Range.map(_:)" (fun rt ->
          A2 (fun r f -> V.List (Array.map (call1 rt f) (range_list r))));
      with_rt "Range.filter(_:)" (fun rt ->
          A2
            (fun r f ->
              V.of_list
                (List.filter (fun x -> V.to_bool (call1 rt f x)) (Array.to_list (range_list r)))));
      pure "Range.to_list()" (A1 (fun r -> V.List (range_list r)));
      (* Maps. *)
      pure "Map.of"
        (An
           (fun kvs ->
             let n = Array.length kvs / 2 in
             V.Map (map_of_pairs (List.init n (fun i -> (kvs.(2 * i), kvs.((2 * i) + 1)))))));
      at "Map.index" (fun at ->
          A2
            (fun m k ->
              match map_find (to_map m) k with
              | Some v -> v
              | None ->
                  V.crash at "key %s is not in the map"
                    (match k with V.Str s -> quoted s | k -> show k)));
      pure "Map.set" (A3 (fun m k v -> V.Map (map_set (to_map m) k v)));
      pure "Map.from_list(_:)"
        (A1
           (fun pairs ->
             V.Map
               (map_of_pairs
                  (List.map
                     (function V.Tuple [| k; v |] -> (k, v) | v -> V.wrong "a pair" v)
                     (Array.to_list (V.to_list pairs))))));
      pure "Map.length()" (A1 (fun m -> int (Array.length (to_map m).keys)));
      pure "Map.is_empty()" (A1 (fun m -> bool (Array.length (to_map m).keys = 0)));
      pure "Map.get(_:)" (A2 (fun m k -> V.of_option (map_find (to_map m) k)));
      pure "Map.get(_:default:)" (A3 (fun m k d -> Option.value (map_find (to_map m) k) ~default:d));
      pure "Map.contains_key(_:)" (A2 (fun m k -> bool (Option.is_some (map_find (to_map m) k))));
      pure "Map.keys()" (A1 (fun m -> V.List (Array.copy (to_map m).keys)));
      pure "Map.values()" (A1 (fun m -> V.List (Array.copy (to_map m).values)));
      pure "Map.entries()"
        (A1
           (fun m ->
             let m = to_map m in
             V.List (Array.mapi (fun i k -> V.Tuple [| k; m.values.(i) |]) m.keys)));
      pure "Map.remove(_:)"
        (A2
           (fun m k ->
             let m = to_map m in
             let keep = ref [] and removed = ref None in
             Array.iteri
               (fun i key ->
                 if Compare.equal key k then removed := Some m.values.(i)
                 else keep := (key, m.values.(i)) :: !keep)
               m.keys;
             let rest = List.rev !keep in
             V.Tuple
               [|
                 V.Map
                   {
                     keys = Array.of_list (List.map fst rest);
                     values = Array.of_list (List.map snd rest);
                   };
                 V.of_option !removed;
               |]));
      (* Options and results. *)
      with_rt "Option.map(_:)" (fun rt ->
          A2
            (fun o f ->
              match o with V.Con { tag = 0; args = [| v |]; _ } -> V.some (call1 rt f v) | o -> o));
      pure "Option.ok_or(_:)"
        (A2
           (fun o e -> match o with V.Con { tag = 0; args = [| v |]; _ } -> V.ok v | _ -> V.err e));
      with_rt "Result.map(_:)" (fun rt ->
          A2
            (fun r f ->
              match r with V.Con { tag = 0; args = [| v |]; _ } -> V.ok (call1 rt f v) | r -> r));
      with_rt "Result.map_err(_:)" (fun rt ->
          A2
            (fun r f ->
              match r with V.Con { tag = 1; args = [| e |]; _ } -> V.err (call1 rt f e) | r -> r));
      pure "Result.all(_:)"
        (A1
           (fun rs ->
             let rec go acc = function
               | [] -> V.ok (V.of_list (List.rev acc))
               | V.Con { tag = 0; args = [| v |]; _ } :: rest -> go (v :: acc) rest
               | e :: _ -> e
             in
             go [] (Array.to_list (V.to_list rs))));
    ]

let table =
  List.fold_left
    (fun m (name, make) -> Smap.add name make m)
    Smap.empty
    (entries @ Prims_regex.entries @ Prims_json.entries @ Prims_caps.entries @ Prims_bytes.entries
   @ Prims_sigils.entries @ Prims_numbers.entries)

(** The code of primitive [name] called at [at] with [args]. *)
let compile rt name at (args : (V.frame -> V.t) list) : V.frame -> V.t =
  match Smap.find_opt name table with
  | None -> Ice.fail "primitive `%s` is not implemented" name
  | Some make -> (
      match (make (Rt.at_site rt at) at, args) with
      | A0 f, [] -> fun _ -> f ()
      | A1 f, [ a ] -> fun fr -> f (a fr)
      | A2 f, [ a; b ] ->
          fun fr ->
            let x = a fr in
            f x (b fr)
      | A3 f, [ a; b; c ] ->
          fun fr ->
            let x = a fr in
            let y = b fr in
            f x y (c fr)
      | An f, args ->
          let args = Array.of_list args in
          fun fr -> f (Array.map (fun a -> a fr) args)
      | (A0 _ | A1 _ | A2 _ | A3 _), _ ->
          Ice.fail "primitive `%s` takes another number of arguments than %d" name
            (List.length args))

(** Whether the interpreter provides primitive [name]. *)
let mem name = Smap.mem name table
