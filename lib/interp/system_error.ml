(** What the system's message for [e] says, as a clause: "connection refused". *)
let reason (e : Unix.error) =
  let text = Unix.error_message e in
  if text = "" then text else String.uncapitalize_ascii text
