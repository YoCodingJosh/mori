(* Standard input (D0169). What has been read and not yet taken waits here, so each line is given
   once, whichever process asks and whether it takes a line or all the rest. Nothing here waits: a
   caller told [More] waits its own way and then gives what arrived to [feed]. *)

type t = {
  mutable data : Bytes.t;
  mutable start : int;  (** where the text not yet taken starts *)
  mutable stop : int;  (** where it stops *)
  mutable searched : int;  (** no newline lies between [start] and here *)
  mutable ended : bool;  (** nothing more will arrive *)
}

let make ~ended text =
  { data = Bytes.of_string text; start = 0; stop = String.length text; searched = 0; ended }

(** The system's standard input, of which nothing has been read. *)
let system () = make ~ended:false ""

(** An input that holds [text] and no more. *)
let of_text text = make ~ended:true text

(** What was asked for, or that more must arrive first. *)
type 'a taken = Taken of 'a | More

let take t stop =
  let text = Bytes.sub_string t.data t.start (stop - t.start) in
  t.start <- stop;
  t.searched <- stop;
  text

let without_return line =
  let n = String.length line in
  if n > 0 && line.[n - 1] = '\r' then String.sub line 0 (n - 1) else line

(** The next line, or [None] at the end. Like [String.lines()], it leaves out the newline, a return
    before it, and an empty line after the last newline. *)
let line t =
  let rec newline i =
    if i >= t.stop then None else if Bytes.get t.data i = '\n' then Some i else newline (i + 1)
  in
  match newline t.searched with
  | Some i ->
      let line = take t i in
      t.start <- i + 1;
      t.searched <- i + 1;
      Taken (Some (Utf8.repaired (without_return line)))
  | None when t.ended -> (
      match take t t.stop with
      | "" | "\r" -> Taken None
      | line -> Taken (Some (Utf8.repaired (without_return line))))
  | None ->
      t.searched <- t.stop;
      More

(** All that has not been taken, once the input has ended. *)
let rest t = if t.ended then Taken (Utf8.repaired (take t t.stop)) else More

(** How much to read at a time: as much as OCaml's own buffer holds, so a read leaves nothing there
    that [select] could not see. *)
let chunk = 65536

(** Adds what [read] puts in the buffer it is given, at a place and up to a length, and gives the
    length of. Nothing means the end. *)
let feed t read =
  let held = t.stop - t.start in
  if Bytes.length t.data - t.stop < chunk then begin
    (* Moves the text to the front when that at least halves the buffer's use, and otherwise
       doubles the room, so each byte moves only a few times however long the text grows. *)
    let room = Bytes.length t.data in
    let data = if 2 * (held + chunk) <= room then t.data else Bytes.create (2 * (held + chunk)) in
    Bytes.blit t.data t.start data 0 held;
    t.data <- data;
    t.searched <- t.searched - t.start;
    t.start <- 0;
    t.stop <- held
  end;
  match read t.data t.stop chunk with 0 -> t.ended <- true | n -> t.stop <- t.stop + n
