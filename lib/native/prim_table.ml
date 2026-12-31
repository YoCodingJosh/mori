(* The primitives `mori build` can compile, each with the runtime's C function that does it
   (runtime/). A primitive borrows its arguments unless [consumes] says otherwise, and
   gives back a value of its own. One that can crash takes its call's site, so the crash
   says where it happened. A program using a primitive not listed here gets E0108 instead
   of C that will not link (D0094). *)

type consumes = Positions of int list | All

type entry = {
  name : string;  (** as Core names it: [List.set], [String.concat], [+] *)
  c : string;  (** the C function *)
  consumes : consumes;
  site : bool;  (** whether it takes the call's site, after its arguments *)
  callback : bool;  (** whether it may call into Mori, so the trace keeps the call's site *)
  variadic : bool;  (** whether it takes its arguments as a count and an array *)
  option : bool;
      (** whether it gives an Option, which its C function gives as what is in it, or MORI_NOTHING
          (D0135) *)
}

let consumed entry i = match entry.consumes with All -> true | Positions ps -> List.mem i ps

let prim ?(consumes = Positions []) ?(site = false) ?(callback = false) ?(variadic = false)
    ?(option = false) name c =
  { name; c; consumes; site; callback; variadic; option }

(* The integer types of fixed width, with [None] for an Int64, which is an Int at run time. *)
let widths : (string * Mori_core.Ir.sized option) list =
  [
    ("Int8", Some I8);
    ("Int16", Some I16);
    ("Int32", Some I32);
    ("Int64", None);
    ("UInt8", Some U8);
    ("UInt16", Some U16);
    ("UInt32", Some U32);
    ("UInt64", Some U64);
  ]

let sized_types = List.map fst widths

(** The methods that make a `Float` from one, each with the C function that does it on plain
    numbers. The first few are exact, so C may work them out while compiling. The rest are the
    runtime's, which calls the C library as the interpreter does: a compiler that knew a constant's
    sine might round it another way (D0169). *)
let on_float =
  [
    ("Float.sqrt()", "sqrt");
    ("Float.floor()", "floor");
    ("Float.ceil()", "ceil");
    ("Float.round()", "rint");
    ("Float.abs()", "fabs");
    ("Float.sin()", "mori_sin");
    ("Float.cos()", "mori_cos");
    ("Float.tan()", "mori_tan");
    ("Float.exp()", "mori_exp");
    ("Float.ln()", "mori_ln");
    ("Float.log2()", "mori_log2");
    ("Float.log10()", "mori_log10");
  ]

(* Showing a built-in type: the same text for `show` and `debug`, as Prims.show writes it. *)
let shows () =
  List.concat_map
    (fun t -> [ prim (t ^ ".show") "mori_p_show"; prim (t ^ ".debug") "mori_p_show" ])
    ([ "Int"; "Float"; "Bool"; "Range"; "Decimal"; "BigInt"; "Duration" ] @ sized_types)

(* An integer type's conversion from an Int, which crashes when the number does not fit, and
   back. An Int64 is an Int at run time. *)
let conversions t =
  [
    prim ~site:true (t ^ ".from(_:)") ("mori_p_" ^ String.lowercase_ascii t ^ "_from");
    prim ~site:true (t ^ ".to_int()") "mori_p_sized_to_int";
  ]

(* Arithmetic that wraps, and an integer's bits (D0129). *)
let on_two = [ "wrapping_add"; "wrapping_sub"; "wrapping_mul"; "bit_and"; "bit_or"; "bit_xor" ]
let shifts = [ "shl"; "shr" ]

let bits () =
  List.concat_map
    (fun t ->
      List.map (fun name -> prim (t ^ "." ^ name ^ "(_:)") ("mori_p_" ^ name)) on_two
      @ List.map (fun name -> prim ~site:true (t ^ "." ^ name ^ "(_:)") ("mori_p_" ^ name)) shifts
      @ [ prim (t ^ ".bit_not()") "mori_p_bit_not" ])
    ("Int" :: sized_types)

(** The type and method of a primitive that is a method of an integer type and gives an integer of
    that type back: [UInt8.shl(_:)] is [(Some U8, "shl")]. The type is [None] for an [Int]. *)
let on_integer name =
  match String.split_on_char '.' name with
  | [ t; signature ] ->
      let method_ = List.hd (String.split_on_char '(' signature) in
      if List.mem method_ (("from" :: "bit_not" :: shifts) @ on_two) then
        Option.map (fun width -> (width, method_)) (List.assoc_opt t (("Int", None) :: widths))
      else None
  | _ -> None

(* The C integer types (D0054) are each a sized integer, or an Int, as wide as the platform's C
   type. *)
let integers () =
  List.concat_map conversions (sized_types @ [ "CInt"; "CUInt"; "CLong"; "CULong"; "CSize" ])
  @ List.map (fun t -> prim (t ^ ".to_float()") "mori_p_sized_to_float") sized_types
  @ bits ()
  @ [
      prim "CFloat.from(_:)" "mori_p_cfloat_from"; prim "CFloat.to_float()" "mori_p_cfloat_to_float";
    ]

(* The prelude's sigils have a checked literal, a parser, and Show and Json dictionaries. *)
let sigils () =
  List.concat_map
    (fun (t, sigil) ->
      let c = "mori_p_" ^ String.lowercase_ascii t in
      [
        prim ("~" ^ sigil) (c ^ "_literal");
        prim (t ^ ".parse(_:)") (c ^ "_parse");
        prim (t ^ ".show") "mori_p_sigil_show";
        prim (t ^ ".debug") "mori_p_sigil_show";
        prim (t ^ "Error.show") "mori_p_sigil_show";
        prim (t ^ "Error.debug") "mori_p_sigil_show";
        prim (t ^ ".to_json") "mori_p_sigil_to_json";
        prim (t ^ ".from_json") (c ^ "_from_json");
      ])
    [ ("Url", "u"); ("Version", "v"); ("Date", "d") ]

(* Integer member names are their digits. Conversion back checks the key type's
   range just as for a JSON number (D0076). *)
let integer_json () =
  List.concat_map
    (fun t ->
      let read = "mori_p_" ^ String.lowercase_ascii t ^ "_from_json" in
      let write =
        if t = "Int" || t = "Int64" then "mori_p_int_to_json" else "mori_p_number_to_json"
      in
      [
        prim (t ^ ".to_json") write;
        prim (t ^ ".from_json") read;
        prim (t ^ ".to_json_key") "mori_p_show";
        prim (t ^ ".from_json_key") (read ^ "_key");
      ])
    ("Int" :: "BigInt" :: sized_types)

(* What Lower also makes of `List.append`, which gives `()` beside the list. *)
let appended = prim "List.appended(_:)" ~consumes:(Positions [ 0; 1 ]) "mori_list_appended"

(* What Walk makes of a list's method given a block: an empty list with room for an element for
   each that a list or range has, a list sorted by the list of its elements' keys (D0137), and
   the method's call kept in a crash's trace while its loop runs, whose depth [trace_enter] gives
   for [trace_leave] to go back to. *)
let sorted_by_keys = prim "List.sorted_by_keys" "mori_p_list_sorted_by_keys"
let room_for = prim ~site:true "List.room_for" "mori_list_room_for"

(* An append to the private output of [room_for]. Keep the same ownership and boxed
   fallback as an ordinary append. Emit can store raw numbers directly. *)
let fill = { appended with name = "List.fill" }

(* A numeric filter writes into its private buffer, borrowing it until the
   last step gives the retained prefix back as a list. *)
let filter_put = prim "List.filter_put" "mori_list_filter_put"
let filter_end = prim ~consumes:(Positions [ 0 ]) "List.filter_end" "mori_list_filter_end"
let trace_enter = prim ~site:true "trace.enter" "mori_enter"
let trace_leave = prim "trace.leave" "mori_leave"

(* Interpreted commands never need to construct the native primitive table. *)
let entries () =
  shows () @ integers () @ sigils ()
  @ [
      (* Operators: the checked arithmetic and the comparisons have inline paths for two
         small Ints (mori.h). *)
      prim ~site:true "+" "mori_add";
      prim ~site:true "-" "mori_sub";
      prim ~site:true "*" "mori_mul";
      prim ~site:true "/" "mori_div";
      prim ~site:true "%" "mori_rem";
      prim ~site:true "**" "mori_pow";
      prim ~site:true "neg" "mori_neg";
      prim "not" "mori_not";
      prim "==" "mori_eq";
      prim "!=" "mori_ne";
      prim "<" "mori_lt";
      prim "<=" "mori_le";
      prim ">" "mori_gt";
      prim ">=" "mori_ge";
      prim "min(_:_:)" "mori_min";
      prim "max(_:_:)" "mori_max";
      (* Numbers. *)
      prim "Float.sqrt()" "mori_p_float_sqrt";
      prim "Float.floor()" "mori_p_float_floor";
      prim "Float.ceil()" "mori_p_float_ceil";
      prim "Float.round()" "mori_p_float_round";
      prim "Float.abs()" "mori_p_float_abs";
      prim "Float.sin()" "mori_p_float_sin";
      prim "Float.cos()" "mori_p_float_cos";
      prim "Float.tan()" "mori_p_float_tan";
      prim "Float.exp()" "mori_p_float_exp";
      prim "Float.ln()" "mori_p_float_ln";
      prim "Float.log2()" "mori_p_float_log2";
      prim "Float.log10()" "mori_p_float_log10";
      prim "Float.atan2(_:)" "mori_p_float_atan2";
      prim ~site:true "Float.to_int()" "mori_p_float_to_int";
      (* Time: a Duration's arithmetic is the operators' (rt_time.c). *)
      prim ~option:true "String.to_duration()" "mori_p_string_to_duration";
      prim "Clock.now()" "mori_p_clock_now";
      prim ~site:true "Clock.sleep(for:)" "mori_p_clock_sleep";
      (* Actors (rt_proc.c). Sends and spawns are Lower's, below. *)
      prim ~site:true "Task.await()" "mori_p_task_await";
      prim ~site:true "Task.await_all(_:)" "mori_p_task_await_all";
      prim "Ref.show" "mori_p_ref_show";
      prim "Ref.debug" "mori_p_ref_show";
      prim "finish" "mori_p_finish";
      (* Lower gives `link` where it was called, as its crash reports say it. *)
      prim ~site:true "link(_:)" "mori_p_link";
      prim ~site:true "monitor(_:)" "mori_p_monitor";
      prim "demonitor(_:)" "mori_p_demonitor";
      prim "Monitor.show" "mori_p_monitor_show";
      prim "Monitor.debug" "mori_p_monitor_show";
      prim ~site:true "supervisor.Supervisor.start(strategy:children:)" "mori_p_supervisor_start";
      prim ~site:true "supervisor.Supervisor.add(_:to:)" "mori_p_supervisor_add";
      prim "supervisor.Supervisor.init" "mori_p_supervisor_init";
      prim "supervisor.Supervisor.restarts()" "mori_p_supervisor_restarts";
      prim "time.ManualClock.init" "mori_p_manual_clock_init";
      prim "time.ManualClock.now()" "mori_p_manual_clock_now";
      prim ~site:true "time.ManualClock.advance(by:)" "mori_p_manual_clock_advance";
      prim "time.ManualClock.clock()" "mori_p_manual_clock_clock";
      prim ~site:true "Float.to_fixed(_:)" "mori_p_float_to_fixed";
      prim "Int.to_float()" "mori_p_int_to_float";
      prim "Int.to_decimal()" "mori_p_int_to_decimal";
      prim "Int.to_big_int()" "mori_p_int_to_big_int";
      prim "Decimal.places()" "mori_p_decimal_places";
      prim ~site:true "Decimal.to_fixed(_:)" "mori_p_decimal_to_fixed";
      prim ~option:true "String.to_decimal()" "mori_p_string_to_decimal";
      prim "List[Decimal].sum()" "mori_p_list_sum_decimal";
      (* Regexes and matches. *)
      prim "Regex.show" "mori_p_regex_show";
      prim "Regex.debug" "mori_p_regex_show";
      prim "=~" "mori_p_regex_matches";
      prim ~option:true "Regex.find(_:)" "mori_p_regex_find";
      prim "Regex.find_all(_:)" "mori_p_regex_find_all";
      prim ~option:true "Regex.match_pattern" "mori_p_regex_match_pattern";
      prim "Match.text()" "mori_p_match_text";
      prim "Match.start()" "mori_p_match_start";
      prim "Match.capture" "mori_p_match_capture";
      prim ~option:true "Match.optional_capture" "mori_p_match_optional_capture";
      prim "String.scan(_:)" "mori_p_string_scan";
      prim ~callback:true "String.replace(matches:with:)" "mori_p_string_replace_matches";
      (* Text. *)
      prim "String.show" "mori_p_string_show";
      prim "String.debug" "mori_p_string_debug";
      (* Consumes its first piece, so `s = "#{s}..."` grows [s] in place (D0124). *)
      prim "String.concat" ~consumes:(Positions [ 0 ]) ~variadic:true "mori_p_string_concat";
      prim "String.length()" "mori_p_string_length";
      prim "String.chars()" "mori_p_string_chars";
      prim ~option:true "String.to_int()" "mori_p_string_to_int";
      prim "String.to_utf8()" "mori_p_string_to_utf8";
      prim "Bytes.to_list()" "mori_p_bytes_to_list";
      prim "Bytes.ptr()" "mori_p_bytes_ptr";
      prim "Ptr.is_null()" "mori_p_ptr_is_null";
      prim "List[String].join(_:)" "mori_p_list_join";
      prim "String.trim()" "mori_p_string_trim";
      prim "String.trim_end()" "mori_p_string_trim_end";
      prim "String.trim_start()" "mori_p_string_trim_start";
      prim "String.drop(_:)" "mori_p_string_drop";
      prim "String.contains(_:)" "mori_p_string_contains";
      prim "String.lower()" "mori_p_string_lower";
      prim "String.upper()" "mori_p_string_upper";
      prim "String.capitalized()" "mori_p_string_capitalized";
      prim "String.take(_:)" "mori_p_string_take";
      prim "String.drop_last(_:)" "mori_p_string_drop_last";
      prim "String.starts_with(_:)" "mori_p_string_starts_with";
      prim "String.ends_with(_:)" "mori_p_string_ends_with";
      prim ~site:true "String.repeat(_:)" "mori_p_string_repeat";
      prim "String.split(_:)" "mori_p_string_split";
      prim "String.replace(_:with:)" "mori_p_string_replace";
      prim "String.lines()" "mori_p_string_lines";
      prim ~option:true "String.to_float()" "mori_p_string_to_float";
      prim ~option:true "String.from_utf8(_:)" "mori_p_string_from_utf8";
      prim "String.from_utf8(replacing:)" "mori_p_string_from_utf8_replacing";
      (* Bytes. *)
      (* Reify embeds comptime Bytes in a length-delimited string, including any NULs. *)
      prim "Bytes.raw" "mori_p_string_to_utf8";
      prim "Bytes.build" ~variadic:true ~site:true "mori_p_bytes_build";
      prim ~option:true "Bytes.match" "mori_p_bytes_match";
      prim "Bytes.length()" "mori_p_bytes_length";
      prim "Bytes.take(_:)" "mori_p_bytes_take";
      prim ~site:true "Bytes.zeroed(_:)" "mori_p_bytes_zeroed";
      prim "Bytes.to_hex()" "mori_p_bytes_to_hex";
      prim ~option:true "Bytes.from_hex(_:)" "mori_p_bytes_from_hex";
      prim "Bytes.show" "mori_p_bytes_show";
      prim "Bytes.debug" "mori_p_bytes_show";
      (* Showing. *)
      prim ~callback:true "Tuple.show" ~variadic:true "mori_p_tuple_show";
      prim ~callback:true "Tuple.debug" ~variadic:true "mori_p_tuple_show";
      prim ~callback:true "dbg(_:)" "mori_p_dbg";
      (* A script's scope, standard input and output, and `main`'s error. *)
      prim "script.print(_:)" "mori_p_script_print";
      prim "script.env" "mori_p_script_env";
      prim "script.stdin" "mori_p_script_stdin";
      prim "Stdio.print(_:)" "mori_p_stdio_print";
      prim "Stdio.write(_:)" "mori_p_stdio_write";
      prim "Stdio.print_error(_:)" "mori_p_stdio_print_error";
      prim ~option:true "Stdio.read_line()" "mori_p_stdio_read_line";
      prim "counter()" "mori_p_counter";
      prim "Counter.next()" "mori_p_counter_next";
      prim "Stdio.read_all()" "mori_p_stdio_read_all";
      prim "main.failed" "mori_p_main_failed";
      prim ~option:true "Vars.get(_:)" "mori_p_vars_get";
      prim "Fs.dir(_:)" "mori_p_fs_dir";
      prim "fs.Dir.read_only()" "mori_p_dir_read_only";
      prim "fs.Dir.read(_:)" "mori_p_dir_read";
      prim "fs.Dir[ReadWrite].create()" "mori_p_dir_create";
      prim "fs.Dir.read_bytes(_:)" "mori_p_dir_read_bytes";
      prim "fs.Dir.list(_:)" "mori_p_dir_list";
      prim "fs.Dir[ReadWrite].write(_:text:)" "mori_p_dir_write";
      prim "fs.Dir[ReadWrite].write(_:bytes:)" "mori_p_dir_write";
      prim "fs.Dir[ReadWrite].append(_:text:)" "mori_p_dir_append";
      prim ~site:true "random.Random.string(length:from:)" "mori_p_random_string";
      prim "random.Random.seeded(_:)" "mori_p_random_seeded";
      prim ~site:true "random.Random.int(in:)" "mori_p_random_int";
      prim ~site:true "random.Random.float()" "mori_p_random_float";
      (* Lists: those that change a list consume it, so a unique one changes in place. *)
      prim "List.of" ~consumes:All ~variadic:true "mori_p_list_of";
      prim "List.index" ~site:true "mori_list_index_fast";
      prim "List.set" ~consumes:(Positions [ 0; 2 ]) ~site:true "mori_list_set";
      prim ~option:true "List.get(_:)" "mori_p_list_get";
      prim ~callback:true "List.show" "mori_p_list_show";
      prim ~callback:true "List.debug" "mori_p_list_show";
      prim "Option.is_some" "mori_p_option_is_some";
      prim "List.length()" "mori_p_list_length";
      prim ~callback:true "List.map(_:)" "mori_p_list_map";
      prim ~callback:true "List.count(_:)" "mori_p_list_count";
      prim ~callback:true "List.fold(_:_:)" ~consumes:(Positions [ 1 ]) "mori_p_list_fold";
      prim "List.enumerate()" "mori_p_list_enumerate";
      prim ~option:true "List.index_of(_:)" "mori_p_list_index_of";
      prim "List[Int].sum()" ~site:true "mori_p_list_sum_int";
      prim "List[Float].sum()" "mori_p_list_sum_float";
      prim "List.take(_:)" "mori_p_list_take";
      prim "List.drop(_:)" "mori_p_list_drop";
      prim "List.drop_last(_:)" "mori_p_list_drop_last";
      prim "List.reversed()" "mori_p_list_reversed";
      prim ~option:true "List.last()" "mori_p_list_last";
      appended;
      prim ~callback:true "List.filter(_:)" "mori_p_list_filter";
      prim ~callback:true "List.filter_map(_:)" "mori_p_list_filter_map";
      prim ~callback:true ~option:true "List.find(_:)" "mori_p_list_find";
      prim ~callback:true "List.all(_:)" "mori_p_list_all";
      prim ~callback:true "List.any(_:)" "mori_p_list_any";
      prim "List.zip(_:)" "mori_p_list_zip";
      prim "List.contains(_:)" "mori_p_list_contains";
      prim ~option:true "List.max()" "mori_p_list_max";
      prim ~option:true "List.min()" "mori_p_list_min";
      prim "List[List[T]].flatten()" "mori_p_list_flatten";
      prim "List.remove(at:)" ~consumes:(Positions [ 0 ]) ~site:true "mori_p_list_remove_at";
      prim ~callback:true "List.sorted_by(_:)" "mori_p_list_sorted_by";
      prim ~callback:true "List.group_by(_:)" "mori_p_list_group_by";
      (* Maps: those that change a map consume it, so a unique one changes in place. *)
      prim "Map.of" ~consumes:All ~variadic:true "mori_p_map_of";
      prim "Map.index" ~site:true "mori_p_map_index";
      prim "Map.set" ~consumes:All "mori_p_map_set";
      prim "Map.from_list(_:)" "mori_p_map_from_list";
      prim "Map.length()" "mori_p_map_length";
      prim ~option:true "Map.get(_:)" "mori_p_map_get";
      prim "Map.keys()" "mori_p_map_keys";
      prim "Map.values()" "mori_p_map_values";
      prim "Map.entries()" "mori_p_map_entries";
      prim ~callback:true "Map.show" "mori_p_map_show";
      prim ~callback:true "Map.debug" "mori_p_map_show";
      (* Ranges. *)
      prim "Range.exclusive" "mori_p_range_exclusive";
      prim "Range.inclusive" "mori_p_range_inclusive";
      prim ~callback:true ~site:true "Range.map(_:)" "mori_p_range_map";
      prim "Range.contains(_:)" "mori_p_range_contains";
      prim ~callback:true "Range.filter(_:)" "mori_p_range_filter";
      prim ~callback:true "Range.fold(_:_:)" ~consumes:(Positions [ 1 ]) "mori_p_range_fold";
      prim ~site:true "Range.to_list()" "mori_p_range_to_list";
      (* std/http (rt_http.c). A server's jobs and a client's request park their process,
         as a call does, rather than calling back. *)
      prim "Net.only(hosts:)" "mori_p_net_only";
      prim "http.reason(_:)" "mori_p_http_reason";
      prim ~callback:true "http.Response.created(json:)" "mori_p_http_created";
      prim "http.Response.redirect(_:)" "mori_p_http_redirect";
      prim "http.Response.not_found()" "mori_p_http_not_found";
      prim "http.Response.text(_:)" "mori_p_http_text";
      prim ~site:true "http.Response.text(_:status:)" "mori_p_http_text_status";
      prim ~callback:true "http.Response.from_result(_:)" "mori_p_http_from_result";
      prim "http.bad_request" "mori_p_http_bad_request";
      prim "http.Server.start(_:port:handler:)" "mori_p_http_server_start";
      prim "http.Server.listen(_:port:handler:)" "mori_p_http_server_listen";
      prim "http.Server.port()" "mori_p_http_server_port";
      prim "http.Server.stop()" "mori_p_http_server_stop";
      prim "http.request(_:_:_:headers:body:timeout:)" "mori_p_http_request";
      (* JSON. *)
      prim "json.parse(_:)" "mori_p_json_parse";
      prim ~callback:true "json.encode(_:)" "mori_p_json_encode";
      prim ~callback:true "json.decode(_:)" "mori_p_json_decode";
      prim ~callback:true "json.from_value(_:)" "mori_p_json_from_value";
      prim "json.number" "mori_p_json_number";
      prim "json.invalid(_:)" "mori_p_json_invalid";
      prim "json.Error.show" "mori_p_json_error_show";
      prim "json.Error.debug" "mori_p_json_error_show";
      prim ~variadic:true ~consumes:All "json.object" "mori_p_json_object";
      prim ~callback:true "json.record" "mori_p_json_record";
      prim "json.variant" "mori_p_json_variant";
      prim ~callback:true "json.variant_of" "mori_p_json_variant_of";
      prim "Bool.to_json" "mori_p_bool_to_json";
      prim "Bool.from_json" "mori_p_bool_from_json";
      prim "String.to_json" "mori_p_string_to_json";
      prim "String.from_json" "mori_p_string_from_json";
      prim "String.to_json_key" "mori_p_string_show";
      prim "String.from_json_key" "mori_p_string_from_json_key";
      prim "Float.to_json" "mori_p_float_to_json";
      prim "Float.from_json" "mori_p_float_from_json";
      prim "Decimal.to_json" "mori_p_number_to_json";
      prim "Decimal.from_json" "mori_p_decimal_from_json";
      prim ~callback:true "Option.to_json" "mori_p_option_to_json";
      prim ~callback:true "Option.from_json" "mori_p_option_from_json";
      prim ~callback:true "List.to_json" "mori_p_list_to_json";
      prim ~callback:true "List.from_json" "mori_p_list_from_json";
      prim ~callback:true ~variadic:true "Tuple.to_json" "mori_p_tuple_to_json";
      prim ~callback:true ~variadic:true "Tuple.from_json" "mori_p_tuple_from_json";
      prim ~callback:true "Map.to_json" "mori_p_map_to_json";
      prim ~callback:true "Map.from_json" "mori_p_map_from_json";
    ]
  @ integer_json ()

module Smap = Map.Make (String)

let table =
  Lazy.Mutexed.from_fun (fun () ->
      List.fold_left (fun m e -> Smap.add e.name e m) Smap.empty (entries ()))

let find name = Smap.find_opt name (Lazy.Mutexed.force table)

(** The loop steps Lower emits for a `for` (mori.h). *)
let iter_empty = prim "iter.empty" "mori_iter_empty"

let iter_first = prim "iter.first" "mori_iter_first"
let iter_last = prim "iter.last" "mori_iter_last"
let iter_at = prim "iter.at" "mori_iter_at"
let iter_succ = prim "iter.succ" "mori_iter_succ"
let line_last = prim "line.last" "mori_line_last"
let line_stop = prim "line.stop" "mori_line_stop"
let line_at = prim "line.at" "mori_line_at"
let byte_last = prim "byte.last" "mori_byte_last"
let byte_at = prim "byte.at" "mori_byte_at"
let equal = prim "==" "mori_eq"

(** These operations only read the length or data common to Bytes and String. *)
let reads_bytes p = p.name = "Bytes.length()" || p == byte_last || p == byte_at

(** The two results of Map.remove. Prepare consumes the map. Take transfers the removed value out of
    the prepared map, as an Option that is held as its fields unless a block is needed (D0135). *)
let map_prepare = prim ~consumes:(Positions [ 0 ]) "Map.prepare" "mori_map_prepare"

let map_take = prim ~option:true "Map.take" "mori_map_take"

(** What Lower emits for actors (rt_proc.c): a spawn takes the actor's behavior and its header's
    values as a tuple, and a send takes the target, the message's name and its arguments as a tuple,
    both of which it consumes. A call that fails crashes at its site. *)
let spawn = prim ~consumes:(Positions [ 1 ]) "spawn" "mori_p_spawn"

let cast = prim ~consumes:(Positions [ 2 ]) "send (cast)" "mori_p_cast"
let call = prim ~consumes:(Positions [ 2 ]) ~site:true "send (call)" "mori_p_call"
let try_call = prim ~consumes:(Positions [ 2 ]) "send (try)" "mori_p_try_call"
let async = prim ~consumes:(Positions [ 2 ]) "send (async)" "mori_p_async"

(** One call or loop step, in a program that spawns actors (mori.h). *)
let tick = prim "tick" "mori_tick"

(** `List.index` whose element is only looked at while the list is still held, so it is not counted
    (Borrow). *)
let index_borrowed = prim ~site:true "List.index (borrowed)" "mori_list_index_borrow"

(** The memory of a list's element that the block made next is about to replace (Reuse, D0134). *)
let take_room = prim "List.take_room" "mori_list_take_room"

(** `min` and `max` of two Ints (Simplify), which need no dictionary: `Ord` has no methods, so the
    ordering is the built-in one. Emit writes them inline. *)
let int_min = prim "min (Int)" "mori_imin"

let int_max = prim "max (Int)" "mori_imax"

(** The same of two Floats (D0123). *)
let float_min = prim "min (Float)" "mori_fmin"

let float_max = prim "max (Float)" "mori_fmax"

(** And of two sized integers (D0130), whose type Emit adds. *)
let sized_min = prim "min (sized)" "mori_sized_min"

let sized_max = prim "max (sized)" "mori_sized_max"
