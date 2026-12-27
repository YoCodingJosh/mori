(* The registry of diagnostic codes. Every code has a page at
   docs/errors/<id>.md, which `mori explain` prints, and at least one cram test
   that shows it; test/unit/codes_test.ml checks both. Codes are never reused or
   renumbered, like decision records. *)

type t = { id : string; title : string }

(** Where the code's page is on the web. *)
let page code =
  Printf.sprintf "https://github.com/YoCodingJosh/mori/blob/main/docs/errors/%s.md" code.id

(* Lexical errors (M2). *)

let unexpected_character = { id = "E0001"; title = "unexpected character" }
let invalid_utf8 = { id = "E0002"; title = "invalid UTF-8" }
let number_suffix = { id = "E0003"; title = "invalid number suffix" }
let missing_hex_digits = { id = "E0004"; title = "hex literal without digits" }
let unterminated_string = { id = "E0005"; title = "unterminated string" }
let unknown_escape = { id = "E0006"; title = "unknown escape" }
let unicode_escape = { id = "E0007"; title = "invalid Unicode escape" }
let unterminated_interpolation = { id = "E0008"; title = "unterminated interpolation" }
let sigil_interpolation = { id = "E0009"; title = "interpolation in a sigil" }
let single_quote = { id = "E0010"; title = "single-quoted string" }
let unterminated_triple = { id = "E0011"; title = "unterminated triple-quoted string" }
let text_after_triple = { id = "E0012"; title = "text after an opening triple quote" }
let triple_close_line = { id = "E0013"; title = "closing triple quote not on its own line" }
let triple_indent = { id = "E0014"; title = "under-indented line in a triple-quoted string" }
let unterminated_regex = { id = "E0015"; title = "unterminated regex" }
let regex_flag = { id = "E0016"; title = "invalid regex flag" }

(* Syntax errors (M3). *)

let unexpected_token = { id = "E0017"; title = "unexpected token" }
let unclosed_delimiter = { id = "E0018"; title = "unclosed delimiter" }
let expected_expression = { id = "E0019"; title = "expected an expression" }
let expected_pattern = { id = "E0020"; title = "expected a pattern" }
let expected_type = { id = "E0021"; title = "expected a type" }
let statement_end = { id = "E0022"; title = "expected the end of a statement" }
let statement_in_module = { id = "E0023"; title = "statement in a module" }
let chained_comparison = { id = "E0024"; title = "chained comparison" }
let bare_range = { id = "E0025"; title = "range without `<` or `=`" }
let bit_operator = { id = "E0026"; title = "shift or bit operator" }
let angle_brackets = { id = "E0027"; title = "type arguments in angle brackets" }
let message_send = { id = "E0028"; title = "`send`, `try` or `async` without a message send" }
let not_a_place = { id = "E0029"; title = "assignment to something that is not a place" }
let fat_arrow = { id = "E0030"; title = "`=>` instead of `->`" }
let variant_bar = { id = "E0031"; title = "variant without a leading `|`" }
let type_alias = { id = "E0032"; title = "type alias" }
let plain_string = { id = "E0033"; title = "interpolation where a plain string is needed" }
let else_newline = { id = "E0034"; title = "`else` on a new line" }
let misplaced_pub = { id = "E0035"; title = "`pub` where it does not apply" }
let misplaced_member = { id = "E0036"; title = "member that does not belong here" }
let spawn_label = { id = "E0037"; title = "unlabeled argument to `spawn`" }
let misplaced_header = { id = "E0038"; title = "import or module header out of place" }

(* Regex syntax (M5); the lexer checks each regex literal with lib/syntax/regex.ml. *)

let invalid_regex = { id = "E0039"; title = "invalid regex" }
let capture_name = { id = "E0040"; title = "invalid capture name" }

(* Name resolution (M5). *)

let unknown_name = { id = "E0041"; title = "unknown name" }
let unknown_type = { id = "E0042"; title = "unknown type" }
let unknown_module = { id = "E0043"; title = "unknown module" }
let not_in_module = { id = "E0044"; title = "name not found in a module or type" }
let private_item = { id = "E0045"; title = "private name" }
let import_cycle = { id = "E0046"; title = "import cycle" }
let duplicate_definition = { id = "E0047"; title = "name defined twice" }
let call_labels = { id = "E0048"; title = "labels that no function takes" }
let ambiguous_call = { id = "E0049"; title = "name that could mean two functions" }
let unknown_field = { id = "E0050"; title = "unknown field" }
let opaque_constructor = { id = "E0051"; title = "opaque constructor outside its module" }

let built_in_outside_std =
  { id = "E0052"; title = "built-in declaration outside the standard library" }

let nested_it = { id = "E0053"; title = "`it` in a block inside another that uses `it`" }
let self_outside_method = { id = "E0054"; title = "`self` outside a method" }
let foreign_type = { id = "E0055"; title = "function or extension on the wrong module's type" }
let module_header = { id = "E0056"; title = "module header that does not match its file" }

(* Type errors (M6). *)

let mismatched_types = { id = "E0057"; title = "mismatched types" }
let type_arity = { id = "E0058"; title = "wrong number of type arguments" }
let call_type = { id = "E0059"; title = "call that does not fit the callee's type" }
let integer_range = { id = "E0060"; title = "integer literal out of range" }
let not_var = { id = "E0061"; title = "assignment to a binding that is not `var`" }
let captured_assignment = { id = "E0062"; title = "assignment to a captured binding" }
let jump_outside_loop = { id = "E0063"; title = "`break` or `continue` outside a loop" }
let pub_const_type = { id = "E0064"; title = "public constant without a type" }
let const_cycle = { id = "E0065"; title = "constants that refer to each other" }
let else_falls_through = { id = "E0066"; title = "`let ... else` whose `else` does not leave" }
let missing_fields = { id = "E0067"; title = "record literal without all its fields" }
let record_type_unknown = { id = "E0068"; title = "record literal whose type is not known" }

let try_operand =
  { id = "E0069"; title = "`?` on a value that is neither an `Option` nor a `Result`" }

let try_context = { id = "E0070"; title = "`?` where the function cannot return the failure" }
let not_optional = { id = "E0071"; title = "`?.` or `??` on a value that is not optional" }
let pattern_arity = { id = "E0072"; title = "constructor pattern with the wrong number of fields" }
let non_exhaustive = { id = "E0073"; title = "`match` that does not cover every value" }
let refutable = { id = "E0074"; title = "pattern that can fail where one that cannot is needed" }
let missing_impl = { id = "E0075"; title = "type that does not implement a protocol it needs" }
let unknown_impl_type = { id = "E0076"; title = "protocol needed of a type that is not known" }
let impl_missing = { id = "E0077"; title = "`impl` without a method its protocol requires" }
let impl_extra = { id = "E0078"; title = "`impl` with a method its protocol does not declare" }

let impl_signature =
  { id = "E0079"; title = "`impl` method that does not match its protocol's declaration" }

let orphan_impl = { id = "E0080"; title = "`impl` outside the packages of its protocol and type" }
let duplicate_impl = { id = "E0081"; title = "type that implements a protocol twice" }
let not_protocol = { id = "E0082"; title = "bound or `impl` that names something not a protocol" }
let unknown_method = { id = "E0083"; title = "method the receiver's type does not have" }
let unknown_receiver = { id = "E0084"; title = "method call on a value whose type is not known" }
let not_place = { id = "E0085"; title = "a `var` argument that is not a place" }
let segment_kind = { id = "E0086"; title = "binary segment kind that does not exist" }
let rest_not_last = { id = "E0087"; title = "`bytes` segment before the end of a pattern" }
let sigil_rejected = { id = "E0088"; title = "sigil literal whose text the sigil rejects" }
let not_a_message = { id = "E0090"; title = "`send`, `try` or `async` on something not a message" }

let unhandled_message =
  { id = "E0091"; title = "actor that does not handle a message its protocol declares" }

let no_down_handler = { id = "E0092"; title = "actor that monitors without a `down` handler" }
let forall_type = { id = "E0093"; title = "`forall` over a type it cannot draw values of" }

let comptime_argument =
  { id = "E0094"; title = "`comptime` call with an argument that is not a constant" }

let comptime_failed = { id = "E0095"; title = "code that fails while compiling" }

let derive_fields =
  { id = "E0096"; title = "derive that reads the fields of a type that is not a record" }

let no_derive = { id = "E0097"; title = "derive of a protocol that nothing derives" }

let comptime_loop =
  { id = "E0098"; title = "`comptime for` outside a derive's loop over its fields" }

let optional_receiver = { id = "E0099"; title = "`var self` method called through `?.`" }
let written_builtin = { id = "E0100"; title = "`impl` of a protocol only the compiler writes" }

let actor_fn_escapes =
  { id = "E0101"; title = "actor's private function used other than by a call in the actor" }

let deciding_pun =
  { id = "E0102"; title = "label left to a variable's name where it chooses an overload" }

(* Evaluated code (M11, D0049, D0085). *)

let not_granted = { id = "E0103"; title = "capability not granted to evaluated code" }

let eval_result =
  { id = "E0104"; title = "evaluated code that does not end with the type asked for" }

let eval_function = { id = "E0105"; title = "a function asked of evaluated code" }

(* After the M11 review (D0088). *)

let return_outside = { id = "E0106"; title = "`return` outside a function or block" }

(* After the M11 review's usability suggestions. *)
let head_block = { id = "E0107"; title = "a trailing block in the head of `if`, `for` or `match`" }

(* The native backend (M13, D0094). *)
let not_compiled = { id = "E0108"; title = "something `mori build` cannot compile yet" }

(* C interop (M16, D0054). *)
let extern_abi = { id = "E0109"; title = "an ABI other than `\"C\"`" }
let extern_outside_unsafe = { id = "E0110"; title = "a C function called outside `unsafe`" }
let extern_value = { id = "E0111"; title = "a C function used as a value" }
let c_type = { id = "E0112"; title = "a type C cannot take" }
let run_c = { id = "E0113"; title = "C called from comptime code or `Mori.eval`" }
let misplaced_blocking = { id = "E0114"; title = "`blocking` on a function C does not supply" }
let c_symbol = { id = "E0115"; title = "a C symbol that is not a C identifier" }
let run_c_build = { id = "E0116"; title = "C functions `mori run` could not compile or load" }
let read_outside_unsafe = { id = "E0117"; title = "a read through a pointer outside `unsafe`" }
let overlapping_var = { id = "E0118"; title = "two `var` arguments that overlap" }
let var_param = { id = "E0119"; title = "a `var` parameter on a Mori function" }
let blocking_callback = { id = "E0120"; title = "a `blocking fn` that takes a function" }

(* Where a module program starts (D0027). *)
let main_signature = { id = "E0121"; title = "a `main` that a program cannot start at" }

(* A project's `mori.toml` (D0147). *)
let manifest_syntax = { id = "E0122"; title = "a mistake in how `mori.toml` is written" }
let manifest = { id = "E0123"; title = "a `mori.toml` that does not describe a package" }

(* Packages (D0149). *)
let missing_package =
  { id = "E0124"; title = "a package that is not installed as `mori.lock` says" }

let shadowed_package = { id = "E0125"; title = "a package and a folder with one name" }

let undeclared_use =
  { id = "E0126"; title = "C or `unsafe` code that `mori.toml` does not declare" }

(* Decoding opaque types (D0153). *)

let opaque_decoder = { id = "E0127"; title = "derived decoder for an opaque type" }

(* Limits on calls (D0152). *)

let misplaced_within = { id = "E0128"; title = "`within` on something nothing waits for" }
let bad_index = { id = "E0129"; title = "index that does not fit the value" }

(* Ending an actor (D0168). *)

let finish_outside = { id = "E0130"; title = "`finish` outside a handler's own body" }

(* Warnings. Their codes start with W and are numbered on their own. *)

let plain_string_braces = { id = "W0001"; title = "braces that look like interpolation" }
let unreachable_arm = { id = "W0002"; title = "`match` arm that never matches" }
let catch_all = { id = "W0003"; title = "catch-all arm over a variant type" }
let unused_result = { id = "W0004"; title = "`Result` that nothing uses" }

let comptime_interrupted =
  { id = "W0006"; title = "compile-time code that takes too long for an editor" }

let unused_value = { id = "W0007"; title = "statement that does nothing" }
let never_runs = { id = "W0008"; title = "statement that never runs" }

(* Holes are numbered apart from errors and warnings: a hole is a report, not a mistake. *)
let hole = { id = "H0001"; title = "typed hole" }

(** Codes that Mori no longer gives. Their numbers are never used again, and their pages say what
    changed. *)
let retired = [ "E0089"; "W0005" ]

let all =
  [
    unexpected_character;
    invalid_utf8;
    number_suffix;
    missing_hex_digits;
    unterminated_string;
    unknown_escape;
    unicode_escape;
    unterminated_interpolation;
    sigil_interpolation;
    single_quote;
    unterminated_triple;
    text_after_triple;
    triple_close_line;
    triple_indent;
    unterminated_regex;
    regex_flag;
    unexpected_token;
    unclosed_delimiter;
    expected_expression;
    expected_pattern;
    expected_type;
    statement_end;
    statement_in_module;
    chained_comparison;
    bare_range;
    bit_operator;
    angle_brackets;
    message_send;
    not_a_place;
    fat_arrow;
    variant_bar;
    type_alias;
    plain_string;
    else_newline;
    misplaced_pub;
    misplaced_member;
    spawn_label;
    misplaced_header;
    invalid_regex;
    capture_name;
    unknown_name;
    unknown_type;
    unknown_module;
    not_in_module;
    private_item;
    import_cycle;
    duplicate_definition;
    call_labels;
    ambiguous_call;
    unknown_field;
    opaque_constructor;
    built_in_outside_std;
    nested_it;
    self_outside_method;
    foreign_type;
    module_header;
    mismatched_types;
    type_arity;
    call_type;
    integer_range;
    not_var;
    captured_assignment;
    jump_outside_loop;
    pub_const_type;
    const_cycle;
    else_falls_through;
    missing_fields;
    record_type_unknown;
    try_operand;
    try_context;
    not_optional;
    pattern_arity;
    non_exhaustive;
    refutable;
    missing_impl;
    unknown_impl_type;
    impl_missing;
    impl_extra;
    impl_signature;
    orphan_impl;
    duplicate_impl;
    not_protocol;
    unknown_method;
    unknown_receiver;
    not_place;
    segment_kind;
    rest_not_last;
    sigil_rejected;
    not_a_message;
    unhandled_message;
    no_down_handler;
    forall_type;
    comptime_argument;
    comptime_failed;
    derive_fields;
    no_derive;
    comptime_loop;
    optional_receiver;
    written_builtin;
    actor_fn_escapes;
    deciding_pun;
    not_granted;
    eval_result;
    eval_function;
    return_outside;
    head_block;
    not_compiled;
    extern_abi;
    extern_outside_unsafe;
    extern_value;
    c_type;
    run_c;
    misplaced_blocking;
    c_symbol;
    run_c_build;
    read_outside_unsafe;
    overlapping_var;
    var_param;
    blocking_callback;
    main_signature;
    manifest_syntax;
    manifest;
    missing_package;
    shadowed_package;
    undeclared_use;
    opaque_decoder;
    misplaced_within;
    bad_index;
    finish_outside;
    plain_string_braces;
    unreachable_arm;
    catch_all;
    unused_result;
    comptime_interrupted;
    unused_value;
    never_runs;
    hole;
  ]
