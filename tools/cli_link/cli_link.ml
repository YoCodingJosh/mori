(* Zarith normally supplies -lgmp. On macOS give the linker its static
   archive first and let it discard the unused dynamic dependency. If the
   compiler's metadata is unfamiliar or ambiguous, keep the default link. *)
let archive line =
  let prefix = "Extra C object files:" in
  if not (String.starts_with ~prefix line) then None
  else
    let flags =
      String.sub line (String.length prefix) (String.length line - String.length prefix)
    in
    match String.split_on_char ' ' (String.trim flags) with
    | [ "-lzarith"; flag; "-lgmp" ] when String.starts_with ~prefix:"-L" flag ->
        let dir = String.sub flag 2 (String.length flag - 2) in
        let path = Filename.concat dir "libgmp.a" in
        if Filename.is_relative dir || (not (Sys.file_exists path)) || Sys.is_directory path then
          None
        else Some path
    | _ -> None

let () =
  let lines = In_channel.input_lines stdin in
  match List.find_map archive lines with
  | Some path when Sys.argv.(1) = "auto" ->
      Printf.printf "(-ccopt %S -ccopt -Wl,-dead_strip_dylibs)\n" path
  | Some _ | None -> print_endline "()"
