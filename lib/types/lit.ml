(* Literal types. An integer literal takes whichever integer type inference asks for, and
   is an `Int` when nothing asks (D0031); once an item is checked, each literal is checked
   against the type it took, so `300` where a `UInt8` is expected is an error. *)

open Mori_diag
open Mori_syntax
module Def = Mori_resolve.Def

let integer (ctx : Ctx.t) (span : Span.t) text =
  let t = Env.fresh_literal ctx.env ~level:ctx.level in
  ctx.env.literals <- (span, text, t) :: ctx.env.literals;
  t

(** The type of a literal other than an integer, regex or sigil. *)
let simple (ctx : Ctx.t) (span : Span.t) (lit : Ast.literal) =
  let k = Ctx.known ctx in
  match lit with
  | L_float _ -> Known.con k.float
  | L_decimal _ -> Known.con k.decimal
  | L_duration { amount; unit } ->
      if Token.nanoseconds amount unit = None then
        Ctx.report ctx
          (Diagnostic.error Codes.literal_range span
             (Printf.sprintf "`%s%s` does not fit in `Duration`" amount (Token.time_unit_text unit))
             ~label:"`Duration` holds up to 9223372036854775807ns, about 292 years");
      Known.con k.duration
  | L_bool _ -> Known.con k.bool
  | L_string _ | L_raw_string _ -> Known.con k.string
  | L_regex _ -> Ty.Con (k.regex, [ Ty.Error ])
  | L_int _ | L_sigil _ -> Ice.fail "Lit.simple called on an integer or sigil"

(* The prelude's sigils check their text now, in OCaml; a user's sigil runs once M7 can
   run `comptime` functions (D0024). *)
let check_text (ctx : Ctx.t) (span : Span.t) (d : Def.t) ~sigil ~text =
  match Sigils.built_in d.name with
  | Some check when d.module_path = "std/prelude" -> (
      match check text with
      | Ok () -> ()
      | Error message ->
          Ctx.report ctx
            (Diagnostic.error Codes.sigil_rejected span message
               ~label:(Printf.sprintf "`~%s` rejects this text" sigil)
               ~notes:[ "a sigil checks its literal while compiling, so a bad one fails the build" ])
      )
  | Some _ | None -> ()

(** A sigil literal's type is the [T] in its function's [Result[T, String]] (D0024). The prelude's
    sigils check their text here; a user's sigil runs once M7 can run it. *)
let sigil (ctx : Ctx.t) (span : Span.t) ~sigil ~text =
  match Env.def_at ctx.env span with
  | Some d -> (
      check_text ctx span d ~sigil ~text;
      match Option.map (fun s -> Ctx.instantiate ctx s) (Hashtbl.find_opt ctx.env.values d.id) with
      | Some (Fn (_, result)) -> (
          match Ty.repr result with
          | Con (r, [ value; _ ]) when Known.is r (Ctx.known ctx).result -> value
          | Con _ | Tuple _ | Fn _ | Var _ | Param _ | Error -> Ty.Error)
      | Some _ | None -> Ty.Error)
  | None -> Ty.Error

(** {1 Ranges (D0031)} *)

type range = Signed of int  (** bits *) | Unsigned of int | Unbounded

let range_of (k : Known.t) (d : Def.t) =
  match d.name with
  | "Int" | "Int64" -> Some (Signed 64)
  | "Int8" -> Some (Signed 8)
  | "Int16" -> Some (Signed 16)
  | "Int32" -> Some (Signed 32)
  | "UInt8" -> Some (Unsigned 8)
  | "UInt16" -> Some (Unsigned 16)
  | "UInt32" -> Some (Unsigned 32)
  | "UInt64" -> Some (Unsigned 64)
  | "BigInt" -> Some Unbounded
  | _ -> if Known.is_integer k d then Ice.fail "integer type `%s` has no range" d.name else None

(* Decimal digits read as unsigned need OCaml's `0u` prefix; other bases read unsigned
   already. *)
let unsigned_text text =
  if String.length text > 1 && text.[0] = '0' && String.contains "xob" text.[1] then text
  else "0u" ^ text

let fits range text =
  let negative = String.starts_with ~prefix:"-" text in
  let magnitude = if negative then String.sub text 1 (String.length text - 1) else text in
  match range with
  | Unbounded -> true
  | Unsigned bits -> (
      match Int64.of_string_opt (unsigned_text magnitude) with
      | None -> false
      | Some v ->
          ((not negative) || v = 0L)
          && (bits = 64 || Int64.unsigned_compare v (Int64.shift_left 1L bits) < 0))
  | Signed bits -> (
      match Int64.of_string_opt (unsigned_text magnitude) with
      | None -> false
      | Some v ->
          let limit = Int64.shift_left 1L (bits - 1) in
          (* [limit] is negative for 64 bits, where it is 2^63 read as unsigned. *)
          if negative then Int64.unsigned_compare v limit <= 0
          else Int64.unsigned_compare v limit < 0)

let describe = function
  | Signed bits ->
      (* For 64 bits, negating the minimum wraps back to it, and its predecessor wraps to the
         maximum, so one formula covers every width. *)
      let min = Int64.shift_left (-1L) (bits - 1) in
      Printf.sprintf "%Ld to %Ld" min (Int64.pred (Int64.neg min))
  | Unsigned bits ->
      Printf.sprintf "0 to %Lu" (if bits = 64 then -1L else Int64.pred (Int64.shift_left 1L bits))
  | Unbounded -> "any integer"

(** Gives each integer literal that nothing typed the type `Int`, then checks every literal fits its
    type. Called once per item, on the literals its check made. *)
let finish (ctx : Ctx.t) literals =
  let k = Ctx.known ctx in
  List.iter
    (fun ((span : Span.t), text, t) ->
      (match Ty.repr t with
      | Var ({ contents = Unbound _ } as cell) -> cell := Link (Known.con k.int)
      | Var _ | Con _ | Tuple _ | Fn _ | Param _ | Error -> ());
      match Ty.repr t with
      | Con (d, []) -> (
          match range_of k d with
          | Some range when not (fits range text) ->
              Ctx.report ctx
                (Diagnostic.error Codes.literal_range span
                   (Printf.sprintf "`%s` does not fit in `%s`" text d.name)
                   ~label:(Printf.sprintf "`%s` holds %s" d.name (describe range)))
          | Some _ | None -> ())
      | Con _ | Tuple _ | Fn _ | Var _ | Param _ | Error -> ())
    literals
