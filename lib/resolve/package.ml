(* The packages a program is made of (D0149): its own project, and those that `mori.toml` lists.

   A module's path starts with `@` and its package's name when it is another package's, as
   `@shapes/circle`, and is `lib/bird` when it is the program's own. No source can write an `@`
   there, so a package's module is never taken for a file of the project's. *)

(** What only a package that says so in its manifest may contain. *)
type use = Ffi | Unsafe

type t = {
  name : string;  (** [""] for the program's own *)
  root : string;  (** the directory its imports are read from *)
  depends : string list;  (** the packages its imports can name *)
  uses : use list;
}

type trouble = { code : Mori_diag.Codes.t; problem : string; notes : string list }
(** Why a package that a manifest lists cannot be read. *)

type set = {
  own : (t, string) result;  (** or why the program's manifest says nothing *)
  find : string -> (t, trouble) result;
      (** the package with a name; it reads files, so only an import asks *)
}

let use_name = function Ffi -> "ffi" | Unsafe -> "unsafe"
let use_of_name = function "ffi" -> Some Ffi | "unsafe" -> Some Unsafe | _ -> None

(** What [tokens] contain, each with the first place it does. *)
let uses_of tokens =
  let first use keyword =
    Option.map
      (fun (t : Mori_syntax.Token.t) -> (use, t.span))
      (List.find_opt (fun (t : Mori_syntax.Token.t) -> t.kind = Keyword keyword) tokens)
  in
  List.filter_map Fun.id [ first Ffi Extern; first Unsafe Unsafe ]

(** {1 Module paths} *)

(** The path of the module that [t] itself calls [path]. *)
let own_module t path = if t.name = "" then path else "@" ^ t.name ^ "/" ^ path

(** A path's package and the rest; its package is [""] for the program's own. *)
let split path =
  match String.index_opt path '/' with
  | Some i when path.[0] = '@' ->
      (String.sub path 1 (i - 1), String.sub path (i + 1) (String.length path - i - 1))
  | Some _ | None -> ("", path)
