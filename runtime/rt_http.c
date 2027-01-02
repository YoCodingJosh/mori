/* Copyright 2026 Josh Kennedy
   SPDX-License-Identifier: Apache-2.0 */

/* std/http (D0050, D0092), as the interpreter's Http_wire, Sockets and Prims_http have it:
   HTTP/1.1 without TLS, one request per connection, over the sockets of rt_poll.c.

   A server listens on the loopback address. A job of its own accepts connections, and each
   connection gets a job of its own, which reads one request, calls the handler with it, sends
   the answer and closes the connection. A handler that crashes ends only its request's job:
   the crash is reported as an actor's is, after `crash handling GET /path: `, and the client
   gets 500. Each job holds a copy of the handler in its own heap.

   A client is the `Net` it was made from. Its request runs in the caller's process, which
   parks while others run, and fails with `NotAllowed` before anything is sent to a host the
   `Net` does not reach. A timeout covers the whole exchange, from looking up the host to the
   last byte of the answer. Looking a host up parks only its process: the lookup runs on the
   blocking pool (D0113). */

#define _GNU_SOURCE /* vasprintf */
#include "prims.h"
#include "rt_internal.h"
#include "rt_json.h"

#include <arpa/inet.h>
#include <errno.h>
#include <netdb.h>
#include <netinet/in.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/resource.h>
#include <sys/socket.h>
#include <unistd.h>

#ifndef MSG_NOSIGNAL
#define MSG_NOSIGNAL 0 /* rt_poll.c ignores SIGPIPE */
#endif

/* {1 Text} */

static mv str(const char *s) { return mori_string_new(s, strlen(s)); }

static void add(mori_buffer *b, const char *s) { mori_buffer_add(b, s, strlen(s)); }

static void addf(mori_buffer *b, const char *fmt, ...) {
  char *text;
  va_list args;
  va_start(args, fmt);
  int len = vasprintf(&text, fmt, args);
  va_end(args);
  if (len < 0) mori_crash(NULL, "out of memory");
  mori_buffer_add(b, text, (size_t)len);
  free(text);
}

/* Text made from a format, from malloc. */
static char *format(const char *fmt, ...) {
  char *text;
  va_list args;
  va_start(args, fmt);
  int len = vasprintf(&text, fmt, args);
  va_end(args);
  if (len < 0) mori_crash(NULL, "out of memory");
  return text;
}

static bool prefix_ci(const char *s, size_t n, const char *prefix) {
  size_t k = strlen(prefix);
  return n >= k && strncasecmp(s, prefix, k) == 0;
}

static bool all_digits(const char *s, size_t n) {
  if (n == 0) return false;
  for (size_t i = 0; i < n; i++)
    if (s[i] < '0' || s[i] > '9') return false;
  return true;
}

static int64_t digits_value(const char *s, size_t n) {
  int64_t v = 0;
  for (size_t i = 0; i < n; i++) v = 10 * v + (s[i] - '0');
  return v;
}

/* {1 The wire} */

/* The standard reason phrase for a status code (RFC 9110), if it has one. */
static const char *phrase(int64_t code) {
  switch (code) {
  case 100: return "Continue";
  case 101: return "Switching Protocols";
  case 200: return "OK";
  case 201: return "Created";
  case 202: return "Accepted";
  case 204: return "No Content";
  case 301: return "Moved Permanently";
  case 302: return "Found";
  case 303: return "See Other";
  case 304: return "Not Modified";
  case 307: return "Temporary Redirect";
  case 308: return "Permanent Redirect";
  case 400: return "Bad Request";
  case 401: return "Unauthorized";
  case 403: return "Forbidden";
  case 404: return "Not Found";
  case 405: return "Method Not Allowed";
  case 408: return "Request Timeout";
  case 409: return "Conflict";
  case 410: return "Gone";
  case 411: return "Length Required";
  case 413: return "Content Too Large";
  case 415: return "Unsupported Media Type";
  case 422: return "Unprocessable Content";
  case 429: return "Too Many Requests";
  case 431: return "Request Header Fields Too Large";
  case 500: return "Internal Server Error";
  case 501: return "Not Implemented";
  case 502: return "Bad Gateway";
  case 503: return "Service Unavailable";
  case 504: return "Gateway Timeout";
  case 505: return "HTTP Version Not Supported";
  default: return NULL;
  }
}

static bool valid_status(int64_t code) { return code >= 100 && code <= 599; }

/* {2 Text that keeps to its line}

   A message's head is lines, so text from a program that held a line break could end its line
   and begin another. It is refused before it is sent (D0162). */

static bool control(char c) { return (unsigned char)c < ' ' || c == 127; }

/* Whether a request line can carry `url`: it has no space and no control character. */
static bool valid_url(const char *url, size_t n) {
  for (size_t i = 0; i < n; i++)
    if (url[i] == ' ' || control(url[i])) return false;
  return true;
}

/* Whether a header can be called `name`: an HTTP token, of RFC 9110's tchars. */
static bool valid_name(const char *name, size_t n) {
  for (size_t i = 0; i < n; i++) {
    char c = name[i];
    bool alphanumeric = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9');
    if (!alphanumeric && (c == '\0' || strchr("!#$%&'*+-.^_`|~", c) == NULL)) return false;
  }
  return n > 0;
}

/* Whether a header can have `value`: a tab is the only control character it may hold. */
static bool valid_value(const char *value, size_t n) {
  for (size_t i = 0; i < n; i++)
    if (control(value[i]) && value[i] != '\t') return false;
  return true;
}

/* How long a message's head may be, and a request's body, before a server refuses it. */
#define MAX_HEAD 65536
#define MAX_BODY (16 * 1024 * 1024)

typedef struct {
  const char *name, *value;
  size_t name_len, value_len;
} field;

/* A message's head: its first line, the request line or the status line, and its headers in
   order, names as sent and values trimmed. They point into the text read. */
typedef struct {
  const char *first;
  size_t first_len;
  field *fields;
  size_t n, room;
  size_t body_start;
} head;

enum { HEAD_MORE, HEAD_DONE, HEAD_TOO_LARGE, HEAD_MALFORMED };

/* Where the blank line that ends a head finishes, after its CRLF or bare LF, or 0. */
static size_t head_end(const char *t, size_t n) {
  for (size_t i = 0; i < n; i++)
    if (t[i] == '\n') {
      if (i + 1 < n && t[i + 1] == '\n') return i + 2;
      if (i + 2 < n && t[i + 1] == '\r' && t[i + 2] == '\n') return i + 3;
    }
  return 0;
}

static bool blank(char c) { return c == ' ' || c == '\t'; }

/* The spaces and tabs around a value are not part of it. */
static void add_field(head *h, field f) {
  while (f.value_len > 0 && blank(f.value[0])) f.value++, f.value_len--;
  while (f.value_len > 0 && blank(f.value[f.value_len - 1])) f.value_len--;
  if (h->n == h->room) {
    h->room = h->room ? 2 * h->room : 16;
    h->fields = realloc(h->fields, h->room * sizeof *h->fields);
    if (h->fields == NULL) mori_crash(NULL, "out of memory");
  }
  h->fields[h->n++] = f;
}

/* The head at the start of `t`, once all of it has arrived. A HEAD_DONE head's fields are the
   caller's to free. */
static int read_head(const char *t, size_t n, head *h) {
  *h = (head){0};
  size_t end = head_end(t, n);
  if (end == 0) return n > MAX_HEAD ? HEAD_TOO_LARGE : HEAD_MORE;
  h->body_start = end;
  for (size_t i = 0; i < end;) {
    size_t j = i;
    while (j < end && t[j] != '\n') j++;
    size_t len = j - i;
    if (len > 0 && t[i + len - 1] == '\r') len--;
    if (len > 0) {
      if (h->first == NULL) {
        h->first = t + i;
        h->first_len = len;
      } else {
        const char *colon = memchr(t + i, ':', len);
        if (colon == NULL || colon == t + i) {
          free(h->fields);
          return HEAD_MALFORMED;
        }
        size_t name_len = (size_t)(colon - (t + i));
        add_field(h, (field){t + i, colon + 1, name_len, len - name_len - 1});
      }
    }
    i = j + 1;
  }
  if (h->first == NULL) return HEAD_MALFORMED;
  return HEAD_DONE;
}

/* The first header called `name`, in any case. */
static const field *header(const head *h, const char *name) {
  size_t k = strlen(name);
  for (size_t i = 0; i < h->n; i++)
    if (h->fields[i].name_len == k && strncasecmp(h->fields[i].name, name, k) == 0)
      return &h->fields[i];
  return NULL;
}

/* The body's length as Content-Length gives it: -1 without one, -2 when it is malformed. One that is
   repeated counts once, and two that differ are malformed, since what reads the message next could
   go by the other. */
static int64_t content_length(const head *h) {
  const field *f = header(h, "content-length");
  if (f == NULL) return -1;
  for (const field *g = f + 1; g < h->fields + h->n; g++)
    if (g->name_len == f->name_len && strncasecmp(g->name, f->name, f->name_len) == 0 &&
        (g->value_len != f->value_len || memcmp(g->value, f->value, f->value_len) != 0))
      return -2;
  if (!all_digits(f->value, f->value_len) || f->value_len > 15) return -2;
  return digits_value(f->value, f->value_len);
}

/* Whether each header has a name and a value that HTTP allows. */
static bool valid_fields(const head *h) {
  for (size_t i = 0; i < h->n; i++) {
    const field *f = &h->fields[i];
    if (!valid_name(f->name, f->name_len) || !valid_value(f->value, f->value_len)) return false;
  }
  return true;
}

typedef struct {
  const char *meth, *path, *body;
  size_t meth_len, path_len, body_len;
  head h; /* its fields are the caller's to free */
} request;

/* What a server makes of the text read so far: 0 while more must arrive, 1 with the whole
   request in `r`, or the status to refuse it with. */
static int read_request(const char *t, size_t n, request *r) {
  head h;
  switch (read_head(t, n, &h)) {
  case HEAD_MORE: return 0;
  case HEAD_TOO_LARGE: return 431;
  case HEAD_MALFORMED: return 400;
  }
  int verdict = 400;
  const char *sp1 = memchr(h.first, ' ', h.first_len);
  const char *sp2 = sp1 ? memchr(sp1 + 1, ' ', h.first_len - (size_t)(sp1 + 1 - h.first)) : NULL;
  const char *version = sp2 ? sp2 + 1 : NULL;
  size_t version_len = version ? h.first_len - (size_t)(version - h.first) : 0;
  if (sp2 == NULL || sp2 == sp1 + 1 || memchr(version, ' ', version_len) ||
      !prefix_ci(version, version_len, "http/1."))
    goto done;
  size_t meth_len = (size_t)(sp1 - h.first), path_len = (size_t)(sp2 - sp1 - 1);
  if (!valid_name(h.first, meth_len) || !valid_url(sp1 + 1, path_len) ||
      !mori_valid_utf8(sp1 + 1, path_len) || !valid_fields(&h))
    goto done;
  if (header(&h, "transfer-encoding") != NULL) {
    verdict = 501;
    goto done;
  }
  int64_t length = content_length(&h);
  if (length == -2) goto done;
  if (length > MAX_BODY) {
    verdict = 413;
    goto done;
  }
  if (length < 0) length = 0;
  if (n - h.body_start < (size_t)length) {
    verdict = 0;
    goto done;
  }
  *r = (request){h.first, sp1 + 1, t + h.body_start, meth_len, path_len, (size_t)length, h};
  return 1;
done:
  free(h.fields);
  return verdict;
}

/* The code of a status line, `HTTP/1.1 404 Not Found`, or -1. */
static int64_t status_code(const char *line, size_t n) {
  const char *sp = memchr(line, ' ', n);
  if (sp == NULL || !prefix_ci(line, (size_t)(sp - line), "http/1.")) return -1;
  const char *code = sp + 1, *end = memchr(code, ' ', n - (size_t)(code - line));
  size_t len = end ? (size_t)(end - code) : n - (size_t)(code - line);
  if (!all_digits(code, len) || len > 15) return -1;
  int64_t v = digits_value(code, len);
  return v >= 100 && v <= 999 ? v : -1;
}

typedef struct {
  int64_t code;
  head h;
  const char *body;
  size_t body_len;
} response;

/* What a client makes of the text read so far, once `ended` says whether the server has
   closed the connection: 0 while more must arrive, 1 with the whole response in `r`, whose
   fields are the caller's to free, or -1 with why it is not HTTP. */
static int read_response(const char *t, size_t n, bool ended, response *r, const char **why) {
  static const char malformed[] = "is not an HTTP response";
  head h;
  switch (read_head(t, n, &h)) {
  case HEAD_TOO_LARGE: *why = "has a head too long to read"; return -1;
  case HEAD_MALFORMED: *why = malformed; return -1;
  case HEAD_MORE:
    if (!ended) return 0;
    *why = malformed;
    return -1;
  }
  int64_t code = status_code(h.first, h.first_len);
  int64_t length = content_length(&h);
  size_t arrived = n - h.body_start;
  int verdict = -1;
  if (code < 0) *why = malformed;
  else if (header(&h, "transfer-encoding") != NULL)
    *why = "sends its body in chunks, which std/http does not read yet";
  else if (length == -2) *why = malformed;
  else if (length >= 0 && arrived >= (size_t)length) verdict = 1, arrived = (size_t)length;
  else if (length >= 0) {
    if (ended) *why = "ended before its body did";
    else verdict = 0;
  } else verdict = ended ? 1 : 0;
  if (verdict == 1) {
    *r = (response){code, h, t + h.body_start, arrived};
    return 1;
  }
  free(h.fields);
  return verdict;
}

/* Headers a message's sender sets itself, which a handler's own may not repeat. */
static bool framing(const char *name, size_t n) {
  static const char *const names[] = {"content-length", "connection", "transfer-encoding"};
  for (size_t i = 0; i < sizeof names / sizeof *names; i++)
    if (n == strlen(names[i]) && strncasecmp(name, names[i], n) == 0) return true;
  return false;
}

/* The same for a client, which also says what host it asks. */
static bool clients_own(const char *name, size_t n) {
  return framing(name, n) || (n == 4 && strncasecmp(name, "host", 4) == 0);
}

/* Writes the headers of a Mori list, but for those that `own` says the sender sets itself, or gives
   why one cannot go, from malloc, as a clause that reads after "has" or "cannot have". */
static char *add_headers(mori_buffer *out, mv headers, bool (*own)(const char *, size_t)) {
  for (uint32_t i = 0; i < mori_length(headers); i++) {
    mv pair = MORI_FIELDS(headers)[i];
    mv k = MORI_FIELDS(pair)[0], v = MORI_FIELDS(pair)[1];
    if (own(mori_text(k), mori_text_len(k))) continue;
    if (!valid_name(mori_text(k), mori_text_len(k)))
      return format("a header whose name is not an HTTP token");
    if (!valid_value(mori_text(v), mori_text_len(v)))
      return format("a control character in its %s header", mori_text(k));
    mori_buffer_text(out, k);
    add(out, ": ");
    mori_buffer_text(out, v);
    add(out, "\r\n");
  }
  return NULL;
}

/* {1 URLs} */

typedef struct {
  char *host; /* in lowercase, without an IPv6 address's brackets */
  int port;
  const char *path; /* the path and query, which the request line carries; at least `/` */
  size_t path_len;
  bool slash; /* the path needs a `/` before it */
} target;

static bool port_of(const char *s, size_t n, int *port) {
  if (!all_digits(s, n) || n > 5 || digits_value(s, n) > 65535) return false;
  *port = (int)digits_value(s, n);
  return true;
}

/* An authority's host and port: `host`, `host:port`, `[v6]` or `[v6]:port`. */
static bool host_and_port(const char *a, size_t n, const char **host, size_t *host_len, int *port) {
  *port = 80;
  if (n > 0 && a[0] == '[') {
    const char *close = memchr(a, ']', n);
    if (close == NULL) return false;
    *host = a + 1;
    *host_len = (size_t)(close - a - 1);
    const char *rest = close + 1;
    size_t rest_len = n - (size_t)(rest - a);
    if (rest_len == 0) return true;
    return rest[0] == ':' && port_of(rest + 1, rest_len - 1, port);
  }
  const char *colon = NULL;
  for (size_t i = 0; i < n; i++)
    if (a[i] == ':') colon = a + i;
  *host = a;
  if (colon == NULL) {
    *host_len = n;
    return true;
  }
  *host_len = (size_t)(colon - a);
  return port_of(colon + 1, n - (size_t)(colon + 1 - a), port);
}

/* Where an http:// URL points, or why it is not one a client can reach, as a clause that reads
   after the URL in quotes. */
static const char *target_of(const char *url, size_t n, target *t) {
  if (prefix_ci(url, n, "https://")) return "needs TLS, which std/http does not have yet";
  if (!prefix_ci(url, n, "http://")) return "is not an http URL";
  const char *rest = url + 7, *end = url + n;
  const char *hash = memchr(rest, '#', (size_t)(end - rest));
  if (hash != NULL) end = hash;
  const char *split = rest;
  while (split < end && *split != '/' && *split != '?') split++;
  if (memchr(rest, '@', (size_t)(split - rest)) != NULL)
    return "has a user name, which std/http does not send";
  const char *host;
  size_t host_len;
  if (!host_and_port(rest, (size_t)(split - rest), &host, &host_len, &t->port) || host_len == 0)
    return "is not an http URL";
  t->host = malloc(host_len + 1);
  if (t->host == NULL) mori_crash(NULL, "out of memory");
  for (size_t i = 0; i < host_len; i++)
    t->host[i] = (char)(host[i] >= 'A' && host[i] <= 'Z' ? host[i] - 'A' + 'a' : host[i]);
  t->host[host_len] = '\0';
  t->path = split;
  t->path_len = (size_t)(end - split);
  t->slash = t->path_len == 0 || split[0] == '?';
  return NULL;
}

/* A request as a client sends it, in `b`, asking the server to close the connection after its answer;
   or why its headers cannot go, as `add_headers` says it. */
static char *request_text(mori_buffer *b, mv meth, const target *t, mv headers, mv body) {
  addf(b, "%s %s%.*s HTTP/1.1\r\nHost: ", mori_text(meth), t->slash ? "/" : "", (int)t->path_len, t->path);
  bool v6 = strchr(t->host, ':') != NULL;
  addf(b, v6 ? "[%s]" : "%s", t->host);
  if (t->port != 80) addf(b, ":%d", t->port);
  add(b, "\r\n");
  char *bad = add_headers(b, headers, clients_own);
  if (bad != NULL) return bad;
  addf(b, "Content-Length: %zu\r\nConnection: close\r\n\r\n", mori_text_len(body));
  mori_buffer_text(b, body);
  return NULL;
}

/* {1 Values} */

static const char TEXT_TYPE[] = "text/plain; charset=utf-8";
static const char JSON_TYPE[] = "application/json";

static mv status(int64_t code) {
  mv s = mori_make(MK_RECORD, 0, 1);
  MORI_FIELDS(s)[0] = mori_int(code);
  return s;
}

/* A list of one header. */
static mv one_header(const char *name, mv value) {
  mv list = mori_list_new(1);
  MORI_FIELDS(list)[0] = mori_tuple2(str(name), value);
  return list;
}

/* The headers of a message that came, in order. */
static mv header_list(const head *h) {
  mv list = mori_list_new((uint32_t)h->n);
  for (size_t i = 0; i < h->n; i++) {
    const field *f = &h->fields[i];
    MORI_FIELDS(list)[i] = mori_tuple2(mori_text_from(f->name, f->name_len),
                                       mori_text_from(f->value, f->value_len));
  }
  return list;
}

static mv response_value(int64_t code, mv headers, mv body) {
  mv r = mori_make(MK_RECORD, 0, 3);
  MORI_FIELDS(r)[0] = status(code);
  MORI_FIELDS(r)[1] = headers;
  MORI_FIELDS(r)[2] = body;
  return r;
}

/* A text answer whose body is its reason phrase, as the runtime's own answers are. */
static mv plain(int64_t code) {
  const char *p = phrase(code);
  return response_value(code, one_header("Content-Type", str(TEXT_TYPE)),
                        mori_bytes_new(p ? p : "", p ? strlen(p) : 0));
}

/* std/http's Error and Method, numbered as std/http declares them. */
static mv timed_out(int64_t ns) { return mori_con1(0, mori_duration(ns)); }
static mv not_allowed(const char *host) { return mori_con1(1, str(host)); }
static mv failed(char *why) {
  mv e = mori_con1(2, str(why));
  free(why);
  return e;
}

static mv method_value(const char *name, size_t n) {
  static const char *const known[] = {"GET", "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS"};
  mv upper = mori_string_alloc(n);
  char *u = MORI_STRING(upper)->data;
  for (size_t i = 0; i < n; i++) u[i] = (char)(name[i] >= 'a' && name[i] <= 'z' ? name[i] - 32 : name[i]);
  for (uint16_t tag = 0; tag < sizeof known / sizeof *known; tag++)
    if (strlen(known[tag]) == n && memcmp(known[tag], u, n) == 0) {
      mori_drop(upper);
      return mori_nullary(tag);
    }
  return mori_con1(7, upper);
}

/* A handler's Response as the wire carries it, in `out`, or why it cannot go, from malloc, as a
   clause that reads after "the handler's answer has". */
static char *response_text(mv r, mori_buffer *out) {
  mv *f = MORI_FIELDS(r);
  int64_t code = mori_int_value(MORI_FIELDS(f[0])[0]);
  if (!valid_status(code))
    return format("status %lld, but statuses run from 100 to 599", (long long)code);
  const char *p = phrase(code);
  addf(out, "HTTP/1.1 %lld %s\r\n", (long long)code, p ? p : "");
  char *bad = add_headers(out, f[1], framing);
  if (bad != NULL) return bad;
  addf(out, "Content-Length: %zu\r\nConnection: close\r\n\r\n", mori_text_len(f[2]));
  mori_buffer_text(out, f[2]);
  return NULL;
}

/* {1 Reach} */

static bool reaches(mv net, const char *host, size_t n) {
  if (MORI_BLOCK(net)->n == 0) return true;
  mv hosts = MORI_FIELDS(net)[0];
  for (uint32_t i = 0; i < mori_length(hosts); i++) {
    mv h = MORI_FIELDS(hosts)[i];
    if (mori_text_len(h) == n && memcmp(mori_text(h), host, n) == 0) return true;
  }
  return false;
}

/* A Net that reaches only `hosts`, in lowercase, and only those `net` reached already. */
mv mori_p_net_only(mv net, mv hosts) {
  mv kept = mori_list_new(0);
  for (uint32_t i = 0; i < mori_length(hosts); i++) {
    mv h = MORI_FIELDS(hosts)[i];
    size_t n = mori_text_len(h);
    mv lower = mori_string_alloc(n);
    for (size_t j = 0; j < n; j++) {
      char c = mori_text(h)[j];
      MORI_STRING(lower)->data[j] = (char)(c >= 'A' && c <= 'Z' ? c - 'A' + 'a' : c);
    }
    if (reaches(net, mori_text(lower), n)) kept = mori_list_push(kept, lower);
    else mori_drop(lower);
  }
  mv narrowed = mori_make(MK_HANDLE, MH_NET, 1);
  MORI_FIELDS(narrowed)[0] = kept;
  return narrowed;
}

/* {1 Sockets} */

enum { SENT, TIMED_OUT, FAILED };

/* How long a server's client has to send its request, and may go without taking any of its
   answer, in nanoseconds (D0163). */
#define PATIENCE INT64_C(10000000000)

/* Sends all of `data`, or says why not in `why`. It gives up at the deadline, or when `patience`
   is not negative, once the other end has taken nothing for that long. */
static int send_all(mori_socket *s, const char *data, size_t len, int64_t deadline,
                    int64_t patience, char **why) {
  for (size_t off = 0; off < len;) {
    if (mori_socket_closed(s)) {
      *why = format("the connection is closed");
      return FAILED;
    }
    ssize_t n = send(mori_socket_fd(s), data + off, len - off, MSG_NOSIGNAL);
    if (n >= 0) off += (size_t)n;
    else if (errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR) {
      int64_t until = patience >= 0 ? mori_run_clock() + patience : deadline;
      if (mori_socket_wait(s, true, until) == MORI_TIMED_OUT) return TIMED_OUT;
    } else {
      *why = mori_system_reason(errno);
      return FAILED;
    }
  }
  return SENT;
}

/* What `receive` says when no verdict came. */
enum { GOT_TIMED_OUT = -1, GOT_FAILED = -2 };

/* Reads into `in` until `complete` makes something of what has arrived, which it is given each
   time more does, with whether the other end has closed the connection: it says 0 while it
   needs more, and its verdict, above 0, once it has done. */
static int receive(mori_socket *s, mori_buffer *in, int64_t deadline, char **why,
                   int (*complete)(mori_buffer *in, bool ended, void *out), void *out) {
  char chunk[65536];
  for (;;) {
    if (mori_socket_closed(s)) {
      *why = format("the connection is closed");
      return GOT_FAILED;
    }
    ssize_t n = recv(mori_socket_fd(s), chunk, sizeof chunk, 0);
    if (n >= 0) {
      mori_buffer_add(in, chunk, (size_t)n);
      int verdict = complete(in, n == 0, out);
      if (verdict != 0) return verdict;
      if (n == 0) {
        *why = format("the connection closed early");
        return GOT_FAILED;
      }
    } else if (errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR) {
      if (mori_socket_wait(s, false, deadline) == MORI_TIMED_OUT) return GOT_TIMED_OUT;
    } else {
      *why = mori_system_reason(errno);
      return GOT_FAILED;
    }
  }
}

/* A host's addresses, looked up on the blocking pool, since a lookup may wait seconds for the
   network (D0113). */
typedef struct {
  char *host, service[8];
  struct addrinfo *list;
  int status;
} lookup;

static void look_up(void *data) {
  lookup *l = data;
  struct addrinfo hints = {0};
  hints.ai_socktype = SOCK_STREAM;
  l->status = getaddrinfo(l->host, l->service, &hints, &l->list);
}

static void forget_lookup(void *data) {
  lookup *l = data;
  if (l->list != NULL) freeaddrinfo(l->list);
  free(l->host);
}

static int find_host(const char *host, int port, int64_t deadline, struct addrinfo **list) {
  lookup *l = calloc(1, sizeof *l);
  if (l == NULL) mori_crash(NULL, "out of memory");
  l->host = format("%s", host);
  snprintf(l->service, sizeof l->service, "%d", port);
  bool took = mori_lock_once();
  int outcome = mori_blocking(look_up, forget_lookup, l, deadline);
  mori_unlock_if(took);
  if (outcome == MORI_TIMED_OUT) return TIMED_OUT;
  int result = l->status == 0 && l->list != NULL ? SENT : FAILED;
  if (result == SENT) *list = l->list;
  else if (l->list != NULL) freeaddrinfo(l->list);
  free(l->host);
  free(l);
  return result;
}

/* Connects to the first of `host`'s addresses that answers on `port`, with a socket the
   running process holds. */
static int connect_to(const char *host, int port, int64_t deadline, mori_socket **out, char **why) {
  struct addrinfo *list = NULL;
  int found = find_host(host, port, deadline, &list);
  if (found == TIMED_OUT) return TIMED_OUT;
  if (found == FAILED) {
    *why = format("could not find the host %s", host);
    return FAILED;
  }
  char *last = format("no address answered");
  int result = FAILED;
  for (struct addrinfo *a = list; a != NULL; a = a->ai_next) {
    int fd = socket(a->ai_family, SOCK_STREAM, 0);
    if (fd < 0) {
      free(last);
      last = mori_system_reason(errno);
      continue;
    }
    mori_socket *s = mori_socket_hold(fd, mori_running());
    int error = 0;
    if (connect(fd, a->ai_addr, a->ai_addrlen) != 0) {
      error = errno;
      if (error == EINPROGRESS || error == EWOULDBLOCK || error == EAGAIN || error == EINTR) {
        if (mori_socket_wait(s, true, deadline) == MORI_TIMED_OUT) {
          mori_socket_free(s);
          result = TIMED_OUT;
          break;
        }
        socklen_t size = sizeof error;
        if (getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &size) != 0) error = errno;
      }
    }
    if (error == 0) {
      *out = s;
      result = SENT;
      break;
    }
    free(last);
    last = mori_system_reason(error);
    mori_socket_free(s);
  }
  freeaddrinfo(list);
  if (result == FAILED) *why = format("could not connect to %s:%d: %s", host, port, last);
  free(last);
  return result;
}

/* {1 Serving} */

typedef struct server {
  mori_block h;          /* the Server, a static capability */
  mori_socket *listener; /* held by the acceptor, until it stops */
  int64_t port;
  mv handler;  /* in the acceptor's heap */
  char *failure; /* why it stopped serving, if nobody stopped it */
  mori_wait *listening; /* the process in Server.listen, if one is */
  bool done;            /* the acceptor has stopped */
  uint32_t open;        /* the connections it holds: atomic, since requests' jobs end anywhere */
  struct server *next;  /* in `servers` */
} server;

/* Every server that started. One is never freed, since a Server may still be asked for its port
   after it stops, and nothing else points at it then: this is what says it is not a leak. */
static server *servers;

typedef struct {
  server *server;
  mori_socket *socket;
  mv handler; /* in this job's heap */
  char *meth, *path;
  mori_buffer in, out; /* what has come, until the handler has it, and the answer */
  bool answering;      /* some of an answer may have gone out */
} request_job;

/* Reports an answer that cannot go on the wire. */
static void report_crash(const request_job *rq, const char *why) {
  mori_output_flush();
  fprintf(stderr, "crash handling %s %s: the handler's answer has %s\n", rq->meth, rq->path, why);
  fflush(stderr);
}

/* Makes the runtime's own answer with `code` the one to send. */
static void answer_plainly(request_job *rq, int64_t code) {
  mv r = plain(code);
  rq->out.len = 0;
  free(response_text(r, &rq->out));
  mori_drop(r);
}

static void send_answer(request_job *rq) {
  char *why = NULL;
  rq->answering = true;
  send_all(rq->socket, rq->out.data, rq->out.len, -1, PATIENCE, &why);
  free(why);
}

static int request_complete(mori_buffer *in, bool ended, void *out) {
  (void)ended;
  int verdict = read_request(in->data, in->len, out);
  return verdict;
}

/* The request is over, whether it was answered, crashed, or was ended by a link (D0163). One that a
   link ended before it answered gets 500, as a crash does. This cannot wait for the client, so it
   tries once: the answer is short, and nothing else has been sent, so it fits. */
static void request_ended(void *data, bool in_c) {
  request_job *rq = data;
  if (!rq->answering) {
    answer_plainly(rq, 500);
    send(mori_socket_fd(rq->socket), rq->out.data, rq->out.len, MSG_NOSIGNAL);
  }
  mori_socket_free(rq->socket);
  __atomic_fetch_sub(&rq->server->open, 1, __ATOMIC_RELAXED);
  if (!in_c) mori_drop(rq->handler);
  free(rq->meth);
  free(rq->path);
  free(rq->in.data);
  free(rq->out.data);
  free(rq);
}

/* A request's job: reads the request and answers it. A client that goes away gets nothing. */
static void answer(void *data) {
  request_job *rq = data;
  request r;
  char *why = NULL;
  int verdict =
      receive(rq->socket, &rq->in, mori_run_clock() + PATIENCE, &why, request_complete, &r);
  free(why);
  if (verdict == 1) {
    rq->meth = format("%.*s", (int)r.meth_len, r.meth);
    rq->path = format("%.*s", (int)r.path_len, r.path);
    mv req = mori_make(MK_RECORD, 0, 4);
    MORI_FIELDS(req)[0] = method_value(r.meth, r.meth_len);
    MORI_FIELDS(req)[1] = str(rq->path);
    MORI_FIELDS(req)[2] = header_list(&r.h);
    MORI_FIELDS(req)[3] = mori_bytes_new(r.body, r.body_len);
    free(r.h.fields);
    free(rq->in.data);
    rq->in = (mori_buffer){0};
    mv answer = mori_apply1(rq->handler, req);
    char *unsendable = response_text(answer, &rq->out);
    mori_drop(answer);
    if (unsendable != NULL) {
      report_crash(rq, unsendable);
      free(unsendable);
      answer_plainly(rq, 500);
    }
  } else if (verdict >= 400) answer_plainly(rq, verdict);
  else if (verdict == GOT_TIMED_OUT) answer_plainly(rq, 408);
  send_answer(rq);
}

static void request_heading(void *data) {
  const request_job *rq = data;
  if (rq->meth != NULL) fprintf(stderr, "crash handling %s %s: ", rq->meth, rq->path);
  else fputs("crash answering a request: ", stderr);
}

/* The handler crashed, and its report is written: the client gets 500. */
static void request_crashed(void *data) {
  request_job *rq = data;
  answer_plainly(rq, 500);
  send_answer(rq);
}

static const mori_job REQUEST = {answer, request_heading, request_crashed, request_ended};

/* How many connections a server holds at once: three quarters of the descriptors the program may
   have, which leaves some for its files and clients (D0163). */
static uint32_t max_open(void) {
  struct rlimit limit;
  if (getrlimit(RLIMIT_NOFILE, &limit) != 0) return 192;
  if (limit.rlim_cur == RLIM_INFINITY || limit.rlim_cur > INT32_MAX) return INT32_MAX;
  uint32_t most = (uint32_t)(limit.rlim_cur / 4 * 3);
  return most > 0 ? most : 1;
}

/* What the system says when it has no room for another connection now, but may once others
   close. */
static bool out_of_room(int e) {
  return e == EMFILE || e == ENFILE || e == ENOBUFS || e == ENOMEM;
}

/* Whether the system has room for another connection, found by opening a socket and closing it.
   accept cannot be what finds out: macOS takes the connection off the queue before it looks for a
   descriptor, and closes the connection when there is none. */
static bool has_room(void) {
  int fd = socket(AF_UNIX, SOCK_STREAM, 0);
  if (fd < 0) return !out_of_room(errno);
  close(fd);
  return true;
}

/* How long a server with no room for another connection waits before it looks again. The
   connection still waits, so the listener stays ready to read, and only time can say when. */
#define NO_ROOM_PAUSE INT64_C(10000000)

/* The descriptor of the next connection on `sv`'s listener, -1 once it has closed, or -2 with why
   the system refused. With no room for another, it leaves the next one waiting until there is. */
static int accept_next(server *sv, uint32_t most, char **why) {
  mori_socket *listener = sv->listener;
  for (;;) {
    if (mori_socket_closed(listener)) return -1;
    if (__atomic_load_n(&sv->open, __ATOMIC_RELAXED) >= most || !has_room()) {
      mori_sleep(NO_ROOM_PAUSE);
      continue;
    }
    int fd = accept(mori_socket_fd(listener), NULL, NULL);
    if (fd >= 0) return fd;
    if (errno == ECONNABORTED || errno == EINTR) continue;
    if (errno == EAGAIN || errno == EWOULDBLOCK) mori_socket_wait(listener, false, -1);
    else if (out_of_room(errno)) mori_sleep(NO_ROOM_PAUSE);
    else {
      *why = mori_system_reason(errno);
      return -2;
    }
  }
}

/* The server's job: accepts each connection and starts a job to answer it, until the server
   stops or the system refuses to accept. */
static void serve(void *data) {
  server *sv = data;
  if (sv->listener == NULL) { /* it could not listen, so nothing has its Server */
    free(sv);
    return;
  }
  uint32_t most = max_open();
  for (;;) {
    char *why = NULL;
    int fd = accept_next(sv, most, &why);
    if (fd == -1) break;
    if (fd == -2) {
      sv->failure = format("the server on port %lld stopped accepting connections: %s",
                           (long long)sv->port, why);
      free(why);
      break;
    }
    request_job *rq = calloc(1, sizeof *rq);
    if (rq == NULL) mori_crash(NULL, "out of memory");
    rq->server = sv;
    __atomic_fetch_add(&sv->open, 1, __ATOMIC_RELAXED);
    mori_proc *p = mori_job_new("request", &REQUEST, rq);
    rq->socket = mori_socket_hold(fd, p);
    rq->handler = mori_copy(sv->handler, mori_proc_heap(p));
    mori_job_go(p);
  }
  mori_drop(sv->handler);
  /* Server.stop, in another process, reads the listener, and Server.listen waits for this. */
  mori_lock();
  mori_socket_free(sv->listener);
  sv->listener = NULL;
  sv->handler = 0;
  sv->done = true;
  if (sv->listening != NULL) mori_wait_settle(sv->listening, MORI_READY);
  mori_unlock();
}

static void server_heading(void *data) {
  fprintf(stderr, "crash serving port %lld: ", (long long)((server *)data)->port);
}

static void server_crashed(void *data) { (void)data; }

/* What the server has stays for whoever has its Server. */
static void server_ended(void *data, bool in_c) { (void)data, (void)in_c; }

static const mori_job SERVER = {serve, server_heading, server_crashed, server_ended};

/* A socket listening on the loopback address at `port`, held by `holder`, or why not. */
static mori_socket *listen_on(int64_t port, mori_proc *holder, int64_t *chosen, char **why) {
  int fd = socket(AF_INET, SOCK_STREAM, 0);
  if (fd < 0) {
    char *r = mori_system_reason(errno);
    *why = format("could not listen on port %lld: %s", (long long)port, r);
    free(r);
    return NULL;
  }
  mori_socket *s = mori_socket_hold(fd, holder);
  int one = 1;
  setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
  struct sockaddr_in a = {0};
  a.sin_family = AF_INET;
  a.sin_port = htons((uint16_t)port);
  a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  socklen_t size = sizeof a;
  if (bind(fd, (struct sockaddr *)&a, sizeof a) != 0 || listen(fd, 128) != 0 ||
      getsockname(fd, (struct sockaddr *)&a, &size) != 0) {
    char *r = mori_system_reason(errno);
    *why = format("could not listen on port %lld: %s", (long long)port, r);
    free(r);
    mori_socket_free(s);
    return NULL;
  }
  *chosen = ntohs(a.sin_port);
  return s;
}

/* Starts serving `handler` on `port`, or says why it cannot, as an Err. The acceptor's job
   starts first, as the interpreter's process does, so later processes are numbered alike. */
static mv start(mv net, mv port, mv handler, server **made) {
  int64_t wanted = mori_int_value(port);
  if (!reaches(net, "localhost", 9)) return mori_err(not_allowed("localhost"));
  if (wanted < 0 || wanted > 65535)
    return mori_err(
        failed(format("%lld is not a port: ports run from 0 to 65535", (long long)wanted)));
  server *sv = calloc(1, sizeof *sv);
  if (sv == NULL) mori_crash(NULL, "out of memory");
  sv->h = (mori_block){0, MK_HANDLE, 0, MH_SERVER, 0, 0};
  mori_proc *acceptor = mori_job_new("server", &SERVER, sv);
  char *why = NULL;
  sv->listener = listen_on(wanted, acceptor, &sv->port, &why);
  if (sv->listener != NULL) sv->handler = mori_copy(handler, mori_proc_heap(acceptor));
  mori_job_go(acceptor);
  if (why != NULL) return mori_err(failed(why));
  sv->next = __atomic_load_n(&servers, __ATOMIC_RELAXED);
  while (!__atomic_compare_exchange_n(&servers, &sv->next, sv, true, __ATOMIC_RELEASE,
                                      __ATOMIC_RELAXED)) {}
  *made = sv;
  return mori_ok(MORI_VALUE(&sv->h));
}

#define SERVER_OF(v) ((server *)(uintptr_t)(v))

mv mori_p_http_server_start(mv net, mv port, mv handler) {
  server *sv;
  return start(net, port, handler, &sv);
}

/* Serves until the server can serve no more, which only the system's refusal causes. */
mv mori_p_http_server_listen(mv net, mv port, mv handler) {
  server *sv;
  mv started = start(net, port, handler, &sv);
  if (MORI_BLOCK(started)->tag != 0) return started;
  mori_drop(started);
  mori_lock();
  if (!sv->done) {
    mori_wait w;
    mori_wait_begin(&w);
    sv->listening = &w;
    mori_wait_park(&w, -1);
    sv->listening = NULL;
  }
  char *failure = sv->failure != NULL ? format("%s", sv->failure) : NULL;
  mori_unlock();
  if (failure != NULL) return mori_err(failed(failure));
  return mori_ok(MORI_UNIT);
}

mv mori_p_http_server_port(mv sv) { return mori_int(SERVER_OF(sv)->port); }

mv mori_p_http_server_stop(mv sv) {
  server *s = SERVER_OF(sv);
  mori_lock();
  if (s->listener != NULL) mori_socket_close(s->listener);
  mori_unlock();
  return MORI_UNIT;
}

/* {1 Responses} */

mv mori_p_http_reason(mv code) {
  const char *p = phrase(mori_int_value(code));
  return p ? mori_some(str(p)) : mori_none();
}

mv mori_p_http_created(mv dict, mv body) {
  mv text = mori_p_json_encode(dict, body);
  mv bytes = mori_p_string_to_utf8(text);
  mori_drop(text);
  return response_value(201, one_header("Content-Type", str(JSON_TYPE)), bytes);
}

mv mori_p_http_redirect(mv url) {
  return response_value(302, one_header("Location", mori_p_sigil_show(url)), mori_bytes_new("", 0));
}

mv mori_p_http_not_found(void) { return plain(404); }

mv mori_p_http_text(mv body) {
  return response_value(200, one_header("Content-Type", str(TEXT_TYPE)), mori_p_string_to_utf8(body));
}

mv mori_p_http_text_status(mv body, mv code, const char *site) {
  int64_t c = mori_int_value(code);
  if (!valid_status(c))
    mori_crash(site, "%lld is not an HTTP status: statuses run from 100 to 599", (long long)c);
  return response_value(c, one_header("Content-Type", str(TEXT_TYPE)), mori_p_string_to_utf8(body));
}

/* The response, or the error's own answer through its IntoResponse dictionary. */
mv mori_p_http_from_result(mv dict, mv result) {
  mv inner = mori_shared(MORI_FIELDS(result)[0]);
  if (MORI_BLOCK(result)->tag == 0) return inner;
  return mori_apply1(MORI_FIELDS(dict)[0], inner);
}

/* `derive(IntoResponse)`'s answer, given its text. */
mv mori_p_http_bad_request(mv text) {
  return response_value(400, one_header("Content-Type", str(TEXT_TYPE)), mori_p_string_to_utf8(text));
}

/* {1 Requests} */

typedef struct {
  response r;
  const char *why;
} reading;

static int response_complete(mori_buffer *in, bool ended, void *out) {
  reading *got = out;
  int verdict = read_response(in->data, in->len, ended, &got->r, &got->why);
  return verdict == 0 ? 0 : verdict == 1 ? 1 : 2;
}

static mv response_of(const response *r) {
  return response_value(r->code, header_list(&r->h), mori_bytes_new(r->body, r->body_len));
}

/* Sends one request and reads its answer, within `limit`, a Duration, if there is one. */
mv mori_p_http_request(mv net, mv meth, mv url, mv headers, mv body, mv limit) {
  int64_t timeout = MORI_BLOCK(limit)->tag == 0 ? mori_nanoseconds(MORI_FIELDS(limit)[0]) : -1;
  if (!valid_url(mori_text(url), mori_text_len(url)))
    return mori_err(failed(format("a URL cannot have a space or a control character")));
  target t = {0};
  mori_buffer out = {0};
  const char *bad = target_of(mori_text(url), mori_text_len(url), &t);
  if (bad != NULL) return mori_err(failed(format("`%s` %s", mori_text(url), bad)));
  if (!reaches(net, t.host, strlen(t.host))) {
    mv e = mori_err(not_allowed(t.host));
    free(t.host);
    return e;
  }
  char *unsendable = request_text(&out, meth, &t, headers, body);
  if (unsendable != NULL) {
    mv e = mori_err(failed(format("a request cannot have %s", unsendable)));
    free(unsendable);
    free(out.data);
    free(t.host);
    return e;
  }
  int64_t deadline = timeout >= 0 ? mori_run_clock() + timeout : -1;
  char *why = NULL;
  mori_socket *s = NULL;
  int outcome = connect_to(t.host, t.port, deadline, &s, &why);
  mv result = 0;
  if (outcome == SENT) {
    outcome = send_all(s, out.data, out.len, deadline, -1, &why);
    if (outcome == FAILED) {
      char *was = why;
      why = format("could not send to %s:%d: %s", t.host, t.port, was);
      free(was);
    } else if (outcome == SENT) {
      mori_buffer in = {0};
      reading got = {0};
      int verdict = receive(s, &in, deadline, &why, response_complete, &got);
      if (verdict == 1) {
        result = mori_ok(response_of(&got.r));
        free(got.r.h.fields);
      } else if (verdict == GOT_TIMED_OUT) outcome = TIMED_OUT;
      else {
        outcome = FAILED;
        char *was = verdict == 2 ? format("%s", got.why) : why;
        why = format("the answer from %s:%d %s", t.host, t.port, was);
        free(was);
      }
      free(in.data);
    }
    mori_socket_free(s);
  }
  free(out.data);
  free(t.host);
  if (result != 0) return result;
  if (outcome == TIMED_OUT) return mori_err(timed_out(timeout));
  return mori_err(failed(why));
}
