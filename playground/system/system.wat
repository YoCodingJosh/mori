;; What the interpreter asks of the system that WebAssembly's runtime leaves out (system.js).

(module
   (import "js" "mori_sleep" (func $mori_sleep (param f64)))
   (type $float (struct (field f64)))

   (func (export "caml_unix_sleep") (param $seconds (ref eq)) (result (ref eq))
      (call $mori_sleep
         (struct.get $float 0 (ref.cast (ref $float) (local.get $seconds))))
      (ref.i31 (i32.const 0)))
)
