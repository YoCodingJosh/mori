// The end of a statement (D0001): a newline, unless the line after it starts with `.`, `?.`, `??`
// or `|>`, which continue the statement. The parser asks for one only where a statement may end.

#include "tree_sitter/parser.h"

enum { NEWLINE };

void *tree_sitter_mori_external_scanner_create(void) { return NULL; }
void tree_sitter_mori_external_scanner_destroy(void *payload) {}
unsigned tree_sitter_mori_external_scanner_serialize(void *payload, char *buffer) { return 0; }
void tree_sitter_mori_external_scanner_deserialize(void *payload, const char *buffer, unsigned length) {}

static bool blank(int32_t c) { return c == ' ' || c == '\t' || c == '\r'; }

// Whether the lexer is at a token that continues the statement above it.
static bool continues(TSLexer *lexer) {
  int32_t first = lexer->lookahead;
  if (first != '.' && first != '?' && first != '|') return false;
  lexer->advance(lexer, false);
  int32_t second = lexer->lookahead;
  switch (first) {
    case '.': return second != '.';
    case '?': return second == '.' || second == '?';
    default: return second == '>';
  }
}

bool tree_sitter_mori_external_scanner_scan(void *payload, TSLexer *lexer, const bool *valid_symbols) {
  if (!valid_symbols[NEWLINE]) return false;
  while (blank(lexer->lookahead)) lexer->advance(lexer, true);

  // The token is the newline itself. With a comment before it, it is empty and comes before the
  // comment, which the tree must still show.
  lexer->mark_end(lexer);
  bool newline = false, comment = false;
  for (;;) {
    if (lexer->lookahead == '\n') {
      lexer->advance(lexer, false);
      if (!newline && !comment) lexer->mark_end(lexer);
      newline = true;
    } else if (blank(lexer->lookahead)) {
      lexer->advance(lexer, false);
    } else if (lexer->lookahead == '/') {
      // Two make a comment. A line cannot continue with one, which would start a regex.
      lexer->advance(lexer, false);
      if (lexer->lookahead != '/') break;
      comment = true;
      while (lexer->lookahead != '\n' && !lexer->eof(lexer)) lexer->advance(lexer, false);
    } else {
      if (newline && continues(lexer)) return false;
      break;
    }
  }
  lexer->result_symbol = NEWLINE;
  // The last line may have no newline.
  return newline || lexer->eof(lexer);
}
