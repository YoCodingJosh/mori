/**
 * Mori for tree-sitter, after docs/grammar.md, which stays the source of truth. The rules follow
 * its sections. `npm test` checks that both read every program in the repository the same way.
 *
 * Two of Mori's rules need more than a context-free grammar has:
 *
 * - A newline ends a statement, but not always (D0001). src/scanner.c makes a `_newline` where one
 *   does. The parser asks for it only where a statement may end, so inside parentheses a newline is
 *   only space.
 * - In the head of an `if`, `for` or `match`, a `{` opens the body (D0003). So the rules for
 *   operators and postfix forms are made twice, by `expressions`: once for a head, where nothing at
 *   the top level takes a trailing block or is a record or a block.
 */

/// <reference types="tree-sitter-cli/dsl" />

// From loosest to tightest (docs/grammar.md, Precedence). A `within`'s limit is a product, so the
// operators in one bind tighter than the `within` does, and that tighter than what is before it.
const PREC = {
  pipe: 1,
  or: 2,
  and: 3,
  comparison: 4,
  coalesce: 5,
  range: 6,
  sum: 7,
  product: 8,
  prefix: 9,
  within: 10,
  limit: 11,
  power: 12,
  postfix: 13,
};

const KEYWORDS = [
  "actor",
  "assert",
  "async",
  "break",
  "comptime",
  "const",
  "continue",
  "derive",
  "else",
  "extend",
  "extern",
  "false",
  "finish",
  "fn",
  "for",
  "forall",
  "if",
  "impl",
  "import",
  "in",
  "let",
  "match",
  "module",
  "on",
  "opaque",
  "panic",
  "protocol",
  "pub",
  "return",
  "self",
  "send",
  "spawn",
  "state",
  "test",
  "todo",
  "true",
  "try",
  "type",
  "unsafe",
  "var",
];

/** Any number of `rule`, with commas between and maybe one after the last. */
const list = (rule) => optional(list1(rule));
const list1 = (rule) => seq(rule, repeat(seq(",", rule)), optional(","));
const list2 = (rule) => seq(rule, repeat1(seq(",", rule)), optional(","));

/** `Name` or `module.Name`. */
const qualified = ($) => seq(optional(seq(field("module", $.identifier), ".")), field("name", $.type_identifier));

/**
 * The rules for operators and postfix forms, for a head or for anywhere else. A head's have names
 * of their own, which the tree does not show.
 */
function expressions(head) {
  const rule = (name) => (head ? `_head_${name}` : name);
  const node = ($, name) => (head ? alias($[rule(name)], $[name]) : $[name]);
  const all = head ? "_head_expression" : "_expression";
  const infix = (assoc, level, operator) => ($) =>
    assoc(level, seq(field("left", $[all]), field("operator", operator), field("right", $[all])));
  const operators = [
    infix(prec.left, PREC.pipe, "|>"),
    infix(prec.left, PREC.or, "||"),
    infix(prec.left, PREC.and, "&&"),
    infix(prec.left, PREC.comparison, choice("==", "!=", "<", "<=", ">", ">=", "=~")),
    infix(prec.right, PREC.coalesce, "??"),
    infix(prec.left, PREC.range, choice("..<", "..=")),
    infix(prec.left, PREC.sum, choice("+", "-")),
    infix(prec.left, PREC.product, choice("*", "/", "%")),
    infix(prec.right, PREC.power, "**"),
  ];
  // What may take a trailing block without `(...)` before it (D0004).
  const takesBlock = ($) =>
    choice($.identifier, node($, "index_expression"), node($, "field_expression"));

  return {
    [all]: ($) =>
      choice(
        $._primary,
        ...(head ? [] : [$.block, $.record_expression]),
        node($, "binary_expression"),
        node($, "unary_expression"),
        node($, "message_expression"),
        node($, "within_expression"),
        node($, "call_expression"),
        node($, "index_expression"),
        node($, "field_expression"),
        node($, "try_expression"),
      ),

    [rule("binary_expression")]: ($) => choice(...operators.map((operator) => operator($))),

    [rule("unary_expression")]: ($) =>
      prec(PREC.prefix, seq(field("operator", choice("-", "!")), field("operand", $[all]))),

    [rule("message_expression")]: ($) =>
      prec(PREC.prefix, seq(field("operator", choice("send", "try", "async")), field("message", $[all]))),

    [rule("within_expression")]: ($) =>
      prec(
        PREC.within,
        seq(field("call", node($, "call_expression")), "within", field("limit", $[head ? "_head_limit" : "_limit"])),
      ),

    // A product, whose operators would otherwise be read as following the `within` (D0152).
    [head ? "_head_limit" : "_limit"]: ($) =>
      choice(prec(PREC.limit, $[all]), alias($[rule("limit_product")], $.binary_expression)),
    [rule("limit_product")]: ($) =>
      prec.left(
        PREC.limit,
        seq(
          field("left", $[head ? "_head_limit" : "_limit"]),
          field("operator", choice("*", "/", "%")),
          field("right", $[all]),
        ),
      ),

    [rule("call_expression")]: ($) =>
      prec(
        PREC.postfix,
        head
          ? seq(field("function", $[all]), field("arguments", $.arguments))
          : choice(
              seq(
                field("function", $[all]),
                field("arguments", $.arguments),
                optional(field("trailing", $.block)),
              ),
              seq(field("function", takesBlock($)), field("trailing", $.block)),
            ),
      ),

    [rule("index_expression")]: ($) =>
      prec(PREC.postfix, seq(field("target", $[all]), "[", list($._argument), "]")),

    [rule("field_expression")]: ($) =>
      prec(
        PREC.postfix,
        seq(field("target", $[all]), field("operator", choice(".", "?.")), field("field", $.identifier)),
      ),

    [rule("try_expression")]: ($) => prec(PREC.postfix, seq(field("value", $[all]), "?")),
  };
}

module.exports = grammar({
  name: "mori",

  word: ($) => $.identifier,
  extras: ($) => [/\s/, $.comment, $.doc_comment],
  externals: ($) => [$._newline],
  supertypes: ($) => [$._expression, $._pattern, $._type],
  reserved: { global: () => [...KEYWORDS, "_"] },

  // `{ (a, b) -> a }` has parameters and `{ (a, b) }` a tuple, which only the arrow tells apart, and
  // `json.parse` is a field where `json.Null` is a constructor.
  conflicts: ($) => [
    [$._primary, $.constructor],
    [$._primary, $.constructor, $.constructor_pattern],
    [$.constructor, $.constructor_pattern],
    [$._primary, $._pattern],
    [$._primary, $.segment_pattern],
    [$._literal, $.segment_pattern],
    [$._literal, $.negative],
    [$.binary, $.binary_pattern],
  ],

  rules: {
    // Section 3: files.

    source_file: ($) =>
      seq(
        optional($.shebang),
        optional($.module_header),
        repeat(choice($.import, $._item, seq($._statement, $._newline))),
        optional($._statement),
      ),

    shebang: () => token(prec(1, /#![^\n]*/)),
    module_header: ($) => seq("module", field("name", $.type_identifier)),
    import: ($) =>
      seq(
        "import",
        field("path", $.module_path),
        optional(seq(".", choice($._import_name, seq("{", list($._import_name), "}")))),
      ),
    module_path: ($) => prec.right(seq($.identifier, repeat(seq("/", $.identifier)))),
    _import_name: ($) => choice($.identifier, $.type_identifier),

    // Section 4: items.

    _item: ($) =>
      choice(
        $.function_item,
        $.type_item,
        $.protocol_item,
        $.impl_item,
        $.derive_item,
        $.extend_item,
        $.actor_item,
        $.test_item,
        $.const_item,
        $.extern_item,
      ),

    // Only the standard library has functions, types and constants with nothing after the
    // signature, which the runtime provides (D0057).
    function_item: ($) =>
      prec.right(seq(
        optional("pub"),
        optional("comptime"),
        "fn",
        choice(
          field("name", $.identifier),
          seq(field("owner", $.type_identifier), ".", field("name", $.identifier)),
          field("name", $.sigil_name),
        ),
        $._signature,
        optional(field("body", $.body)),
      )),
    _signature: ($) =>
      seq(
        optional(field("type_parameters", $.type_parameters)),
        field("parameters", $.parameters),
        optional(seq("->", field("result", $._type))),
      ),
    parameters: ($) => seq("(", list(choice($.self_parameter, $.parameter)), ")"),
    self_parameter: () => seq(optional("var"), "self"),
    parameter: ($) =>
      seq(
        optional("var"),
        optional(field("label", choice($.label, "_"))),
        field("name", $.identifier),
        ":",
        field("type", $._type),
      ),
    label: ($) => choice($.identifier, ...KEYWORDS.filter((k) => k !== "let" && k !== "var")),
    type_parameters: ($) => seq("[", list($.type_parameter), "]"),
    type_parameter: ($) =>
      seq(
        field("name", $.type_identifier),
        optional(seq(":", $.type_identifier, repeat(seq("+", $.type_identifier)))),
      ),

    type_item: ($) =>
      prec.right(seq(
        optional("pub"),
        optional("opaque"),
        "type",
        field("name", $.type_identifier),
        optional(field("type_parameters", $.type_parameters)),
        optional(seq("=", field("body", choice($.variants, $.record_type, $._type)), optional($.derives))),
      )),
    variants: ($) => repeat1($.variant),
    variant: ($) =>
      prec.right(
        seq("|", field("name", $.type_identifier), optional(seq("(", list($.variant_field), ")"))),
      ),
    variant_field: ($) => seq(optional(seq(field("label", $.label), ":")), field("type", $._type)),
    record_type: ($) => seq("{", list($.record_field), "}"),
    record_field: ($) => seq(field("name", $.identifier), ":", field("type", $._type)),
    derives: ($) => seq("derive", "(", list($.type_identifier), ")"),

    protocol_item: ($) =>
      seq(
        optional("pub"),
        "protocol",
        field("name", $.type_identifier),
        optional(field("type_parameters", $.type_parameters)),
        field("body", $.members),
      ),
    impl_item: ($) =>
      seq(optional("pub"), "impl", field("protocol", $._type), "for", field("type", $._type), field("body", $.members)),
    derive_item: ($) =>
      seq(
        optional("pub"),
        "derive",
        field("protocol", $.type_identifier),
        "for",
        field("type", $.type_identifier),
        field("body", $.members),
      ),
    extend_item: ($) => seq(optional("pub"), "extend", field("type", $._type), field("body", $.members)),
    actor_item: ($) =>
      seq(
        optional("pub"),
        "actor",
        field("name", $.type_identifier),
        optional(field("parameters", $.parameters)),
        optional(seq(":", $.named_type, repeat(seq(",", $.named_type)))),
        field("body", $.members),
      ),
    test_item: ($) => seq("test", field("name", $.string), field("body", $.body)),
    const_item: ($) =>
      seq(
        optional("pub"),
        "const",
        optional(seq(field("owner", $.type_identifier), ".")),
        field("name", $.identifier),
        choice(
          seq(optional(seq(":", field("type", $._type))), "=", field("value", $._expression)),
          seq(":", field("type", $._type)),
        ),
        $._newline,
      ),
    extern_item: ($) =>
      seq(
        optional("pub"),
        "extern",
        field("abi", $.string),
        optional(seq("from", field("library", $.string))),
        field("body", $.members),
      ),

    // Every kind of member is read in every kind of item; the compiler says which belong.
    members: ($) =>
      seq("{", repeat(choice($.function, $.handler, $.state, $.type_item)), "}"),
    function: ($) =>
      seq(
        optional("pub"),
        optional("blocking"),
        "fn",
        field("name", $.identifier),
        $._signature,
        optional(choice(field("body", $.body), seq("=", field("symbol", $.string)))),
      ),
    handler: ($) => seq("on", field("name", $.identifier), $._signature, optional(field("body", $.body))),
    state: ($) =>
      seq(
        "state",
        field("name", $.identifier),
        ":",
        field("type", $._type),
        "=",
        field("value", $._expression),
        $._newline,
      ),

    // Section 5: statements.

    body: ($) => prec(1, seq("{", optional($._statements), "}")),
    _statements: ($) =>
      choice(seq(repeat1(seq($._statement, $._newline)), optional($._statement)), $._statement),
    _statement: ($) =>
      choice(
        $.let_statement,
        $.var_statement,
        $.assignment,
        $.for_statement,
        $.jump_statement,
        $.assert_statement,
        $.forall_statement,
        $._expression,
      ),

    let_statement: ($) =>
      seq("let", $._binding, optional(seq("else", field("else", $.body)))),
    var_statement: ($) => seq("var", $._binding),
    _binding: ($) =>
      seq(
        field("pattern", $._pattern),
        optional(seq(":", field("type", $._type))),
        "=",
        field("value", $._expression),
      ),
    assignment: ($) =>
      seq(
        field("place", choice($.identifier, $.self, $.index_expression, $.field_expression)),
        field("operator", choice("=", "+=", "-=", "*=", "/=")),
        field("value", $._expression),
      ),
    for_statement: ($) =>
      seq(
        optional("comptime"),
        "for",
        field("pattern", $._pattern),
        "in",
        field("values", $._head_expression),
        field("body", $.body),
      ),
    assert_statement: ($) => seq("assert", $._expression),
    forall_statement: ($) =>
      seq("forall", $.forall_binding, repeat(seq(",", $.forall_binding)), field("body", $.body)),
    forall_binding: ($) =>
      seq(
        field("name", $.identifier),
        choice(seq(":", field("type", $._type)), seq("in", field("values", $._head_expression))),
      ),
    jump_statement: ($) => seq($._jump, optional(seq("if", field("guard", $._expression)))),
    _jump: ($) => choice($.return, $.finish, $.break, $.continue, $.panic),
    // `return if done` has a guard, and no value, and so does `finish if done`.
    return: ($) => choice(prec(1, "return"), seq("return", field("value", $._expression))),
    finish: ($) => choice(prec(1, "finish"), seq("finish", field("value", $._expression))),
    break: () => "break",
    continue: () => "continue",
    panic: ($) => seq("panic", "(", field("message", $._expression), ")"),

    // Section 6: expressions.

    ...expressions(false),
    ...expressions(true),

    _primary: ($) =>
      choice(
        $._literal,
        $.string,
        $.triple_string,
        $.identifier,
        $.constructor,
        $.self,
        $.todo,
        $.unit,
        $.parenthesized_expression,
        $.tuple,
        $.list,
        $.map,
        $.if_expression,
        $.match_expression,
        $.binary,
        $.spawn_expression,
        $.unsafe_expression,
      ),
    self: () => "self",
    todo: () => "todo",
    constructor: ($) => qualified($),

    arguments: ($) => seq("(", list($._argument), ")"),
    _argument: ($) => choice($.labeled_argument, $._expression),
    labeled_argument: ($) => seq(field("label", $.label), ":", field("value", $._expression)),

    unit: () => seq("(", ")"),
    parenthesized_expression: ($) => seq("(", $._expression, ")"),
    tuple: ($) => seq("(", list2($._expression), ")"),
    list: ($) => seq("[", list($._expression), "]"),
    map: ($) => seq("%{", list($.map_entry), "}"),
    map_entry: ($) => seq(field("key", $._expression), "=>", field("value", $._expression)),
    record_expression: ($) =>
      choice(
        seq(field("type", $.constructor), "{", list($.field_value), "}"),
        seq("{", "..", field("base", $._expression), repeat(seq(",", $.field_value)), optional(","), "}"),
        seq("{", alias($._field_with_value, $.field_value), repeat(seq(",", $.field_value)), optional(","), "}"),
      ),
    field_value: ($) => seq(field("name", $.identifier), optional(seq(":", field("value", $._expression)))),
    _field_with_value: ($) => seq(field("name", $.identifier), ":", field("value", $._expression)),
    binary: ($) => seq("<<", list($.segment), ">>"),
    segment: ($) => seq(field("value", $._expression), optional(seq(":", field("kind", $.identifier)))),
    spawn_expression: ($) => seq("spawn", field("actor", $.constructor), field("arguments", $.arguments)),
    unsafe_expression: ($) => seq("unsafe", field("body", $.body)),

    block: ($) =>
      seq(
        "{",
        optional(seq(field("parameters", $.block_parameters), "->")),
        optional($._statements),
        "}",
      ),
    block_parameters: ($) => seq($._pattern, repeat(seq(",", $._pattern))),

    if_expression: ($) =>
      prec.right(
        seq(
          "if",
          field("condition", choice($._head_expression, $.let_condition)),
          field("then", $.body),
          optional(seq("else", field("else", choice($.body, $.if_expression)))),
        ),
      ),
    let_condition: ($) => seq("let", field("pattern", $._pattern), "=", field("value", $._head_expression)),
    match_expression: ($) =>
      seq("match", field("value", $._head_expression), "{", repeat(seq($.arm, $._newline)), optional($.arm), "}"),
    arm: ($) =>
      seq(field("pattern", $._pattern), "->", field("result", choice($.body, $._jump, $._expression))),

    // Section 7: patterns.

    _pattern: ($) =>
      choice(
        $.wildcard,
        $.identifier,
        $._literal,
        $.string,
        $.negative,
        $.constructor_pattern,
        $.tuple_pattern,
        $.binary_pattern,
      ),
    wildcard: () => "_",
    negative: ($) => seq("-", choice($.integer, $.float)),
    constructor_pattern: ($) => seq(qualified($), optional(seq("(", list($._pattern), ")"))),
    tuple_pattern: ($) => seq("(", list2($._pattern), ")"),
    binary_pattern: ($) => seq("<<", list($.segment_pattern), ">>"),
    segment_pattern: ($) =>
      seq(
        field("value", choice($.integer, $.negative, $.identifier, $.wildcard)),
        optional(
          seq(":", field("kind", $.identifier), optional(seq("(", field("size", choice($.integer, $.identifier)), ")"))),
        ),
      ),

    // Section 8: types.

    _type: ($) => choice($.named_type, $.option_type, $.unit_type, $.tuple_type, $.function_type),
    named_type: ($) => prec.right(seq(qualified($), optional(seq("[", list($._type), "]")))),
    option_type: ($) => prec(1, seq($._type, "?")),
    unit_type: () => seq("(", ")"),
    tuple_type: ($) => seq("(", list2($._type), ")"),
    function_type: ($) => seq("(", list($._type), ")", "->", field("result", $._type)),

    // Section 1: tokens.

    comment: () => token(/\/\/([^\/\n][^\n]*)?/),
    doc_comment: () => token(/\/\/\/[^\n]*/),
    identifier: () => /[a-z_][A-Za-z0-9_]*/,
    type_identifier: () => /[A-Z][A-Za-z0-9_]*/,

    _literal: ($) =>
      choice($.integer, $.float, $.decimal, $.duration, $.true, $.false, $.raw_string, $.sigil, $.regex),
    true: () => "true",
    false: () => "false",
    integer: () => token(choice(/[0-9][0-9_]*/, /0x[0-9a-fA-F][0-9a-fA-F_]*/)),
    float: () =>
      token(choice(/[0-9][0-9_]*\.[0-9][0-9_]*([eE][+-]?[0-9][0-9_]*)?/, /[0-9][0-9_]*[eE][+-]?[0-9][0-9_]*/)),
    decimal: () => token(/[0-9][0-9_]*(\.[0-9][0-9_]*)?d/),
    duration: () => token(/[0-9][0-9_]*(ns|us|ms|s|m|h)/),

    // The text of a string outranks a comment, so that `"http://"` holds none.
    string: ($) =>
      seq(
        '"',
        repeat(
          choice(
            alias(token.immediate(prec(1, /[^"\\#\n]+|#/)), $.string_content),
            $.escape,
            $.interpolation,
          ),
        ),
        token.immediate('"'),
      ),
    // Its indentation is part of its text here, since only the compiler removes it (D0055).
    triple_string: ($) =>
      seq(
        '"""',
        repeat(
          choice(
            alias(token.immediate(prec(1, /[^"\\#]+|#|"|""/)), $.string_content),
            $.escape,
            $.interpolation,
          ),
        ),
        token.immediate(prec(1, '"""')),
      ),
    escape: () => token.immediate(prec(1, /\\(["\\ntr0#]|u\{[0-9a-fA-F]+\})/)),
    interpolation: ($) => seq(token.immediate(prec(2, "#{")), $._expression, "}"),
    raw_string: () => token(/r"[^"\n]*"/),
    sigil_name: () => /~[a-z_][A-Za-z0-9_]*/,
    sigil: ($) =>
      seq(
        field("name", $.sigil_name),
        token.immediate('"'),
        repeat(choice(alias(token.immediate(prec(1, /[^"\\\n]+/)), $.string_content), $.escape)),
        token.immediate('"'),
      ),
    // Where an operand may start, `/` is never a division, so the parser knows which to ask for
    // (D0002).
    regex: ($) =>
      seq(
        "/",
        field("pattern", $.regex_pattern),
        token.immediate("/"),
        optional(field("flags", $.regex_flags)),
      ),
    regex_pattern: () => token.immediate(prec(1, /([^\/\\\n]|\\[^\n])+/)),
    regex_flags: () => token.immediate(/[a-z]+/),
  },
});
