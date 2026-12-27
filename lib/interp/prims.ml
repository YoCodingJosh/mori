(* The primitives: what Core's [Prim] names and the prelude's built-in functions are
   (D0057). Each is looked up once, when the program is compiled, and given the span of
   its call, so the crash it may cause points at the source. Values arrive in parameter
   order, with any dictionaries first. *)

open Mori_diag
module V = Value
open Prim

(** {1 Text} *)

let scalar_start c = Char.code c land 0xC0 <> 0x80
let rec boundary s i = if i = String.length s || scalar_start s.[i] then i else boundary s (i + 1)

let scalar_count s =
  let n = ref 0 in
  String.iter (fun c -> if scalar_start c then incr n) s;
  !n

let chars s =
  let pos = ref (boundary s 0) in
  V.List
    (Pvec.init (scalar_count s) (fun _ ->
         let start = !pos in
         pos := boundary s (start + 1);
         str (String.sub s start (!pos - start))))

(* Walk from the end the count refers to. The byte length bounds the scalar count,
   so even a count too large for a host int needs no separate pass. *)
let take_scalars s count =
  let len = String.length s in
  let rec take i left =
    if i = len then s
    else if left = 0 then String.sub s 0 i
    else take (boundary s (i + 1)) (left - 1)
  in
  let n = clamp len count in
  if n = len then s else take 0 n

let drop_scalars s count =
  let len = String.length s in
  let rec drop i left =
    if i = len then ""
    else if left = 0 then String.sub s i (len - i)
    else drop (boundary s (i + 1)) (left - 1)
  in
  let n = clamp len count in
  if n = 0 then s else if n = len then "" else drop 0 n

let drop_last_scalars s count =
  let len = String.length s in
  let rec drop i left =
    if i = 0 then ""
    else if left = 0 then String.sub s 0 i
    else drop (i - 1) (if scalar_start s.[i - 1] then left - 1 else left)
  in
  let n = clamp len count in
  if n = 0 then s else if n = len then "" else drop len n

(* Charge the result before narrowing or multiplying the count (D0086). Fill a single
   buffer by doubling the initialized prefix, then hand it over as an immutable string. *)
let repeat rt at s count =
  let width = String.length s in
  if width = 0 || count <= 0L then ""
  else if count = 1L then s
  else begin
    let times =
      allocation_count rt at ~limit:(Sys.max_string_length / width) ~bytes:(Float.of_int width)
        count
    in
    let len = width * times in
    let out = Bytes.create len in
    Bytes.blit_string s 0 out 0 width;
    let rec fill pos =
      if pos < len then begin
        let n = min pos (len - pos) in
        Bytes.blit out 0 out pos n;
        fill (pos + n)
      end
    in
    fill width;
    Bytes.unsafe_to_string out
  end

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

let trim_start s =
  let len = String.length s in
  let n = ref 0 in
  while !n < len && is_space s.[!n] do
    incr n
  done;
  String.sub s !n (len - !n)

let split s sep =
  match String.length sep with
  | 0 -> chars s
  | 1 -> V.of_list (List.map str (String.split_on_char sep.[0] s))
  | _ -> V.of_list (List.map str (String.split_all ~sep s))

(* Copy spans from the input, without building a list of substrings for [String.concat]. *)
let replace_all (rt : Rt.t) s target replacement =
  if target = "" then s
  else
    let find =
      if String.length target = 1 then fun start -> String.index_from_opt s start target.[0]
      else
        let search = String.find_first ~sub:target in
        fun start -> search ~start s
    in
    match find 0 with
    | None -> s
    | Some first ->
        let out = Buffer.create (String.length s) in
        let rec copy start at =
          Buffer.add_substring out s start (at - start);
          Buffer.add_string out replacement;
          (* The result can be far longer than either text. *)
          Rt.work rt.st (String.length replacement);
          let start = at + String.length target in
          match find start with
          | Some at -> copy start at
          | None -> Buffer.add_substring out s start (String.length s - start)
        in
        copy 0 first;
        Buffer.contents out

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

let show (v : V.t) =
  match v with
  | Unit -> "()"
  | Bool b -> string_of_bool b
  | Int n -> Int.to_string n
  | Wide n -> Int64.to_string n
  | Sized (s, n) -> Num.sized_text s n
  | Float f -> Num.float_text f
  | Decimal d -> Decimal.to_string d
  | Big n -> Z.to_string n
  | Str s -> s
  | Duration ns -> V.duration_text ns
  | Range { start; stop; inclusive } ->
      Printf.sprintf "%Ld%s%Ld" start (if inclusive then "..=" else "..<") stop
  | v -> V.wrong "a value with a built-in Show" v

(* Writing a long number's digits takes far longer than reading it. *)
let show_number (rt : Rt.t) (v : V.t) =
  (match v with
  | Big n -> Cost.big_text rt.st n
  | Decimal d -> Cost.decimal_text rt.st d d.places
  | _ -> ());
  show v

(* A dictionary's [debug] method: a [Show] dictionary is [(show, debug)] (D0071). *)
let debug_with rt dict v =
  match dict with
  | V.Tuple [| _; debug |] -> V.to_string (Rt.call rt debug [| v |])
  | d -> V.wrong "a Show dictionary" d

(* A tuple's primitives get each element's dictionary, then the tuple: [(1, "a")], with
   each element as it shows inside another value, and [()] for the tuple of none. *)
let show_tuple rt args =
  let n = Array.length args - 1 in
  let xs = V.elements n args.(n) in
  "(" ^ String.concat ", " (List.init n (fun i -> debug_with rt args.(i) xs.(i))) ^ ")"

let show_list rt dict xs =
  "[" ^ String.concat ", " (Array.to_list (Array.map (debug_with rt dict) xs)) ^ "]"

let show_map rt kdict vdict (m : V.map) =
  if m.size = 0 then "{}"
  else
    "{"
    ^ String.concat ", "
        (List.map
           (fun (k, v) -> debug_with rt kdict k ^ ": " ^ debug_with rt vdict v)
           (Vmap.to_list m))
    ^ "}"

(** {1 Numbers} *)

let arith (rt : Rt.t) at op (a : V.t) (b : V.t) : V.t =
  match (a, b) with
  | (Int _ | Wide _), (Int _ | Wide _) ->
      let x = V.to_int a and y = V.to_int b in
      V.int64
        (match op with
        | `Add -> Num.add at x y
        | `Sub -> Num.sub at x y
        | `Mul -> Num.mul at x y
        | `Div -> Num.div at x y
        | `Rem -> Num.rem at x y)
  | Sized (s, x), Sized (_, y) -> Sized (s, Num.sized at s op x y)
  | Decimal x, Decimal y -> (
      Cost.decimal rt.st op x y;
      let zero () = V.crash at "division by zero" in
      Too_big.crash_at at @@ fun () : V.t ->
      match op with
      | `Add -> Decimal (Decimal.add x y)
      | `Sub -> Decimal (Decimal.sub x y)
      | `Mul ->
          if x.places > Num.max_count - y.places then V.crash at "out of memory";
          Decimal (Decimal.mul x y)
      | `Div -> ( match Decimal.div x y with Some q -> Decimal q | None -> zero ())
      | `Rem -> ( match Decimal.rem x y with Some r -> Decimal r | None -> zero ()))
  | Big x, Big y -> (
      Cost.big rt.st op x y;
      Too_big.crash_at at @@ fun () : V.t ->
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
      | `Div -> V.int64 (Num.div at x y)
      | `Mul | `Rem -> V.wrong "a Duration operator" a)
  | Duration x, (Int _ | Wide _) -> (
      let y = V.to_int b in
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

(* The commonest operators, with a path for two [Int]s that fit in 63 bits. A sum or a
   difference of two such fits in 64, so when it leaves 63 bits it is made again as a
   [Wide] one; a product of two under [small_limit] fits, and any other goes through [arith],
   which checks 64. An OCaml int has 63 bits here, and 31 in the playground's WebAssembly. *)

let add rt at a b =
  match (a, b) with
  | V.Int x, V.Int y ->
      let r = x + y in
      (* Overflow when both operands have one sign and the result the other. *)
      if x lxor r land (y lxor r) < 0 then V.int64 (Int64.add (Int64.of_int x) (Int64.of_int y))
      else V.Int r
  | a, b -> arith rt at `Add a b

let sub rt at a b =
  match (a, b) with
  | V.Int x, V.Int y ->
      let r = x - y in
      if x lxor y land (x lxor r) < 0 then V.int64 (Int64.sub (Int64.of_int x) (Int64.of_int y))
      else V.Int r
  | a, b -> arith rt at `Sub a b

(* 2^30 when an int has 63 bits, 2^14 when it has 31. *)
let small_limit = 1 lsl ((Sys.int_size - 2) / 2)
let small n = n >= -small_limit && n <= small_limit

let mul rt at a b =
  match (a, b) with
  | V.Int x, V.Int y when small x && small y -> V.Int (x * y)
  | a, b -> arith rt at `Mul a b

(* Dividing by 0 crashes and by -1 can overflow, so both take the checked path. OCaml's
   [/] and [mod] truncate toward zero, as Mori's do. *)
let div rt at a b =
  match (a, b) with
  | V.Int x, V.Int y when y <> 0 && y <> -1 -> V.Int (x / y)
  | a, b -> arith rt at `Div a b

let rem rt at a b =
  match (a, b) with
  | V.Int x, V.Int y when y <> 0 && y <> -1 -> V.Int (x mod y)
  | a, b -> arith rt at `Rem a b

(* `<` and `<=`. On two Floats they are IEEE 754's, and false when either is a NaN, where everything
   else that orders gives a NaN a place (D0173). So `a > b` is [less b a], and never [not]. *)
let less st a b =
  match (a, b) with
  | V.Int x, V.Int y -> x < y
  | V.Float x, V.Float y -> x < y
  | a, b -> Cost.compare st a b < 0

let less_equal st a b =
  match (a, b) with
  | V.Int x, V.Int y -> x <= y
  | V.Float x, V.Float y -> x <= y
  | a, b -> Cost.compare st a b <= 0

let neg at (v : V.t) : V.t =
  match v with
  | Int _ | Wide _ -> V.int64 (Num.neg at (V.to_int v))
  | Sized (s, n) -> Sized (s, Num.sized at s `Sub 0L n)
  | Float f -> Float (Float.neg f)
  | Decimal d -> Decimal (Decimal.neg d)
  | Big n -> Big (Z.neg n)
  | Duration n -> Duration (Num.neg at n)
  | v -> V.wrong "a number" v

let pow (rt : Rt.t) at (a : V.t) (b : V.t) : V.t =
  let n = V.to_int b in
  let exponent name =
    if n < 0L || n > 1_000_000L then V.crash at "%s power %Ld is out of range" name n;
    Int64.to_int n
  in
  let exact x n places =
    Rt.reserve rt.st (Float.of_int places +. (Float.of_int (Z.numbits x) *. Float.of_int n /. 8.0));
    (* GMP refuses larger, and a built program would take minutes to run out. *)
    if places > Num.max_count || Float.of_int (Z.numbits x) *. Float.of_int n > 0x1p36 then
      V.crash at "out of memory";
    Cost.power rt.st ~bits:(Float.of_int (Z.numbits x)) n;
    Z.pow x n
  in
  match a with
  | Int _ | Wide _ -> V.int64 (Num.pow at ~multiply:(Num.mul at) (V.to_int a) n)
  | Sized (s, x) -> Sized (s, Num.pow at ~multiply:(Num.sized at s `Mul) x n)
  | Float x -> Float (Float.pow x (Int64.to_float n))
  | Big x -> Big (exact x (exponent "BigInt") 0)
  | Decimal d ->
      let n = exponent "Decimal" in
      let places = d.places * n in
      Decimal { units = exact d.units n places; places }
  | a -> V.wrong "a number" a

(** {1 Lists and maps} *)

let index_crash at i n =
  V.crash at "index %Ld is out of bounds for a list of length %d" (V.to_int i) n

(* Reading, replacing and appending touch a list's path, not all of it (Pvec), so these
   take the vector itself rather than its elements copied out. *)

(* The position index [i] names in [xs], or -1 if it names none: a [Wide] index never
   does. *)
let position xs (i : V.t) =
  match i with
  | Int i when i >= 0 && i < Pvec.length xs -> i
  | Int _ | Wide _ -> -1
  | i -> V.wrong "an Int" i

let list_index at xs i =
  let k = position xs i in
  if k >= 0 then Pvec.get xs k else index_crash at i (Pvec.length xs)

let list_set at xs i v =
  let k = position xs i in
  if k >= 0 then V.List (Pvec.set xs k v) else index_crash at i (Pvec.length xs)

let list_get xs i =
  let k = position xs i in
  if k >= 0 then V.some (Pvec.get xs k) else V.none

(* Whether [x] is the element [y] of a list being searched, which may be found early. *)
let same_element (rt : Rt.t) x y =
  Rt.work rt.st 4;
  Cost.equal rt.st x y

(* Keep the first winner itself, allocating Some only for the final result. *)
let extreme (rt : Rt.t) ~largest xs =
  let xs = V.to_vec xs in
  if Pvec.is_empty xs then V.none
  else
    let best = ref (Pvec.get xs 0) in
    Pvec.iter
      (fun x ->
        if x != !best then
          let c = Cost.compare rt.st x !best in
          let better = if largest then c > 0 else c < 0 in
          if better then best := x)
      xs;
    V.some !best

let map_find = Vmap.find
let map_set = Vmap.set
let to_map = function V.Map m -> m | v -> V.wrong "a Map" v

(* Adding to a map finds the key's place first. *)
let charged_set (rt : Rt.t) m k v =
  Cost.key rt.st m k;
  map_set m k v

let map_of_charged rt pairs = List.fold_left (fun m (k, v) -> charged_set rt m k v) Vmap.empty pairs

(* Calls [f] with each of range [r]'s numbers in turn, without building their list, as `for`
   does: through the last, never past it, which may be [Int]'s largest. *)
let range_iter r f =
  match V.range_ends r with
  | None -> ()
  | Some (first, last) ->
      let rec from n =
        f (V.int64 n);
        if n <> last then from (Int64.succ n)
      in
      from first

(* The distance fits an unsigned 64-bit word even when the count would need 65 bits.
   Charge the plugin before checking the host limit (D0086). Subtract before converting
   to float so a short range near either extreme is charged for every element. *)
let range_init rt at ~words r f =
  match V.range_ends r with
  | None -> V.List Pvec.empty
  | Some (first, last) ->
      let distance = Int64.sub last first in
      let count = if distance < 0L then infinity else Int64.to_float distance +. 1.0 in
      Rt.reserve rt.Rt.st (Rt.words (words *. count));
      if Int64.unsigned_compare distance (Int64.of_int Sys.max_array_length) >= 0 then
        V.crash at "out of memory";
      V.List
        (Pvec.init
           (Int64.to_int distance + 1)
           (fun i -> f (V.int64 (Int64.add first (Int64.of_int i)))))

(* A stable sort by [key], which a [Ord] compares. *)
let sorted_by (rt : Rt.t) xs key =
  let keyed = Array.map (fun x -> (Rt.call rt key [| x |], x)) xs in
  let compare (a, _) (b, _) =
    Rt.work rt.st Cost.per_element;
    Cost.compare rt.st a b
  in
  let l = List.stable_sort compare (Array.to_list keyed) in
  V.of_list (List.map snd l)

(* Before joining lists or texts, with [between] more between each: a list that holds one long text
   many times makes a far longer one, which is charged as memory too (D0086). *)
let charge_total (rt : Rt.t) xs ~between =
  if rt.st.metered then
    Rt.reserve rt.st (Pvec.fold_left (fun n x -> n +. Float.of_int (between + Cost.extent x)) 0. xs)

(** {1 The table} *)

(* What [take] finds in standard input, reading more until there is enough. An input that cannot be
   read, as one that was closed, has ended. *)
let rec from_input (rt : Rt.t) take =
  match take rt.st.input with
  | Input.Taken x -> x
  | More ->
      if Sched.input_ready rt then begin
        (* The read waits where nothing could say whether it would. *)
        Output.send rt.st.output;
        Input.feed rt.st.input (fun data at most ->
            try In_channel.input stdin data at most with Sys_error _ -> 0)
      end
      else Sched.wait_input rt;
      from_input rt take

let entries : entry list =
  let shows =
    List.concat_map
      (fun t ->
        [
          with_rt (t ^ ".show") (fun rt -> A1 (fun v -> str (show_number rt v)));
          with_rt (t ^ ".debug") (fun rt -> A1 (fun v -> str (show_number rt v)));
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
      rt_at "+" (fun rt at -> A2 (arith rt at `Add));
      rt_at "-" (fun rt at -> A2 (arith rt at `Sub));
      rt_at "*" (fun rt at -> A2 (arith rt at `Mul));
      rt_at "/" (fun rt at -> A2 (arith rt at `Div));
      rt_at "%" (fun rt at -> A2 (arith rt at `Rem));
      rt_at "**" (fun rt at -> A2 (pow rt at));
      at "neg" (fun at -> A1 (neg at));
      pure "not" (A1 (fun v -> bool (not (V.to_bool v))));
      with_rt "==" (fun rt -> A2 (fun a b -> bool (Cost.equal rt.st a b)));
      with_rt "!=" (fun rt -> A2 (fun a b -> bool (not (Cost.equal rt.st a b))));
      with_rt "<" (fun rt -> A2 (fun a b -> bool (less rt.st a b)));
      with_rt "<=" (fun rt -> A2 (fun a b -> bool (less_equal rt.st a b)));
      with_rt ">" (fun rt -> A2 (fun a b -> bool (less rt.st b a)));
      with_rt ">=" (fun rt -> A2 (fun a b -> bool (less_equal rt.st b a)));
      pure "Range.exclusive"
        (A2 (fun a b -> V.Range { start = V.to_int a; stop = V.to_int b; inclusive = false }));
      pure "Range.inclusive"
        (A2 (fun a b -> V.Range { start = V.to_int a; stop = V.to_int b; inclusive = true }));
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
      with_rt "Tuple.show" (fun rt -> An (fun args -> str (show_tuple rt args)));
      with_rt "Tuple.debug" (fun rt -> An (fun args -> str (show_tuple rt args)));
      (* Script scope and capabilities. *)
      with_rt "script.print(_:)" (fun rt ->
          A1
            (fun s ->
              Output.print rt.st.output (V.to_string s);
              Output.print rt.st.output "\n";
              V.Unit));
      with_rt "Stdio.print(_:)" (fun rt ->
          A2
            (fun _ s ->
              Output.print rt.st.output (V.to_string s);
              Output.print rt.st.output "\n";
              V.Unit));
      with_rt "Stdio.write(_:)" (fun rt ->
          A2
            (fun _ s ->
              Output.print rt.st.output (V.to_string s);
              V.Unit));
      (* What was printed before goes first, so the two are in order where both go to one place. *)
      with_rt "Stdio.print_error(_:)" (fun rt ->
          A2
            (fun _ s ->
              Output.warn rt.st.output (V.to_string s ^ "\n");
              V.Unit));
      with_rt "Stdio.read_line()" (fun rt ->
          A1 (fun _ -> V.of_option (Option.map str (from_input rt Input.line))));
      with_rt "Stdio.read_all()" (fun rt -> A1 (fun _ -> str (from_input rt Input.rest)));
      (* What numbers a stream's elements, counting from 0. *)
      pure "counter()" (A0 (fun () -> V.Handle (Counter (ref 0))));
      pure "Counter.next()"
        (A1
           (function
           | V.Handle (Counter n) ->
               incr n;
               V.Int (!n - 1)
           | v -> V.wrong "a Counter" v));
      pure "script.stdin" (A0 (fun () -> V.Handle Stdio));
      with_rt "script.env" (fun rt ->
          A0
            (fun () ->
              (* A plugin's holds only what was granted to it (D0085). *)
              match rt.Rt.granted with
              | Some env -> env
              | None ->
                  V.Record
                    {
                      type_name = "Env";
                      fields =
                        [|
                          V.Handle Fs;
                          V.Handle (Net { hosts = None });
                          V.Handle Clock;
                          V.Handle Random;
                          V.Handle Stdio;
                          V.Handle Vars;
                          V.of_list (List.map (fun a -> str (Utf8.repaired a)) rt.Rt.args);
                        |];
                      floats = [];
                    }));
      with_rt "main.failed" (fun rt ->
          A1
            (fun message ->
              Output.warn rt.st.output ("error: " ^ V.to_string message ^ "\n");
              raise (V.Ended 1)));
      (* Strings. *)
      pure "String.length()" (A1 (fun s -> int (scalar_count (V.to_string s))));
      pure "String.lower()" (A1 (fun s -> str (String.lowercase_ascii (V.to_string s))));
      pure "String.upper()" (A1 (fun s -> str (String.uppercase_ascii (V.to_string s))));
      pure "String.trim()" (A1 (fun s -> str (String.trim (V.to_string s))));
      pure "String.trim_end()" (A1 (fun s -> str (trim_end (V.to_string s))));
      pure "String.capitalized()" (A1 (fun s -> str (String.capitalize_ascii (V.to_string s))));
      pure "String.take(_:)" (A2 (fun s n -> str (take_scalars (V.to_string s) (V.to_int n))));
      pure "String.trim_start()" (A1 (fun s -> str (trim_start (V.to_string s))));
      pure "String.drop(_:)" (A2 (fun s n -> str (drop_scalars (V.to_string s) (V.to_int n))));
      pure "String.contains(_:)"
        (A2
           (fun s part ->
             let s = V.to_string s and sub = V.to_string part in
             bool (sub = "" || Option.is_some (String.find_first ~sub ~start:0 s))));
      pure "String.drop_last(_:)"
        (A2 (fun s n -> str (drop_last_scalars (V.to_string s) (V.to_int n))));
      with_rt "String.starts_with(_:)" (fun rt ->
          A2
            (fun s p ->
              let s = V.to_string s and p = V.to_string p in
              let n = String.length p in
              if n <= String.length s then Rt.work rt.st n;
              bool (String.starts_with ~prefix:p s)));
      with_rt "String.ends_with(_:)" (fun rt ->
          A2
            (fun s p ->
              let s = V.to_string s and p = V.to_string p in
              let n = String.length p in
              if n <= String.length s then Rt.work rt.st n;
              bool (String.ends_with ~suffix:p s)));
      rt_at "String.repeat(_:)" (fun rt at ->
          A2 (fun s n -> str (repeat rt at (V.to_string s) (V.to_int n))));
      with_rt "String.replace(_:with:)" (fun rt ->
          A3 (fun s t r -> str (replace_all rt (V.to_string s) (V.to_string t) (V.to_string r))));
      pure "String.chars()" (A1 (fun s -> chars (V.to_string s)));
      pure "String.split(_:)" (A2 (fun s sep -> split (V.to_string s) (V.to_string sep)));
      pure "String.lines()" (A1 (fun s -> V.of_list (List.map str (Rt.lines (V.to_string s)))));
      pure "String.to_int()"
        (A1 (fun s -> V.of_option (Option.map V.int64 (parse_int (V.to_string s)))));
      pure "String.to_float()"
        (A1 (fun s -> V.of_option (Option.map (fun f -> V.Float f) (parse_float (V.to_string s)))));
      (* Numbers. *)
      pure "Int.to_float()" (A1 (fun n -> V.Float (Int64.to_float (V.to_int n))));
      (* C's `%.*f` rounds the exact binary value to nearest, ties to even (coverage.md). *)
      rt_at "Float.to_fixed(_:)" (fun rt at ->
          A2
            (fun f n ->
              match f with
              | V.Float f ->
                  let places = fixed_places rt at ~bytes:1.0 n in
                  (* C has its own names for what is not a number. *)
                  str
                    (if Float.is_finite f then Printf.sprintf "%.*f" places f else Num.float_text f)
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
      rt_at "assert.failed" (fun rt at ->
          An
            (fun args ->
              Array.iter (Cost.go_through rt.st) args;
              match args with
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
              Output.send rt.st.output;
              Output.warn rt.st.output (V.to_string where ^ " = " ^ debug_with rt dict value ^ "\n");
              value));
      with_rt "min(_:_:)" (fun rt -> A3 (fun _ a b -> if Cost.compare rt.st b a < 0 then b else a));
      with_rt "max(_:_:)" (fun rt -> A3 (fun _ a b -> if Cost.compare rt.st b a > 0 then b else a));
      (* Lists. *)
      pure "List.of" (An (fun xs -> V.list xs));
      at "List.index" (fun at -> A2 (fun xs i -> list_index at (V.to_vec xs) i));
      at "List.set" (fun at ->
          A3
            (fun xs i v ->
              let xs = V.to_vec xs in
              list_set at xs i v));
      pure "List.length()" (A1 (fun xs -> int (Pvec.length (V.to_vec xs))));
      pure "List.get(_:)" (A2 (fun xs i -> list_get (V.to_vec xs) i));
      pure "List.last()" (A1 (fun xs -> V.of_option (Pvec.last (V.to_vec xs))));
      pure "List.take(_:)"
        (A2
           (fun xs c ->
             let xs = V.to_vec xs in
             V.List (Pvec.sub xs 0 (clamp (Pvec.length xs) (V.to_int c)))));
      pure "List.drop(_:)"
        (A2
           (fun xs c ->
             let xs = V.to_vec xs in
             let k = clamp (Pvec.length xs) (V.to_int c) in
             V.List (Pvec.sub xs k (Pvec.length xs - k))));
      pure "List.drop_last(_:)"
        (A2
           (fun xs c ->
             let xs = V.to_vec xs in
             let k = clamp (Pvec.length xs) (V.to_int c) in
             V.List (Pvec.sub xs 0 (Pvec.length xs - k))));
      pure "List.reversed()"
        (A1
           (fun xs ->
             let xs = V.to_list xs in
             let n = Array.length xs in
             V.list (Array.init n (fun i -> xs.(n - 1 - i)))));
      pure "List.append(_:)"
        (A2 (fun xs x -> V.Tuple [| V.List (Pvec.push (V.to_vec xs) x); V.Unit |]));
      pure "List.appended(_:)" (A2 (fun xs x -> V.List (Pvec.push (V.to_vec xs) x)));
      at "List.remove(at:)" (fun at ->
          A2
            (fun xs i ->
              let removed = list_index at (V.to_vec xs) i in
              let xs = V.to_list xs in
              let k = Int64.to_int (V.to_int i) in
              let rest =
                Array.append (Array.sub xs 0 k) (Array.sub xs (k + 1) (Array.length xs - k - 1))
              in
              V.Tuple [| V.list rest; removed |]));
      with_rt "List.map(_:)" (fun rt ->
          A2 (fun xs f -> V.list (Array.map (call1 rt f) (V.to_list xs))));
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
              V.of_option (Pvec.find_opt (fun x -> V.to_bool (call1 rt f x)) (V.to_vec xs))));
      with_rt "List.count(_:)" (fun rt ->
          A2
            (fun xs f ->
              int
                (Pvec.fold_left
                   (fun n x -> if V.to_bool (call1 rt f x) then n + 1 else n)
                   0 (V.to_vec xs))));
      with_rt "List.all(_:)" (fun rt ->
          A2 (fun xs f -> bool (Pvec.for_all (fun x -> V.to_bool (call1 rt f x)) (V.to_vec xs))));
      with_rt "List.any(_:)" (fun rt ->
          A2 (fun xs f -> bool (Pvec.exists (fun x -> V.to_bool (call1 rt f x)) (V.to_vec xs))));
      with_rt "List.fold(_:_:)" (fun rt ->
          A3 (fun xs init f -> Pvec.fold_left (call2 rt f) init (V.to_vec xs)));
      pure "List.enumerate()"
        (A1 (fun xs -> V.list (Array.mapi (fun i x -> V.Tuple [| int i; x |]) (V.to_list xs))));
      pure "List.zip(_:)"
        (A2
           (fun xs ys ->
             let xs = V.to_list xs and ys = V.to_list ys in
             V.list
               (Array.init
                  (min (Array.length xs) (Array.length ys))
                  (fun i -> V.Tuple [| xs.(i); ys.(i) |]))));
      with_rt "List.sorted_by(_:)" (fun rt -> A3 (fun _ xs key -> sorted_by rt (V.to_list xs) key));
      with_rt "List.group_by(_:)" (fun rt ->
          A3
            (fun _ xs key ->
              let groups =
                Pvec.fold_left
                  (fun m x ->
                    let k = call1 rt key x in
                    Cost.key rt.st m k;
                    let existing =
                      match map_find m k with Some (V.List l) -> l | _ -> Pvec.empty
                    in
                    map_set m k (V.List (Pvec.push existing x)))
                  Vmap.empty (V.to_vec xs)
              in
              V.Map groups));
      with_rt "List.contains(_:)" (fun rt ->
          A3 (fun _ xs x -> bool (Pvec.exists (same_element rt x) (V.to_vec xs))));
      with_rt "List.index_of(_:)" (fun rt ->
          A3
            (fun _ xs x ->
              V.of_option (Option.map int (Pvec.find_index (same_element rt x) (V.to_vec xs)))));
      with_rt "List.max()" (fun rt -> A2 (fun _ xs -> extreme rt ~largest:true xs));
      with_rt "List.min()" (fun rt -> A2 (fun _ xs -> extreme rt ~largest:false xs));
      with_rt "List[List[T]].flatten()" (fun rt ->
          A1
            (fun xss ->
              charge_total rt (V.to_vec xss) ~between:0;
              V.list (Array.concat (List.map V.to_list (Array.to_list (V.to_list xss))))));
      with_rt "List[String].join(_:)" (fun rt ->
          A2
            (fun xs sep ->
              charge_total rt (V.to_vec xs) ~between:(Cost.extent sep);
              str
                (String.concat (V.to_string sep)
                   (List.map V.to_string (Array.to_list (V.to_list xs))))));
      rt_at "List[Int].sum()" (fun rt at ->
          A1 (fun xs -> Pvec.fold_left (add rt at) (V.Int 0) (V.to_vec xs)));
      rt_at "List[Float].sum()" (fun rt at ->
          A1 (fun xs -> Pvec.fold_left (arith rt at `Add) (V.Float 0.) (V.to_vec xs)));
      (* Ranges. *)
      pure "Range.contains(_:)"
        (A2
           (fun r n ->
             let n = V.to_int n in
             match V.range_ends r with
             | Some (first, last) -> bool (n >= first && n <= last)
             | None -> bool false));
      (* A range's methods step through its numbers. The two that build a list as long as the
         range charge it to a running plugin first: a slot each, and for `to_list` a boxed
         number too (D0086). *)
      rt_at "Range.map(_:)" (fun rt at ->
          A2 (fun r f -> range_init rt at ~words:1.0 r (call1 rt f)));
      with_rt "Range.filter(_:)" (fun rt ->
          A2
            (fun r f ->
              let out = ref [] in
              range_iter r (fun n -> if V.to_bool (call1 rt f n) then out := n :: !out);
              V.of_list (List.rev !out)));
      with_rt "Range.fold(_:_:)" (fun rt ->
          A3
            (fun r init f ->
              let acc = ref init in
              range_iter r (fun n -> acc := call2 rt f !acc n);
              !acc));
      rt_at "Range.to_list()" (fun rt at -> A1 (fun r -> range_init rt at ~words:3.0 r Fun.id));
      (* Maps. *)
      with_rt "Map.of" (fun rt ->
          An
            (fun kvs ->
              let n = Array.length kvs / 2 in
              V.Map (map_of_charged rt (List.init n (fun i -> (kvs.(2 * i), kvs.((2 * i) + 1)))))));
      rt_at "Map.index" (fun rt at ->
          A2
            (fun m k ->
              Cost.key rt.st (to_map m) k;
              match map_find (to_map m) k with
              | Some v -> v
              | None -> (
                  (* Indexing has no Show dictionary. Composite keys can be valid
                     even when there is no way to show them. *)
                  match k with
                  | V.Str s -> V.crash at "key %s is not in the map" (quoted s)
                  | Bytes s -> V.crash at "key %s is not in the map" (Debug_text.bytes_literal s)
                  | Unit | Bool _ | Int _ | Wide _ | Sized _ | Float _ | Decimal _ | Big _
                  | Duration _ | Range _ ->
                      V.crash at "key %s is not in the map" (show k)
                  | _ -> V.crash at "key is not in the map")));
      with_rt "Map.set" (fun rt -> A3 (fun m k v -> V.Map (charged_set rt (to_map m) k v)));
      with_rt "Map.from_list(_:)" (fun rt ->
          A2
            (fun _ pairs ->
              V.Map
                (map_of_charged rt
                   (List.map
                      (function V.Tuple [| k; v |] -> (k, v) | v -> V.wrong "a pair" v)
                      (Array.to_list (V.to_list pairs))))));
      pure "Map.length()" (A1 (fun m -> int (to_map m).size));
      with_rt "Map.get(_:)" (fun rt ->
          A2
            (fun m k ->
              let m = to_map m in
              Cost.key rt.st m k;
              V.of_option (map_find m k)));
      pure "Map.keys()" (A1 (fun m -> V.list (Vmap.keys (to_map m))));
      pure "Map.values()" (A1 (fun m -> V.list (Vmap.values (to_map m))));
      pure "Map.entries()"
        (A1
           (fun m ->
             V.of_list (List.map (fun (k, v) -> V.Tuple [| k; v |]) (Vmap.to_list (to_map m)))));
      with_rt "Map.remove(_:)" (fun rt ->
          A2
            (fun m k ->
              let m = to_map m in
              Cost.key rt.st m k;
              if Vmap.sparse m then Cost.go_through rt.st (V.Map m);
              V.Tuple [| V.Map (Vmap.remove m k); V.of_option (map_find m k) |]));
    ]

(* Only the lookup function and the names escape initialization. Direct operators
   bypass this table. *)
let lookup, names =
  let table = Hashtbl.create 512 in
  List.iter
    (List.iter (fun (name, make) -> Hashtbl.replace table name make))
    [
      entries;
      Prims_regex.entries;
      Prims_json.entries;
      Prims_caps.entries;
      Prims_bytes.entries;
      Prims_sigils.entries;
      Prims_numbers.entries;
      Prims_actors.entries;
      Simulate.entries;
      Sandbox.entries;
      Prims_http.entries;
    ];
  ( Hashtbl.find_opt table,
    fun () -> List.sort_uniq compare (List.of_seq (Hashtbl.to_seq_keys table)) )

(** {1 Direct code}

    The operators and the hottest list operations are compiled to call their code directly. Through
    the table, each call would go through a closure made for the call's site, and an operator would
    then dispatch on which operator it is. An [Int] with an [Int] is tried first, being the
    commonest. *)

(* Each case calls its code by name: passed through a helper as a closure, it would be
   called through the closure, which is what these avoid. *)
let operator (rt : Rt.t) at name (args : (V.frame -> V.t) list) : (V.frame -> V.t) option =
  let st = rt.st in
  match (name, args) with
  | "+", [ a; b ] ->
      Some
        (fun fr ->
          let x = a fr in
          add rt at x (b fr))
  | "-", [ a; b ] ->
      Some
        (fun fr ->
          let x = a fr in
          sub rt at x (b fr))
  | "*", [ a; b ] ->
      Some
        (fun fr ->
          let x = a fr in
          mul rt at x (b fr))
  | "/", [ a; b ] ->
      Some
        (fun fr ->
          let x = a fr in
          div rt at x (b fr))
  | "%", [ a; b ] ->
      Some
        (fun fr ->
          let x = a fr in
          rem rt at x (b fr))
  | "==", [ a; b ] ->
      Some
        (fun fr ->
          let x = a fr in
          V.bool (Cost.equal st x (b fr)))
  | "!=", [ a; b ] ->
      Some
        (fun fr ->
          let x = a fr in
          V.bool (not (Cost.equal st x (b fr))))
  | "<", [ a; b ] ->
      Some
        (fun fr ->
          let x = a fr in
          V.bool (less st x (b fr)))
  | "<=", [ a; b ] ->
      Some
        (fun fr ->
          let x = a fr in
          V.bool (less_equal st x (b fr)))
  | ">", [ a; b ] ->
      Some
        (fun fr ->
          let x = a fr in
          V.bool (less st (b fr) x))
  | ">=", [ a; b ] ->
      Some
        (fun fr ->
          let x = a fr in
          V.bool (less_equal st (b fr) x))
  | "min(_:_:)", [ dict; a; b ] ->
      Some
        (fun fr ->
          ignore (dict fr);
          let x = a fr in
          let y = b fr in
          if Cost.compare st y x < 0 then y else x)
  | "max(_:_:)", [ dict; a; b ] ->
      Some
        (fun fr ->
          ignore (dict fr);
          let x = a fr in
          let y = b fr in
          if Cost.compare st y x > 0 then y else x)
  | "List.index", [ xs; i ] ->
      Some
        (fun fr ->
          match xs fr with
          | V.List v -> (
              match i fr with
              | V.Int k when k >= 0 && k < Pvec.length v -> Pvec.get v k
              | i -> index_crash at i (Pvec.length v))
          | xs -> V.wrong "a List" xs)
  | "List.set", [ xs; i; v ] ->
      Some
        (fun fr ->
          let xs = V.to_vec (xs fr) in
          let i = i fr in
          list_set at xs i (v fr))
  | _ -> None

(** The code of a comparison, or `not`, that a condition tests: an OCaml [bool], so no [Bool] is
    made. [None] for any other primitive. [value] and [test] compile its arguments. *)
let test st ~value ~test name (args : Mori_core.Ir.expr list) : (V.frame -> bool) option =
  match (name, args) with
  | "not", [ a ] ->
      let a = test a in
      Some (fun fr -> not (a fr))
  | "==", [ a; b ] ->
      let a = value a and b = value b in
      Some
        (fun fr ->
          let x = a fr in
          Cost.equal st x (b fr))
  | "!=", [ a; b ] ->
      let a = value a and b = value b in
      Some
        (fun fr ->
          let x = a fr in
          not (Cost.equal st x (b fr)))
  | "<", [ a; b ] ->
      let a = value a and b = value b in
      Some
        (fun fr ->
          let x = a fr in
          less st x (b fr))
  | "<=", [ a; b ] ->
      let a = value a and b = value b in
      Some
        (fun fr ->
          let x = a fr in
          less_equal st x (b fr))
  | ">", [ a; b ] ->
      let a = value a and b = value b in
      Some
        (fun fr ->
          let x = a fr in
          less st (b fr) x)
  | ">=", [ a; b ] ->
      let a = value a and b = value b in
      Some
        (fun fr ->
          let x = a fr in
          less_equal st (b fr) x)
  | _ -> None

(** The code of primitive [name] called at [at] with [args]. *)
let compile rt name at (args : (V.frame -> V.t) list) : V.frame -> V.t =
  match operator rt at name args with
  | Some code -> code
  | None -> (
      let make =
        match lookup name with
        | None -> Ice.fail "primitive `%s` is not implemented" name
        | Some make -> make
      in
      let rt = Rt.at_site rt at in
      let st = rt.st in
      let given, made =
        match Cost.rule name with
        | Whole -> (true, true)
        | Made -> (false, true)
        | Inside -> (false, false)
      in
      (* Reads the size of what primitive [name] takes and makes only for code with a budget. *)
      let pay x = if st.metered && given then Rt.work st (Cost.extent x) in
      let result v =
        Rt.work st (Cost.extent v);
        v
      in
      match (make rt at, args) with
      | A0 f, [] ->
          fun _ ->
            Rt.building rt;
            if st.metered && made then result (f ()) else f ()
      | A1 f, [ a ] ->
          fun fr ->
            let x = a fr in
            Rt.building rt;
            pay x;
            if st.metered && made then result (f x) else f x
      | A2 f, [ a; b ] ->
          fun fr ->
            let x = a fr in
            let y = b fr in
            Rt.building rt;
            pay x;
            pay y;
            if st.metered && made then result (f x y) else f x y
      | A3 f, [ a; b; c ] ->
          fun fr ->
            let x = a fr in
            let y = b fr in
            let z = c fr in
            Rt.building rt;
            pay x;
            pay y;
            pay z;
            if st.metered && made then result (f x y z) else f x y z
      | An f, args ->
          let args = Array.of_list args in
          fun fr ->
            let xs = Array.map (fun a -> a fr) args in
            Rt.building rt;
            if st.metered then Array.iter pay xs;
            if st.metered && made then result (f xs) else f xs
      | (A0 _ | A1 _ | A2 _ | A3 _), _ ->
          Ice.fail "primitive `%s` takes another number of arguments than %d" name
            (List.length args))

(** Whether the interpreter provides primitive [name]. `Mori.eval`'s takes a type before its values,
    so the evaluator compiles it (Sandbox). *)
let mem name = Option.is_some (lookup name) || name = Mori_core.Lexpr.eval_prim
