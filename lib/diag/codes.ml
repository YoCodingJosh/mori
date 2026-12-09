(* The registry of diagnostic codes. Every code has a page at
   docs/errors/<id>.md, which `mori explain` prints, and at least one cram test
   that shows it; test/unit/codes_test.ml checks both. Codes are never reused or
   renumbered, like decision records. *)

type t = { id : string; title : string }

let all : t list = []
