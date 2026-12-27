(* The system's random bytes, which `env.random` draws from (D0169), so nobody can work out a token
   from the ones before it. They are read a block at a time, since each read is a system call. *)

type t = {
  read : int -> string option;  (** that many bytes, or [None] when the system gives none *)
  mutable block : string;
  mutable used : int;  (** how much of [block] has been given out *)
}

let block_size = 256
let make read = { read; block = ""; used = 0 }

(* From the device that Linux, macOS and the BSDs all have. *)
let from_device n =
  let bytes = Bytes.create n in
  let rec fill fd at =
    if at = n then true
    else
      match Unix.read fd bytes at (n - at) with
      | 0 -> false
      | got -> fill fd (at + got)
      | exception Unix.Unix_error (EINTR, _, _) -> fill fd at
  in
  (* An unbuffered descriptor, since a channel would read 64 KB each time. *)
  match Unix.openfile "/dev/urandom" [ O_RDONLY; O_CLOEXEC ] 0 with
  | exception Unix.Unix_error _ -> None
  | fd ->
      let filled =
        Fun.protect
          ~finally:(fun () -> Unix.close fd)
          (fun () -> try fill fd 0 with Unix.Unix_error _ -> false)
      in
      if filled then Some (Bytes.unsafe_to_string bytes) else None

let system () = make from_device

(** The next 64 bits, or [None] when the system gives none. *)
let next t =
  let ready =
    t.used + 8 <= String.length t.block
    ||
    match t.read block_size with
    | Some block ->
        t.block <- block;
        t.used <- 0;
        true
    | None -> false
  in
  if not ready then None
  else
    let bits = String.get_int64_le t.block t.used in
    t.used <- t.used + 8;
    Some bits
