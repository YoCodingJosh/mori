(* Values held as their fields, in C (D0135): a struct for each set of forms Rep found, and the
   functions that count one's references, make a block of it, take a block apart into it, and
   take one set of forms to a wider one. Each is written the first time it is needed.

   A struct has a `tag` when more than its fields must say which form it is, then a member for
   each field. Two forms' first fields share a member, which holds the bits of whichever it is
   when they are not one C type. *)

open Mori_diag

let sprintf = Printf.sprintf

type t = {
  out : Buffer.t;  (** the types and functions *)
  names : (Nir.form list, string) Hashtbl.t;  (** each struct's name *)
  written : (string, unit) Hashtbl.t;  (** the functions written, by name *)
}

let create () = { out = Buffer.create 4096; names = Hashtbl.create 16; written = Hashtbl.create 16 }

(* A field's C type, which a value held as fields is never one of. *)
let member_type : Nir.rep -> string = function
  | Int | Sized _ -> "int64_t"
  | Float -> "double"
  | Boxed | Immediate -> "mv"
  | Fields _ -> Ice.fail "Loose.member_type: a field held as fields itself"

(* The member that field [i] is kept in: its C type, for any of [forms] with that many. *)
let member forms i =
  let types =
    List.filter_map (fun (f : Nir.form) -> Option.map member_type (List.nth_opt f.held i)) forms
  in
  match List.sort_uniq compare types with [ t ] -> t | _ -> "mv"

let tagged (forms : Nir.form list) =
  match forms with [ { held = _ :: _; shape = _ } ] -> false | _ -> true

let tag (f : Nir.form) = match f.shape with Con tag -> tag | Record _ | Tuple -> 0

(** The struct that holds a value of one of [forms]. *)
let ctype t forms =
  match Hashtbl.find_opt t.names forms with
  | Some name -> name
  | None ->
      let name = sprintf "loose%d" (Hashtbl.length t.names) in
      Hashtbl.replace t.names forms name;
      let widest = List.fold_left (fun n (f : Nir.form) -> max n (List.length f.held)) 0 forms in
      let members = List.init widest (fun i -> sprintf "%s f%d;" (member forms i) i) in
      let members = if tagged forms then "int64_t tag;" :: members else members in
      Printf.bprintf t.out "/* %s */\ntypedef struct { %s } %s;\n"
        (Option.value ~default:"" (Nir.rep_text (Fields forms)))
        (String.concat " " members) name;
      name

(** Field [i] of the struct [v], which has the form [f]. *)
let field forms (f : Nir.form) v i =
  let r = List.nth f.held i in
  let s = sprintf "%s.f%d" v i in
  if member forms i = member_type r then s
  else
    match r with
    | Int | Sized _ -> sprintf "(int64_t)%s" s
    | Float -> sprintf "mori_bits_double(%s)" s
    | Boxed | Immediate | Fields _ -> s

(** The struct for a value of the form [f] whose fields are the C expressions [given], each as the
    form holds it. *)
let make t forms (f : Nir.form) given =
  let set i s =
    let r = List.nth f.held i in
    let s =
      if member forms i = member_type r then s
      else
        match r with
        | Int | Sized _ -> sprintf "(mv)(%s)" s
        | Float -> sprintf "mori_double_bits(%s)" s
        | Boxed | Immediate | Fields _ -> s
    in
    sprintf ".f%d = %s" i s
  in
  let members = List.mapi set given in
  let members = if tagged forms then sprintf ".tag = %d" (tag f) :: members else members in
  sprintf "(%s){%s}" (ctype t forms) (String.concat ", " members)

(* The C function [name], written now if it was not: [signature] and what it does for a value
   [v] of each form. *)
let func t name ~signature ~forms ~switch each =
  if not (Hashtbl.mem t.written name) then begin
    Hashtbl.replace t.written name ();
    let body =
      match forms with
      | [ f ] -> "  " ^ each f ^ "\n"
      | _ ->
          let case f = sprintf "  case %d: %s\n" (tag f) (each f) in
          sprintf "  switch (%s) {\n%s  default: __builtin_unreachable();\n  }\n" switch
            (String.concat "" (List.map case forms))
    in
    Printf.bprintf t.out "static inline %s {\n%s}\n" signature body
  end;
  name

(* A call of [counting], `mori_dup` or `mori_drop`, for each counted field of the struct [v]. *)
let count forms (f : Nir.form) v counting =
  List.concat
    (List.mapi
       (fun i r -> if Nir.counted r then [ sprintf "%s(%s);" counting (field forms f v i) ] else [])
       f.held)

let counting t forms ~suffix ~by v =
  let name = ctype t forms in
  let each f = String.concat " " (count forms f "v" by @ [ "return;" ]) in
  let f = name ^ suffix in
  sprintf "%s(%s);"
    (func t f ~signature:(sprintf "void %s(%s v)" f name) ~forms ~switch:"v.tag" each)
    v

(** One more reference to each block that the struct [v] holds, or one fewer. *)
let dup t forms v = counting t forms ~suffix:"_dup" ~by:"mori_dup" v

let drop t forms v = counting t forms ~suffix:"_drop" ~by:"mori_drop" v

(** One fewer reference to what the struct [v], of the form [f], holds in fields other than [read].
*)
let drop_except forms (f : Nir.form) v ~read =
  let unread = List.mapi (fun i r -> if List.mem i read then Nir.Immediate else r) f.held in
  String.concat " " (count forms { f with held = unread } v "mori_drop")

(* The C expression [s], held as [r], as a Mori value. *)
let value r s = match Number.of_rep r with Some n -> Number.box n s | None -> s

let kind_and_tag : Nir.shape -> string * int = function
  | Con tag -> ("MK_CON", tag)
  | Record doubles -> ("MK_RECORD", List.fold_left (fun tag i -> tag lor (1 lsl i)) 0 doubles)
  | Tuple -> ("MK_TUPLE", 0)

let doubles : Nir.shape -> int list = function Record ds -> ds | Con _ | Tuple -> []

(* What field [i] of the struct [v] is as a block of this form keeps it: a double's bits, or a Mori
   value. *)
let kept forms (f : Nir.form) v i r =
  let s = field forms f v i in
  if List.mem i (doubles f.shape) then sprintf "mori_double_bits(%s)" s else value r s

(* The fields of the new block [b], from the struct [v]. *)
let filled forms (f : Nir.form) v =
  String.concat ""
    (List.mapi (fun i r -> sprintf " MORI_FIELDS(b)[%d] = %s;" i (kept forms f v i r)) f.held)

(** The struct [v], given up, as a block. *)
let block t forms v =
  let name = ctype t forms in
  let each (f : Nir.form) =
    let kind, tag = kind_and_tag f.shape in
    match f.held with
    | [] -> sprintf "return mori_nullary(%d);" tag
    | held ->
        sprintf "{ mv b = mori_make(%s, %d, %d);%s return b; }" kind tag (List.length held)
          (filled forms f "v")
  in
  let f = name ^ "_block" in
  sprintf "%s(%s)"
    (func t f ~signature:(sprintf "mv %s(%s v)" f name) ~forms ~switch:"v.tag" each)
    v

(** The block [b], given up, as a struct. *)
let of_block t forms b =
  let name = ctype t forms in
  let each (f : Nir.form) =
    let get i r =
      let s = sprintf "MORI_FIELDS(b)[%d]" i in
      if List.mem i (doubles f.shape) then sprintf "mori_double_field(b, %d)" i
      else
        match Number.of_rep r with
        | Some n -> Number.unbox n s
        | None -> if Nir.counted r then sprintf "mori_shared(%s)" s else s
    in
    sprintf "{ %s v = %s; mori_drop(b); return v; }" name (make t forms f (List.mapi get f.held))
  in
  let f = name ^ "_of" in
  sprintf "%s(%s)"
    (func t f ~signature:(sprintf "%s %s(mv b)" name f) ~forms ~switch:"MORI_BLOCK(b)->tag" each)
    b

(* A small Int has a one in its low bit. When every old field is small there is
   nothing to drop, and when every new value fits there is nothing to allocate.
   The caller has already checked the list and the old element for uniqueness. *)
let small_int_write (f : Nir.form) =
  if doubles f.shape <> [] || List.length f.held < 2 || not (List.for_all (( = ) Nir.Int) f.held)
  then ""
  else
    let each fmt = List.mapi (fun i _ -> sprintf fmt i) f.held in
    let old = String.concat " & " (each "MORI_FIELDS(b)[%d]") in
    let fits = String.concat " && " (each "mori_fits(v.f%d)") in
    let stores =
      List.mapi (fun i _ -> sprintf "      MORI_FIELDS(b)[%d] = mori_small(v.f%d);\n" i i) f.held
    in
    sprintf "    if (MORI_LIKELY(mori_is_small(%s) && %s)) {\n%s      return xs;\n    }\n" old fits
      (String.concat "" stores)

(** The list [xs] with the struct [v], which has one form, at [k]: written over the fields of the
    block there, when nothing else holds the list or that block, so no block is made (D0136). Where
    another constructor stands there, its memory is taken if it fits (D0134). Consumes both. *)
let set t forms ~xs ~k ~site v =
  let name = ctype t forms in
  let each (f : Nir.form) =
    let kind, tag = kind_and_tag f.shape in
    let write i r =
      let s = kept forms f "v" i r in
      if List.mem i (doubles f.shape) then sprintf "    MORI_FIELDS(b)[%d] = %s;\n" i s
      else sprintf "    mori_replace_field(b, %d, %s);\n" i s
    in
    sprintf
      "mori_list_check(xs, k, site);\n\
      \  mv b = mori_list_own_element(xs, k, %s, %d);\n\
      \  if (b != 0) {\n\
       %s    return xs;\n\
      \  }\n\
      \  b = mori_reuse(mori_list_take_room(xs, k), %s, %d, %d);\n\
      \ %s\n\
      \  return mori_list_set_i(xs, k, b, site);"
      kind tag
      (small_int_write f ^ String.concat "" (List.mapi write f.held))
      kind tag (List.length f.held) (filled forms f "v")
  in
  let f = name ^ "_set" in
  let signature = sprintf "mv %s(mv xs, int64_t k, %s v, const char *site)" f name in
  sprintf "%s(%s, %s, %s, %s)" (func t f ~signature ~forms ~switch:"v.tag" each) xs k v site

(** The struct [v], for [from], as one for [forms], which have them all and may hold a field as a
    Mori value that [from] holds plain. *)
let widened t ~from forms v =
  if from = forms then v
  else begin
    let source = ctype t from in
    let name = ctype t forms in
    let each (f : Nir.form) =
      match List.find_opt (fun (g : Nir.form) -> g.shape = f.shape) forms with
      | None -> Ice.fail "Loose.widened: a form that was not foreseen"
      | Some g ->
          let given i (r, to_) =
            let s = field from f "v" i in
            if r = to_ then s
            else
              match (to_ : Nir.rep) with
              | Boxed -> value r s
              | Int | Sized _ | Float | Immediate | Fields _ ->
                  Ice.fail "Loose.widened: a field held in a narrower way"
          in
          sprintf "return %s;" (make t forms g (List.mapi given (List.combine f.held g.held)))
    in
    let f = sprintf "%s_of_%s" name source in
    sprintf "%s(%s)"
      (func t f ~signature:(sprintf "%s %s(%s v)" name f source) ~forms:from ~switch:"v.tag" each)
      v
  end
