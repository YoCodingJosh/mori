(* Diagnostics shared by every stage. A user's mistake becomes a [t] with a code,
   a precise span and, when the right edit is clear, a fix; stages collect them and
   keep going, so one run can report many problems. M3 adds labels to the
   renderer and a JSON form. *)

type severity = Error | Warning

type edit = { span : Span.t; replacement : string }
(** Replace the text under [span] with [replacement]. An empty span inserts. *)

type fix = { title : string; edits : edit list }

type t = {
  code : Codes.t;
  severity : severity;
  message : string;
  span : Span.t;
  notes : string list;
  fixes : fix list;
}

let error ?(notes = []) ?(fixes = []) code span message =
  { code; severity = Error; message; span; notes; fixes }

let fix title edits = { title; edits }
let replace span replacement = { span; replacement }
let is_error d = match d.severity with Error -> true | Warning -> false
