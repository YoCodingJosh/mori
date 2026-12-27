(* The playground's WebAssembly (D0142): Mori's front end, interpreter and native backend as one
   function for worker.ts, which sets [moriWrite] and [moriReady] and calls [moriHandle].
   Strings a program writes are bytes, one to a character, since a write may end inside a
   UTF-8 sequence. *)

open Js_of_ocaml

let send stream channel =
  (* Unbuffered, so output written before an endless loop is seen. *)
  Out_channel.set_buffered channel false;
  Sys_js.set_channel_flusher channel (fun text ->
      ignore
        (Js.Unsafe.fun_call
           (Js.Unsafe.get Js.Unsafe.global (Js.string "moriWrite"))
           [| Js.Unsafe.inject stream; Js.Unsafe.inject (Js.bytestring text) |]))

(* The browser's secure random bytes, which `env.random` draws from (D0169). *)
let entropy =
  Mori_interp.Entropy.make (fun n ->
      let bytes = Js.Unsafe.new_obj Typed_array.uint8Array [| Js.Unsafe.inject n |] in
      let crypto = Js.Unsafe.get Js.Unsafe.global (Js.string "crypto") in
      match Js.Unsafe.meth_call crypto "getRandomValues" [| Js.Unsafe.inject bytes |] with
      | (_ : Js.Unsafe.any) -> Some (Typed_array.String.of_uint8Array bytes)
      | exception Js_error.Exn _ -> None)

let () =
  send 1 stdout;
  send 2 stderr;
  Js.Unsafe.set Js.Unsafe.global (Js.string "moriHandle")
    (Js.wrap_callback (fun request ->
         Js.string (Mori_playground.Api.handle ~entropy (Js.to_string request))));
  ignore (Js.Unsafe.fun_call (Js.Unsafe.get Js.Unsafe.global (Js.string "moriReady")) [||])
