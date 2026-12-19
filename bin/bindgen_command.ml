(* `mori bindgen HEADER` prints an `extern "C"` block for the functions the header declares
   (D0106). The C compiler's preprocessor reads the header, `$CC -E` with `$CFLAGS`, as
   `mori build` would compile it, so its macros and includes are the ones a build sees. *)

(* The library a header's functions come from when `--from` does not say: its name, as for
   `png.h` and `-lpng`. *)
let default_library header = Filename.remove_extension (Filename.basename header)

(* A link name, as `-l` takes it: no quote or space can end up in the Mori string. *)
let link_name name =
  name <> ""
  && String.for_all
       (function
         | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' | '-' | '.' | '+' -> true | _ -> false)
       name

(* The block in the canonical style: bindgen writes each declaration on one line, and the
   formatter breaks one that runs past the line width, as `mori fmt` would. *)
let canonical text =
  match Mori_fmt.Formatter.format (Mori_diag.Source.make ~id:0 ~path:"bindgen" text) with
  | Ok formatted -> formatted
  | Error _ -> Mori_diag.Ice.fail "Bindgen.write: the block it wrote does not parse"

let run ~from header =
  let library = match from with Some l -> l | None -> default_library header in
  if not (Sys.file_exists header) then begin
    Printf.eprintf "mori bindgen: %s: no such file\n%!" header;
    1
  end
  else if not (link_name library) then begin
    Printf.eprintf
      "mori bindgen: `%s` is not a library's link name, as `-l` takes it: `z` links `libz`\n%!"
      library;
    1
  end
  else
    Build_command.with_temp_dir (fun dir ->
        let cc = Build_command.env_words "CC" [ "cc" ] in
        let output = Filename.concat dir "header.i" in
        let errors = Filename.concat dir "cc.log" in
        let command =
          Filename.quote_command (List.hd cc) ~stderr:errors
            (List.tl cc @ [ "-E"; "-std=gnu11" ]
            @ Build_command.env_words "CFLAGS" []
            @ [ header; "-o"; output ])
        in
        match Sys.command command with
        | 0 ->
            let text = In_channel.with_open_bin output In_channel.input_all in
            (* `from "c"` would link C's library twice; an `extern` block without `from`
               means it already. *)
            let library = if library = "c" then None else Some library in
            print_string
              (canonical
                 (Mori_bindgen.Bindgen.write ~header:(Filename.basename header) ~library text));
            0
        | status ->
            prerr_string (In_channel.with_open_bin errors In_channel.input_all);
            Printf.eprintf "mori bindgen: `%s -E` failed with status %d\n%!" (String.concat " " cc)
              status;
            1)
