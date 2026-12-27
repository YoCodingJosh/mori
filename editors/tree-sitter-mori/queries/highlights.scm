; The names are the ones Neovim, Helix and tree-sitter's own highlighter share. Where two patterns
; match, the later one wins.

; Names

(identifier) @variable
(type_identifier) @type
(module_path (identifier) @module)
(module_header name: (type_identifier) @module)
(import (identifier) @variable)
(_ module: (identifier) @module)
(self) @variable.builtin
(self_parameter "self" @variable.builtin)

; `it` is a block's parameter when it names none (D0009).
((identifier) @variable.parameter.builtin
  (#eq? @variable.parameter.builtin "it"))

((type_identifier) @type.builtin
  (#any-of? @type.builtin
    "BigInt" "Bool" "Bytes" "Decimal" "Duration" "Float" "Instant" "Int" "Int8" "Int16" "Int32"
    "Int64" "List" "Map" "Match" "Option" "Range" "Regex" "Result" "Self" "String" "UInt8" "UInt16"
    "UInt32" "UInt64"))

(constructor name: (type_identifier) @constructor)
(constructor_pattern name: (type_identifier) @constructor)
(record_expression type: (constructor name: (type_identifier) @type))
(spawn_expression actor: (constructor name: (type_identifier) @type))
(variant name: (type_identifier) @constructor)

; `Email.parse(text)` is called on a type, and `List[Int]` is one.
(field_expression target: (constructor name: (type_identifier) @type))
(index_expression target: (constructor name: (type_identifier) @type))

(field_expression field: (identifier) @variable.member)
(field_value name: (identifier) @variable.member)
(record_field name: (identifier) @variable.member)
(state name: (identifier) @variable.member)
(segment kind: (identifier) @type.builtin)
(segment_pattern kind: (identifier) @type.builtin)

(parameter name: (identifier) @variable.parameter)
(block_parameters (identifier) @variable.parameter)
(const_item name: (identifier) @constant)

(label) @label
(label (identifier) @label)
(parameter label: "_" @label)

; Functions

(function_item name: (identifier) @function)
(function name: (identifier) @function.method)
(handler name: (identifier) @function.method)
(call_expression function: (identifier) @function.call)
(call_expression function: (field_expression field: (identifier) @function.method.call))
(sigil_name) @function.macro

((call_expression function: (identifier) @function.builtin)
  (#any-of? @function.builtin "print"))

; Keywords

[
  "actor"
  "const"
  "derive"
  "extend"
  "extern"
  "forall"
  "impl"
  "let"
  "module"
  "protocol"
  "state"
  "test"
  "type"
  "var"
] @keyword

[
  "fn"
  "on"
] @keyword.function

[
  "assert"
  "spawn"
  "unsafe"
  "from"
  "blocking"
  "within"
] @keyword

[
  "async"
  "send"
  "try"
] @keyword.coroutine

[
  "comptime"
  "opaque"
  "pub"
] @keyword.modifier

[
  "else"
  "if"
  "match"
] @keyword.conditional

[
  "for"
  "in"
  (break)
  (continue)
] @keyword.repeat

(return "return" @keyword.return)
(finish "finish" @keyword.return)
(panic "panic" @keyword.exception)
(todo) @keyword.exception
"import" @keyword.import

; `impl P for T` repeats nothing.
(impl_item "for" @keyword)
(derive_item "for" @keyword)

; A label may be a keyword (D0056), and is still a label.
(label
  [
    "actor" "assert" "async" "break" "comptime" "const" "continue" "derive" "else" "extend"
    "extern" "false" "finish" "fn" "for" "forall" "if" "impl" "import" "in" "match" "module" "on" "opaque"
    "panic" "protocol" "pub" "return" "self" "send" "spawn" "state" "test" "todo" "true" "try"
    "type" "unsafe"
  ] @label)

; Literals

[
  (true)
  (false)
] @boolean

(integer) @number
(decimal) @number
(duration) @number
(float) @number.float

[
  (string)
  (triple_string)
  (raw_string)
] @string

(sigil "\"" @string)
(sigil (string_content) @string)
(regex) @string.regexp
(regex_flags) @string.special
(escape) @string.escape

; An interpolation is code, not text.
(interpolation) @none
(interpolation
  "#{" @punctuation.special
  "}" @punctuation.special)

(comment) @comment
(doc_comment) @comment.documentation
(shebang) @keyword.directive

; Punctuation

[
  "|>" "||" "&&" "==" "!=" "<" "<=" ">" ">=" "=~" "??" "..<" "..=" "+" "-" "*" "**" "%" "!" "="
  "+=" "-=" "*=" "/=" ".."
] @operator

(binary_expression "/" @operator)
(try_expression "?" @operator)
(option_type "?" @operator)

[
  "->"
  "=>"
  ","
  ":"
  "."
  "?."
  "|"
] @punctuation.delimiter

[
  "("
  ")"
  "["
  "]"
  "{"
  "}"
  "%{"
  "<<"
  ">>"
] @punctuation.bracket

; Again, since a brace is a bracket anywhere else.
(interpolation
  "#{" @punctuation.special
  "}" @punctuation.special)

(wildcard) @variable.builtin
