(* The interpreter's values. A value is immutable, except a closure's code, which is
   filled in once its function has been compiled. Numbers keep their kind, so arithmetic
   checks overflow at the right width and a value shows as its type does. Lists and maps
   are persistent: changing one makes a new one that shares most of the old (Pvec,
   Ptree). *)

type t =
  | Unit
  | Bool of bool
  | Int of int64  (** an [Int] or an [Int64] *)
  | Sized of Mori_core.Ir.sized * int64
  | Float of float
  | Decimal of Decimal.t  (** D0072 *)
  | Big of Z.t  (** a [BigInt] *)
  | Str of string
  | Bytes of string  (** immutable, so a slice may share its bytes *)
  | Duration of int64  (** nanoseconds *)
  | Instant of int64  (** nanoseconds since the clock's start *)
  | Con of { tag : int; name : string; args : t array }
  | Record of { type_name : string; fields : t array }
  | Tuple of t array
  | List of t Pvec.t
  | Map of map
  | Range of { start : int64; stop : int64 }  (** [stop] excluded *)
  | Closure of closure
  | Native of { name : string; arity : int; fn : t array -> t }
      (** a function the runtime provides, such as a capability's method *)
  | Handle of handle  (** a capability *)
  | Regex of regex
  | Match of { groups : Re.Group.t; regex : regex }

and regex = {
  re : Re.re;
  source : string;  (** as written, flags included: [/a+/i] *)
  names : (string * int) list;  (** each capture's group number *)
}

and map = { entries : (t * t) option Pvec.t; index : (t, int) Ptree.t; size : int }
(** A map keeps its entries in insertion order, each at a position in [entries], and finds a key's
    position through [index], ordered by Compare.key (Vmap). A removed entry leaves [None] behind
    until the map is compacted. *)

and closure = { arity : int; frame_size : int; captured : t array; code : code; name : string }
and code = { mutable run : frame -> t }
and frame = { locals : t array; free : t array }

(** What a capability reaches (design: Capabilities). *)
and handle = Stdio | Clock | Random | Vars | Fs | Net | Dir of { path : string; writable : bool }

(** {1 Control} *)

exception Return of t
exception Break
exception Continue
exception Jump of int * t array

(** {1 Crashes} *)

type call = { site : Mori_diag.Span.t option; callee : string; native : bool }
(** A call a crash happened inside: where it was called from, or [None] when the runtime or a
    built-in called it, and what it called. *)

(** [inner] holds the calls a crash had unwound before something caught it and raised it again,
    innermost first, as a failing `forall` case does. *)
exception Crash of { message : string; at : Mori_diag.Span.t; inner : call list }
(** A panic, an overflow or a bad index: the program stops with a trace (design: Errors). *)

let crash at fmt = Printf.ksprintf (fun message -> raise (Crash { message; at; inner = [] })) fmt

(** {1 Views} *)

(** For an impossible kind of value, which the checker rules out. *)
let wrong what (v : t) =
  let kind =
    match v with
    | Unit -> "()"
    | Bool _ -> "a Bool"
    | Int _ -> "an Int"
    | Sized _ -> "a sized integer"
    | Float _ -> "a Float"
    | Str _ -> "a String"
    | Decimal _ -> "a Decimal"
    | Big _ -> "a BigInt"
    | Duration _ -> "a Duration"
    | Instant _ -> "an Instant"
    | Con { name; _ } -> name
    | Record { type_name; _ } -> type_name
    | Tuple _ -> "a tuple"
    | List _ -> "a List"
    | Map _ -> "a Map"
    | Range _ -> "a Range"
    | Closure _ | Native _ -> "a function"
    | Handle _ -> "a capability"
    | Bytes _ -> "Bytes"
    | Regex _ -> "a Regex"
    | Match _ -> "a Match"
  in
  Mori_diag.Ice.fail "the interpreter expected %s, found %s" what kind

let to_bool = function Bool b -> b | v -> wrong "a Bool" v
let to_int = function Int n -> n | v -> wrong "an Int" v
let to_string = function Str s -> s | v -> wrong "a String" v

(* A list's elements, copied out: for work that visits each of them anyway. *)
let to_list = function List xs -> Pvec.to_array xs | v -> wrong "a List" v
let to_vec = function List xs -> xs | v -> wrong "a List" v
let list items = List (Pvec.of_array items)
let of_list xs = List (Pvec.of_list xs)
let some v = Con { tag = 0; name = "Some"; args = [| v |] }
let none = Con { tag = 1; name = "None"; args = [||] }
let of_option = function Some v -> some v | None -> none
let ok v = Con { tag = 0; name = "Ok"; args = [| v |] }
let err v = Con { tag = 1; name = "Err"; args = [| v |] }
