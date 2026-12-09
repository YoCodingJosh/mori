(* A span is a byte range in one source file. Spans stay small and cheap because
   every token and syntax node carries one; line and column are computed only when
   a diagnostic is shown (see [Source.position]). *)

type t = { file : int; start : int; stop : int }
(** [start] is inclusive and [stop] exclusive, both byte offsets into the file. *)

let make ~file ~start ~stop =
  if start < 0 || stop < start then Ice.fail "Span.make: bad range %d..%d" start stop;
  { file; start; stop }

(** The empty span at [offset], for things that sit between characters, such as the end of a file.
*)
let point ~file offset = make ~file ~start:offset ~stop:offset

let length span = span.stop - span.start

(** The smallest span covering both. They must be in the same file. *)
let cover a b =
  if a.file <> b.file then Ice.fail "Span.cover: spans from files %d and %d" a.file b.file;
  { file = a.file; start = min a.start b.start; stop = max a.stop b.stop }
