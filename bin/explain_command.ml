(* `mori explain CODE` prints the page for a diagnostic code, the same text as
   docs/errors/CODE.md. *)

let run codes =
  match codes with
  | [] ->
      prerr_endline "mori explain: give a code, such as E0001";
      1
  | codes ->
      List.fold_left
        (fun status code ->
          let code = String.uppercase_ascii code in
          match List.assoc_opt code Error_pages.all with
          | Some page ->
              print_string page;
              status
          | None ->
              Printf.eprintf "mori explain: there is no code %s\n" code;
              1)
        0 codes
