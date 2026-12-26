/* The stub behind Mori_files (D0164): the runtime's own walk, so that `mori run` and a built program
   follow links alike. */

#define CAML_NAME_SPACE
#include <caml/memory.h>
#include <caml/mlvalues.h>
#include <caml/unixsupport.h>

#include <fcntl.h>

#include "rt_beneath.h"

value mori_files_open_beneath(value root, value name, value writing) {
  CAMLparam3(root, name, writing);
  caml_unix_check_path(root, "open");
  caml_unix_check_path(name, "open");
  int flags = Bool_val(writing) ? O_WRONLY | O_CREAT | O_TRUNC : O_RDONLY;
  int fd = mori_open_beneath(String_val(root), String_val(name), flags);
  if (fd < 0) caml_uerror("open", name);
  CAMLreturn(Val_int(fd));
}
