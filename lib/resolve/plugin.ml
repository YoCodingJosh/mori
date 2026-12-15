(* Code that `Mori.eval` checks (D0049, D0085) is a script whose std/script is written for
   it: `env` is a record of only the capabilities granted, each under the name `Env` gives
   it, and `print` and `stdin` exist only when `Stdio` is granted. So naming anything else
   is an error while checking, and the plugin can never hold a capability it was not
   handed. *)

type capability = {
  grant : string;  (** the prelude's [Grant] constructor that hands it over *)
  field : string;  (** its field in the plugin's [env] *)
  ty : string;  (** its type, as the generated module writes it *)
  import : string option;  (** the std module that type needs *)
}

(** Every capability a plugin can be granted, in the order its [env] holds them. A [Dir] is
    [env.dir], since [Env] itself holds a file system rather than a directory. *)
let capabilities =
  [
    { grant = "Stdio"; field = "stdio"; ty = "Stdio"; import = None };
    { grant = "Clock"; field = "clock"; ty = "Clock"; import = None };
    { grant = "Random"; field = "random"; ty = "random.Random"; import = Some "std/random" };
    { grant = "Net"; field = "net"; ty = "Net"; import = None };
    { grant = "Dir"; field = "dir"; ty = "fs.Dir"; import = Some "std/fs" };
  ]

(** The name of the generated module's record type for [env]. *)
let env_type = "Env"

(** Whether [d] is the type of a plugin's [env]. *)
let is_env_type (d : Def.t) = d.module_path = "std/script" && d.name = env_type

(** The capabilities granted, by their [Grant] constructors' names, in [env]'s order. *)
let granted grants = List.filter (fun c -> List.mem c.grant grants) capabilities

(* The text of the plugin's std/script. *)
let script_text (granted : capability list) =
  let imports = List.sort_uniq compare (List.filter_map (fun c -> c.import) granted) in
  let fields = List.map (fun c -> Printf.sprintf "%s: %s" c.field c.ty) granted in
  let stdio = List.exists (fun c -> c.grant = "Stdio") granted in
  String.concat "\n"
    ([
       "// The script scope of code that `Mori.eval` checks (D0085), written for its grants.";
       "";
       "module Script";
       "";
     ]
    @ List.map (fun i -> "import " ^ i) imports
    @ (if imports = [] then [] else [ "" ])
    @ [
        "/// The capabilities granted to the plugin.";
        Printf.sprintf "type %s = { %s }" env_type (String.concat ", " fields);
        "";
        Printf.sprintf "pub const env: %s" env_type;
      ]
    @ (if stdio then [ ""; "pub fn print(_ text: String)"; ""; "pub const stdin: Stdio" ] else [])
    @ [ "" ])

(** What a program checked for [Mori.eval] is told about its grants, by their [Grant] constructors'
    names. *)
let make grants : Program.plugin =
  let granted = granted grants in
  { granted = List.map (fun c -> c.field) granted; script = script_text granted }

(** The prelude's names a plugin has only when it is granted [Stdio]. *)
let stdio_names = [ "print"; "stdin" ]
