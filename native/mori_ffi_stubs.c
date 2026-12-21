/* The stub behind Mori_ffi (D0122): dlopen, dlsym and a call through a thunk. The thunks
   are C the interpreter writes and the C compiler builds, one per C function, each taking
   `const int64_t *in` and `int64_t *out`. */

#define CAML_NAME_SPACE
#include <caml/alloc.h>
#include <caml/bigarray.h>
#include <caml/callback.h>
#include <caml/memory.h>
#include <caml/mlvalues.h>

#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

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
/* How many thunk calls this thread is inside: a callback from C comes only during one, on its
   thread, and the OCaml runtime is held all the while, so a callback can run OCaml (D0121). */
static _Thread_local int inside;

value mori_ffi_call(value thunk, value in, value out) {
  CAMLparam3(thunk, in, out);
  size_t n_in = caml_string_length(in) / 8, n_out = caml_string_length(out) / 8;
  int64_t *slots = calloc(n_in + n_out + 1, sizeof *slots);
  if (!slots) abort();
  memcpy(slots, Bytes_val(in), n_in * 8);
  inside++;
  ((mori_thunk)Nativeint_val(thunk))(slots, slots + n_in);
  inside--;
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

/* What the thunks' trampolines call for a callback from C: the function OCaml registered, with the
   thunk whose call C is inside, the parameter whose function it calls and the argument slots,
   which gives the result slots. A callback on a thread inside no call has no interpreter to run
   it, so the program stops; OCaml stops it for one too late on this thread. The registered
   function catches every exception, which must not unwind through C. */
static void dispatch(int thunk, int fn, const int64_t *in, int n_in, int64_t *out, int n_out) {
  if (inside == 0) {
    static const char message[] =
        "crash: C called a Mori function after the call that passed it returned, or from a "
        "thread of its own\n";
    if (write(2, message, sizeof message - 1) < 0) _exit(101);
    _exit(101);
  }
  CAMLparam0();
  CAMLlocal2(input, output);
  const value *f = caml_named_value("mori_ffi_callback");
  if (f == NULL) abort();
  input = caml_alloc_string((mlsize_t)n_in * 8);
  memcpy(Bytes_val(input), in, (size_t)n_in * 8);
  output = caml_callback3_exn(*f, Val_int(thunk), Val_int(fn), input);
  if (Is_exception_result(output)) abort();
  size_t len = caml_string_length(output);
  memcpy(out, Bytes_val(output), len < (size_t)n_out * 8 ? len : (size_t)n_out * 8);
  CAMLreturn0;
}

typedef void (*mori_dispatcher)(int, int, const int64_t *, int, int64_t *, int);

value mori_ffi_connect(value setter) {
  CAMLparam1(setter);
  ((void (*)(mori_dispatcher))Nativeint_val(setter))(dispatch);
  CAMLreturn(Val_unit);
}
