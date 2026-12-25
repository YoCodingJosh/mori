(* Versions (D0149): three numbers, the first of which changes when a release may break what uses
   the package. *)

type t = int * int * int

let of_string text : t option =
  let number n =
    let ok =
      n <> ""
      && String.length n < 10
      && String.for_all Mori_syntax.Chars.is_digit n
      && (n = "0" || n.[0] <> '0')
    in
    if ok then int_of_string_opt n else None
  in
  match List.map number (String.split_on_char '.' text) with
  | [ Some major; Some minor; Some patch ] -> Some (major, minor, patch)
  | _ -> None

let to_string (major, minor, patch) = Printf.sprintf "%d.%d.%d" major minor patch
let major ((n, _, _) : t) = n

(** Whether a package that needs [wanted] works with [given]. *)
let satisfies ~wanted given = major wanted = major given && compare given wanted >= 0
