(* Internal compiler errors. A user's mistake is a diagnostic; a broken invariant
   inside the compiler is an [Ice], whose message names the invariant so the bug
   report says what went wrong rather than where. *)

exception Ice of string

let () =
  Printexc.register_printer (function
    | Ice message -> Some ("internal compiler error: " ^ message)
    | _ -> None)

(** [fail "fmt" ...] raises [Ice] with a formatted message. *)
let fail fmt = Printf.ksprintf (fun message -> raise (Ice message)) fmt
