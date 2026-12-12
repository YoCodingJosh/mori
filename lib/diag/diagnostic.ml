(* Diagnostics shared by every stage. A user's mistake becomes a [t] with a code,
   a precise span and, when the right edit is clear, a fix; stages collect them and
   keep going, so one run can report many problems. *)

(** A hole reports what a `todo` needs; like a warning, it does not stop a program from running. *)
type severity = Error | Warning | Hole

type edit = { span : Span.t; replacement : string }
(** Replace the text under [span] with [replacement]. An empty span inserts. *)

type fix = { title : string; edits : edit list }

type label = { label_span : Span.t; text : string }
(** A secondary span with a short message, such as "this `(` is never closed". *)

type t = {
  code : Codes.t;
  severity : severity;
  message : string;
  span : Span.t;  (** the primary span, where the problem is *)
  span_label : string option;  (** shown under the primary span's carets *)
  labels : label list;
  details : (string * string) list;
      (** facts under their own headings, such as a hole's [("in scope", "x: Int")] *)
  notes : string list;
  fixes : fix list;
}

let make severity ?label ?(labels = []) ?(details = []) ?(notes = []) ?(fixes = []) code span
    message =
  { code; severity; message; span; span_label = label; labels; details; notes; fixes }

let error = make Error
let warning = make Warning
let hole = make Hole
let label label_span text = { label_span; text }
let fix title edits = { title; edits }
let replace span replacement = { span; replacement }
let is_error d = match d.severity with Error -> true | Warning | Hole -> false

(** Sorts diagnostics into file order, keeping the order found for ties. *)
let sort ds =
  List.stable_sort (fun a b -> compare (a.span.file, a.span.start) (b.span.file, b.span.start)) ds
