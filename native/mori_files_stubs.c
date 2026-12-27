/* The stub behind Mori_files (D0164): the runtime's own walk, so that `mori run` and a built program
   follow links and list directories alike. */

#define CAML_NAME_SPACE
#include <caml/alloc.h>
#include <caml/memory.h>
#include <caml/mlvalues.h>
#include <caml/unixsupport.h>

#include <fcntl.h>

#include "rt_beneath.h"

/* Numbered as Mori_files.mode is. */
static const int flags[] = {O_RDONLY, O_WRONLY | O_CREAT | O_TRUNC, O_WRONLY | O_CREAT | O_APPEND};

value mori_files_open_beneath(value root, value name, value mode) {
  CAMLparam3(root, name, mode);
  caml_unix_check_path(root, "open");
  caml_unix_check_path(name, "open");
  int fd = mori_open_beneath(String_val(root), String_val(name), flags[Int_val(mode)]);
  if (fd < 0) caml_uerror("open", name);
  CAMLreturn(Val_int(fd));
}

value mori_files_list_beneath(value root, value name) {
  CAMLparam2(root, name);
  CAMLlocal3(list, pair, text);
  caml_unix_check_path(root, "readdir");
  caml_unix_check_path(name, "readdir");
  mori_entry *entries;
  size_t count;
  if (mori_list_beneath(String_val(root), String_val(name), &entries, &count) != 0)
    caml_uerror("readdir", name);
  list = caml_alloc(count, 0);
  for (size_t i = 0; i < count; i++) {
    text = caml_copy_string(entries[i].name);
    pair = caml_alloc_tuple(2);
    Store_field(pair, 0, text);
    Store_field(pair, 1, Val_int(entries[i].kind));
    Store_field(list, i, pair);
  }
  mori_free_entries(entries, count);
  CAMLreturn(list);
}
