/* The stub behind Mori_ffi (D0122): dlopen, dlsym and a call through a thunk. The thunks
   are C the interpreter writes and the C compiler builds, one per C function, each taking
   `const int64_t *in` and `int64_t *out`. */

#define CAML_NAME_SPACE
#include <caml/alloc.h>
#include <caml/bigarray.h>
#include <caml/memory.h>
#include <caml/mlvalues.h>

#include <dlfcn.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

typedef void (*mori_thunk)(const int64_t *in, int64_t *out);

/* Ok of the handle, or Error of the loader's message. */
value mori_ffi_open(value path) {
  CAMLparam1(path);
  CAMLlocal2(result, field);
  void *handle = dlopen(String_val(path), RTLD_NOW | RTLD_LOCAL);
  if (handle) {
    field = caml_copy_nativeint((intnat)handle);
    result = caml_alloc_small(1, 0);
  } else {
    const char *why = dlerror();
    field = caml_copy_string(why ? why : "the library could not be loaded");
    result = caml_alloc_small(1, 1);
  }
  Field(result, 0) = field;
  CAMLreturn(result);
}

value mori_ffi_symbol(value handle, value name) {
  CAMLparam2(handle, name);
  void *found = dlsym((void *)Nativeint_val(handle), String_val(name));
  CAMLreturn(caml_copy_nativeint((intnat)found));
}

/* The slots are copied out of OCaml's heap before the call and back after it, since a
   callback into the interpreter may run the collector, which moves young values. */
value mori_ffi_call(value thunk, value in, value out) {
  CAMLparam3(thunk, in, out);
  size_t n_in = caml_string_length(in) / 8, n_out = caml_string_length(out) / 8;
  int64_t *slots = calloc(n_in + n_out + 1, sizeof *slots);
  if (!slots) abort();
  memcpy(slots, Bytes_val(in), n_in * 8);
  ((mori_thunk)Nativeint_val(thunk))(slots, slots + n_in);
  memcpy(Bytes_val(out), slots + n_in, n_out * 8);
  free(slots);
  CAMLreturn(Val_unit);
}

/* Memory a thunk allocated with malloc, which the collector frees once nothing holds it. */
value mori_ffi_adopt(value address, value size) {
  CAMLparam2(address, size);
  void *data = (void *)(intptr_t)Int64_val(address);
  CAMLreturn(caml_ba_alloc_dims(CAML_BA_CHAR | CAML_BA_C_LAYOUT | CAML_BA_MANAGED, 1, data,
                                (intnat)Long_val(size)));
}

value mori_ffi_address(value memory) {
  CAMLparam1(memory);
  CAMLreturn(caml_copy_int64((int64_t)(intptr_t)Caml_ba_data_val(memory)));
}
