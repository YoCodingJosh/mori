(* Property tests (D0039). `forall x: T, y in e { ... }` runs its body for 100 cases. `x: T`
   draws from a type: Int, Float, String, Bool, and lists, options and tuples of these; `y
   in e` draws from a range or list. Case [i] draws values of size [i], so the first cases
   are small. The random numbers come from a seed taken from the test's name, so every run
   draws the same cases. A failing case is shrunk to a smallest one that still fails, and
   the failure names it, with the seed. *)

module V = Value

let cases = 100

type gen =
  | Int
  | Float
  | String
  | Bool
  | List of gen
  | Option of gen
  | Tuple of gen list
  | From_range of int64 * int64  (** a range's first and last elements, both included *)
  | From_list of V.t array

(** {1 Types} *)

(* A type as Ty_print writes it: `Int`, `List[String?]`, `(Int, Bool)`. *)
let parse_type text =
  let n = String.length text in
  let fail () =
    Mori_diag.Ice.fail "Forall.parse_type: cannot draw a `%s`; the checker should refuse it" text
  in
  let rec ty i =
    let base, i =
      if i < n && text.[i] = '(' then
        let rec elements acc i =
          let t, i = ty i in
          if i < n && text.[i] = ',' then elements (t :: acc) (skip (i + 1))
          else if i < n && text.[i] = ')' then (Tuple (List.rev (t :: acc)), i + 1)
          else fail ()
        in
        elements [] (i + 1)
      else
        let j = ref i in
        while
          !j < n
          &&
          match text.[!j] with
          | 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '_' | '.' -> true
          | _ -> false
        do
          incr j
        done;
        let name = String.sub text i (!j - i) in
        let arg, i =
          if !j < n && text.[!j] = '[' then
            let t, k = ty (!j + 1) in
            if k < n && text.[k] = ']' then (Some t, k + 1) else fail ()
          else (None, !j)
        in
        match (name, arg) with
        | "Int", None -> (Int, i)
        | "Float", None -> (Float, i)
        | "String", None -> (String, i)
        | "Bool", None -> (Bool, i)
        | "List", Some t -> (List t, i)
        | "Option", Some t -> (Option t, i)
        | _ -> fail ()
    in
    postfix base i
  and postfix t i = if i < n && text.[i] = '?' then postfix (Option t) (i + 1) else (t, i)
  and skip i = if i < n && text.[i] = ' ' then skip (i + 1) else i in
  match ty 0 with t, i when i = n -> t | _ -> fail ()

(** {1 Random numbers} *)

(* SplitMix64, written out so the cases stay the same whatever the OCaml version. *)
type rng = { mutable state : int64 }

let next r =
  r.state <- Int64.add r.state 0x9E3779B97F4A7C15L;
  let z = r.state in
  let z = Int64.mul (Int64.logxor z (Int64.shift_right_logical z 30)) 0xBF58476D1CE4E5B9L in
  let z = Int64.mul (Int64.logxor z (Int64.shift_right_logical z 27)) 0x94D049BB133111EBL in
  Int64.logxor z (Int64.shift_right_logical z 31)

(* A number in [0, n). *)
let below r n = if n <= 0 then 0 else Int64.to_int (Int64.unsigned_rem (next r) (Int64.of_int n))
let between r lo hi = lo + below r (hi - lo + 1)

(* FNV-1a, so a test's seed depends only on its name. *)
let seed_of name =
  String.fold_left
    (fun h c -> Int64.mul (Int64.logxor h (Int64.of_int (Char.code c))) 0x100000001b3L)
    0xcbf29ce484222325L name

(** {1 Drawing} *)

(* A few ASCII letters and two wider scalar values, so equal strings are common and UTF-8
   gets exercised. *)
let pieces = [| "a"; "b"; "c"; " "; "Z"; "0"; "é"; "森" |]

let rec draw r size (g : gen) : V.t =
  match g with
  | Int -> V.Int (between r (-size) size)
  | Float -> V.Float (float_of_int (between r (-100 * size) (100 * size)) /. 100.0)
  | String ->
      V.Str
        (String.concat ""
           (List.init (below r (1 + (size / 8))) (fun _ -> pieces.(below r (Array.length pieces)))))
  | Bool -> V.Bool (below r 2 = 1)
  | List g -> V.list (Array.init (below r (1 + (size / 4))) (fun _ -> draw r size g))
  | Option g -> if below r 4 = 0 then V.none else V.some (draw r size g)
  | Tuple gs -> V.Tuple (Array.of_list (List.map (draw r size) gs))
  | From_range (first, last) -> (
      (* How many numbers the range holds, as an unsigned count; [Int]'s whole range holds
         2^64, which wraps to 0, and any number is in it. *)
      match Int64.succ (Int64.sub last first) with
      | 0L -> V.int64 (next r)
      | count -> V.int64 (Int64.add first (Int64.unsigned_rem (next r) count)))
  | From_list vs -> vs.(below r (Array.length vs))

(** {1 Shrinking} *)

let without i xs = Array.of_list (List.filteri (fun j _ -> j <> i) (Array.to_list xs))

let scalars s =
  let rec go i acc =
    if i >= String.length s then List.rev acc
    else
      let d = String.get_utf_8_uchar s i in
      let n = Uchar.utf_decode_length d in
      go (i + n) (String.sub s i n :: acc)
  in
  go 0 []

(* Smaller values to try in place of [v], smallest first. *)
let rec smaller (g : gen) (v : V.t) : V.t list =
  let distinct vs = List.filter (fun c -> Compare.compare c v <> 0) vs in
  match (g, v) with
  | Int, (Int _ | Wide _) ->
      let n = V.to_int v in
      if n = 0L then []
      else
        distinct
          ([ V.Int 0 ]
          @ (if n < 0L then [ V.int64 (Int64.neg n) ] else [])
          @ [ V.int64 (Int64.div n 2L); V.int64 (Int64.sub n (if n > 0L then 1L else -1L)) ])
  | Float, Float x -> distinct [ V.Float 0.0; V.Float (Float.trunc x); V.Float (x /. 2.0) ]
  | String, Str s ->
      let parts = scalars s in
      let n = List.length parts in
      distinct
        (V.Str ""
        :: V.Str (String.concat "" (List.filteri (fun i _ -> i < n / 2) parts))
        :: List.init n (fun i -> V.Str (String.concat "" (List.filteri (fun j _ -> j <> i) parts)))
        )
  | Bool, Bool true -> [ V.Bool false ]
  | List g, List vec ->
      let xs = Pvec.to_array vec in
      let n = Array.length xs in
      if n = 0 then []
      else
        distinct
          ([
             V.list [||];
             V.list (Array.sub xs 0 (n / 2));
             V.list (Array.sub xs (n / 2) (n - (n / 2)));
           ]
          @ List.init n (fun i -> V.list (without i xs))
          @ List.concat
              (List.init n (fun i ->
                   List.map
                     (fun c ->
                       let ys = Array.copy xs in
                       ys.(i) <- c;
                       V.list ys)
                     (smaller g xs.(i)))))
  | Option _, Con { tag = 1; _ } -> []
  | Option g, Con { args = [| x |]; _ } -> V.none :: List.map V.some (smaller g x)
  | Tuple gs, Tuple xs ->
      List.concat
        (List.mapi
           (fun i g ->
             List.map
               (fun c ->
                 let ys = Array.copy xs in
                 ys.(i) <- c;
                 V.Tuple ys)
               (smaller g xs.(i)))
           gs)
  | From_range (start, _), (Int _ | Wide _) ->
      let n = V.to_int v in
      distinct
        (List.filter
           (fun c ->
             let m = V.to_int c in
             m >= start && m < n)
           [ V.int64 start; V.int64 (Int64.div (Int64.add start n) 2L); V.int64 (Int64.sub n 1L) ])
  | From_list vs, v -> (
      match Array.find_index (fun x -> Compare.equal x v) vs with
      | Some i when i > 0 -> distinct [ vs.(0); vs.(i / 2); vs.(i - 1) ]
      | Some _ | None -> [])
  | (Int | Float | String | Bool | List _ | Option _ | Tuple _ | From_range _), _ -> []

(** {1 Running} *)

let gen_of (source : V.t) : gen =
  match source with
  | Tuple [| Str "type"; Str text |] -> parse_type text
  | Tuple [| Str "in"; Range _ as range |] -> (
      match V.range_ends range with
      | Some (first, last) -> From_range (first, last)
      | None -> From_list [||])
  | Tuple [| Str "in"; List vs |] -> From_list (Pvec.to_array vs)
  | v -> V.wrong "a forall source" v

type failure = { values : V.t array; crashed : Rt.crashed }

(* The failure the body gives for [values], if any. *)
let attempt (rt : Rt.t) body values =
  match Rt.catching rt (fun () -> Rt.call rt body values) with
  | Ok _ -> None
  | Error crashed -> Some { values; crashed }

(* Tries smaller values one binding at a time, keeping any that still fail, until none do. *)
let shrink rt body gens (first : failure) =
  let budget = ref 2000 in
  let rec improve (best : failure) =
    let rec try_binding j =
      if j = Array.length gens then best
      else
        let rec try_candidates = function
          | [] -> try_binding (j + 1)
          | c :: rest -> (
              decr budget;
              if !budget < 0 then best
              else
                let values = Array.copy best.values in
                values.(j) <- c;
                match attempt rt body values with
                | Some f -> improve f
                | None -> try_candidates rest)
        in
        try_candidates (smaller gens.(j) best.values.(j))
    in
    try_binding 0
  in
  improve first

let is_empty = function
  | From_list [||] -> true
  | From_range _ -> false
  | Int | Float | String | Bool | List _ | Option _ | Tuple _ | From_list _ -> false

(** Runs [body] on [cases] drawn cases; a failing one crashes with its smallest case. *)
let run (rt : Rt.t) ~at ~names ~sources body =
  let names = Array.map V.to_string names and gens = Array.map gen_of sources in
  Array.iteri
    (fun i g -> if is_empty g then V.crash at "`%s` has nothing to draw from" names.(i))
    gens;
  let seed = seed_of rt.st.test_name in
  let r = { state = seed } in
  let rec go i =
    if i = cases then rt.st.cases <- rt.st.cases + cases
    else
      let values = Array.map (draw r i) gens in
      match attempt rt body values with
      | None -> go (i + 1)
      | Some f ->
          rt.st.cases <- rt.st.cases + i + 1;
          let f = shrink rt body gens f in
          let case =
            String.concat ", "
              (Array.to_list
                 (Array.mapi (fun j n -> n ^ " = " ^ Debug_text.value f.values.(j)) names))
          in
          raise
            (V.Crash
               {
                 message =
                   Printf.sprintf "%s\nwith %s (seed %016Lx, case %d)" f.crashed.message case seed
                     (i + 1);
                 at = f.crashed.at;
                 inner = f.crashed.calls;
               })
  in
  go 0
