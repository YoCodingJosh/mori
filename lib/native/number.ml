(* The plain C numbers that stand for Mori values (D0095, D0123, D0130), and the C that takes one
   to the other. *)

(* A sized integer's type, as the runtime names it (enum mori_sized). *)
let which : Mori_core.Ir.sized -> string = function
  | I8 -> "MS_I8"
  | I16 -> "MS_I16"
  | I32 -> "MS_I32"
  | U8 -> "MS_U8"
  | U16 -> "MS_U16"
  | U32 -> "MS_U32"
  | U64 -> "MS_U64"

(** The kinds of plain C number a variable may hold in place of a Mori value: an int64_t, for an
    `Int` or a sized integer, or a double. *)
type t = Whole | Whole_sized of Mori_core.Ir.sized | Double

let of_rep : Nir.rep -> t option = function
  | Int -> Some Whole
  | Sized s -> Some (Whole_sized s)
  | Float -> Some Double
  | Boxed | Immediate | Fields _ -> None

(** The C expression [s], a plain number, as a Mori value of its own. *)
let box n s =
  match n with
  | Whole -> Printf.sprintf "mori_box_int(%s)" s
  | Whole_sized w -> Printf.sprintf "mori_sized_new(%s, %s)" (which w) s
  | Double -> Printf.sprintf "mori_float_new(%s)" s

(** The C expression [s], a Mori value that something else keeps alive, as a plain number. *)
let unbox n s =
  match n with
  | Whole -> Printf.sprintf "mori_unbox_int(%s)" s
  | Whole_sized _ -> Printf.sprintf "mori_unbox_sized(%s)" s
  | Double -> Printf.sprintf "mori_unbox_float(%s)" s

(** The same of a Mori value given up. *)
let unbox_owned n s =
  match n with
  | Whole -> Printf.sprintf "mori_unbox_int_owned(%s)" s
  | Whole_sized _ -> Printf.sprintf "mori_unbox_sized_owned(%s)" s
  | Double -> Printf.sprintf "mori_unbox_float_owned(%s)" s
