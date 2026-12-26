;; Zarith's C primitives for WebAssembly, over JavaScript's BigInt (bigint.js). As in Zarith, an
;; integer that fits OCaml's int, 31 bits here, is one, and any other is a boxed BigInt:
;; Zarith's OCaml code tests for the first and does small sums itself.

(module
   (import "env" "wrap" (func $wrap (param anyref) (result (ref eq))))
   (import "env" "unwrap" (func $unwrap (param (ref eq)) (result anyref)))
   (import "env" "caml_jsstring_of_string"
      (func $caml_jsstring_of_string (param (ref eq)) (result (ref eq))))
   (import "env" "caml_string_of_jsstring"
      (func $caml_string_of_jsstring (param (ref eq)) (result (ref eq))))
   (import "env" "caml_failwith" (func $caml_failwith (param (ref eq))))
   (import "env" "caml_invalid_argument"
      (func $caml_invalid_argument (param (ref eq))))
   (import "env" "caml_raise_zero_divide" (func $caml_raise_zero_divide))
   (import "env" "caml_raise_out_of_memory" (func $caml_raise_out_of_memory))
   (import "env" "Int64_val" (func $Int64_val (param (ref eq)) (result i64)))
   (import "env" "caml_copy_int64"
      (func $caml_copy_int64 (param i64) (result (ref eq))))
   (import "js" "mori_z_neg"
      (func $js_neg (param anyref) (result anyref)))
   (import "js" "mori_z_abs"
      (func $js_abs (param anyref) (result anyref)))
   (import "js" "mori_z_lognot"
      (func $js_lognot (param anyref) (result anyref)))
   (import "js" "mori_z_add"
      (func $js_add (param anyref anyref) (result anyref)))
   (import "js" "mori_z_sub"
      (func $js_sub (param anyref anyref) (result anyref)))
   (import "js" "mori_z_mul"
      (func $js_mul (param anyref anyref) (result anyref)))
   (import "js" "mori_z_div"
      (func $js_div (param anyref anyref) (result anyref)))
   (import "js" "mori_z_rem"
      (func $js_rem (param anyref anyref) (result anyref)))
   (import "js" "mori_z_pow"
      (func $js_pow (param anyref i32) (result anyref)))
   (import "js" "mori_z_shift_left"
      (func $js_shift_left (param anyref i32) (result anyref)))
   (import "js" "mori_z_shift_right"
      (func $js_shift_right (param anyref i32) (result anyref)))
   (import "js" "mori_z_extract"
      (func $js_extract (param anyref i32 i32) (result anyref)))
   (import "js" "mori_z_from_int"
      (func $js_from_int (param i32) (result anyref)))
   (import "js" "mori_z_from_int64"
      (func $js_from_int64 (param i64) (result anyref)))
   (import "js" "mori_z_is_small"
      (func $js_is_small (param anyref) (result i32)))
   (import "js" "mori_z_to_int"
      (func $js_to_int (param anyref) (result i32)))
   (import "js" "mori_z_fits_int64"
      (func $js_fits_int64 (param anyref) (result i32)))
   (import "js" "mori_z_fits_uint64"
      (func $js_fits_uint64 (param anyref) (result i32)))
   (import "js" "mori_z_to_int64"
      (func $js_to_int64 (param anyref) (result i64)))
   (import "js" "mori_z_compare"
      (func $js_compare (param anyref anyref) (result i32)))
   (import "js" "mori_z_numbits"
      (func $js_numbits (param anyref) (result i32)))
   (import "js" "mori_z_format"
      (func $js_format (param anyref anyref) (result anyref)))
   (import "js" "mori_z_parse"
      (func $js_parse (param i32 anyref i32 i32) (result anyref)))

   (type $block (array (mut (ref eq))))
   (type $bytes (array (mut i8)))

   (func $int (param $v (ref eq)) (result i32)
      (i31.get_s (ref.cast (ref i31) (local.get $v))))

   (func $to_js (param $v (ref eq)) (result anyref)
      (if (ref.test (ref i31) (local.get $v))
         (then (return (call $js_from_int (call $int (local.get $v))))))
      (return_call $unwrap (local.get $v)))

   ;; Null is a result too long for JavaScript.
   (func $of_js (param $z anyref) (result (ref eq))
      (if (ref.is_null (local.get $z))
         (then (call $caml_raise_out_of_memory)))
      (if (call $js_is_small (local.get $z))
         (then (return (ref.i31 (call $js_to_int (local.get $z))))))
      (return_call $wrap (local.get $z)))

   (func $check_divisor (param $v (ref eq))
      (if (ref.eq (local.get $v) (ref.i31 (i32.const 0)))
         (then (call $caml_raise_zero_divide))))

   (func (export "ml_z_neg") (param $a (ref eq)) (result (ref eq))
      (call $of_js (call $js_neg (call $to_js (local.get $a)))))

   (func (export "ml_z_abs") (param $a (ref eq)) (result (ref eq))
      (call $of_js (call $js_abs (call $to_js (local.get $a)))))

   (func (export "ml_z_lognot") (param $a (ref eq)) (result (ref eq))
      (call $of_js (call $js_lognot (call $to_js (local.get $a)))))

   (func (export "ml_z_succ") (param $a (ref eq)) (result (ref eq))
      (call $of_js (call $js_add (call $to_js (local.get $a)) (call $js_from_int (i32.const 1)))))

   (func (export "ml_z_pred") (param $a (ref eq)) (result (ref eq))
      (call $of_js (call $js_sub (call $to_js (local.get $a)) (call $js_from_int (i32.const 1)))))

   (func (export "ml_z_add") (param $a (ref eq)) (param $b (ref eq)) (result (ref eq))
      (call $of_js
         (call $js_add (call $to_js (local.get $a)) (call $to_js (local.get $b)))))

   (func (export "ml_z_sub") (param $a (ref eq)) (param $b (ref eq)) (result (ref eq))
      (call $of_js
         (call $js_sub (call $to_js (local.get $a)) (call $to_js (local.get $b)))))

   (func (export "ml_z_mul") (param $a (ref eq)) (param $b (ref eq)) (result (ref eq))
      (call $of_js
         (call $js_mul (call $to_js (local.get $a)) (call $to_js (local.get $b)))))

   (func (export "ml_z_div") (param $a (ref eq)) (param $b (ref eq)) (result (ref eq))
      (call $check_divisor (local.get $b))
      (call $of_js
         (call $js_div (call $to_js (local.get $a)) (call $to_js (local.get $b)))))

   (func (export "ml_z_rem") (param $a (ref eq)) (param $b (ref eq)) (result (ref eq))
      (call $check_divisor (local.get $b))
      (call $of_js
         (call $js_rem (call $to_js (local.get $a)) (call $to_js (local.get $b)))))

   (func (export "ml_z_div_rem") (param $a (ref eq)) (param $b (ref eq)) (result (ref eq))
      (call $check_divisor (local.get $b))
      (array.new_fixed $block 3 (ref.i31 (i32.const 0))
         (call $of_js (call $js_div (call $to_js (local.get $a)) (call $to_js (local.get $b))))
         (call $of_js (call $js_rem (call $to_js (local.get $a)) (call $to_js (local.get $b))))))

   (func (export "ml_z_pow") (param $a (ref eq)) (param $n (ref eq)) (result (ref eq))
      (if (i32.lt_s (call $int (local.get $n)) (i32.const 0))
         (then (call $caml_invalid_argument (@string "Z.pow: negative count"))))
      (call $of_js (call $js_pow (call $to_js (local.get $a)) (call $int (local.get $n)))))

   (func (export "ml_z_shift_left") (param $a (ref eq)) (param $n (ref eq)) (result (ref eq))
      (if (i32.lt_s (call $int (local.get $n)) (i32.const 0))
         (then (call $caml_invalid_argument (@string "Z.shift_left: negative count"))))
      (call $of_js (call $js_shift_left (call $to_js (local.get $a)) (call $int (local.get $n)))))

   (func (export "ml_z_shift_right") (param $a (ref eq)) (param $n (ref eq)) (result (ref eq))
      (if (i32.lt_s (call $int (local.get $n)) (i32.const 0))
         (then (call $caml_invalid_argument (@string "Z.shift_right: negative count"))))
      (call $of_js (call $js_shift_right (call $to_js (local.get $a)) (call $int (local.get $n)))))

   (func (export "ml_z_extract") (param $a (ref eq)) (param $from (ref eq)) (param $length (ref eq)) (result (ref eq))
      (call $of_js
         (call $js_extract (call $to_js (local.get $a))
            (call $int (local.get $from)) (call $int (local.get $length)))))

   (func (export "ml_z_testbit") (param $a (ref eq)) (param $n (ref eq)) (result (ref eq))
      (ref.i31
         (call $js_to_int
            (call $js_extract (call $to_js (local.get $a)) (call $int (local.get $n)) (i32.const 1)))))

   (func (export "ml_z_numbits") (param $a (ref eq)) (result (ref eq))
      (ref.i31 (call $js_numbits (call $to_js (local.get $a)))))

   (func (export "ml_z_compare") (param $a (ref eq)) (param $b (ref eq)) (result (ref eq))
      (ref.i31 (call $js_compare (call $to_js (local.get $a)) (call $to_js (local.get $b)))))

   (func (export "ml_z_equal") (param $a (ref eq)) (param $b (ref eq)) (result (ref eq))
      (ref.i31
         (i32.eqz (call $js_compare (call $to_js (local.get $a)) (call $to_js (local.get $b))))))

   (func (export "ml_z_sign") (param $a (ref eq)) (result (ref eq))
      (ref.i31
         (call $js_compare (call $to_js (local.get $a)) (call $js_from_int (i32.const 0)))))

   (func (export "ml_z_mul_overflows") (param $a (ref eq)) (param $b (ref eq)) (result (ref eq))
      (local $product i64)
      (local.set $product
         (i64.mul
            (i64.extend_i32_s (call $int (local.get $a)))
            (i64.extend_i32_s (call $int (local.get $b)))))
      ;; Whether bits 30 and up are all the sign, as in a 31-bit int.
      (ref.i31
         (i64.ne (i64.shr_s (local.get $product) (i64.const 30))
                 (i64.shr_s (local.get $product) (i64.const 63)))))

   (func (export "ml_z_fits_int64") (param $a (ref eq)) (result (ref eq))
      (ref.i31 (call $js_fits_int64 (call $to_js (local.get $a)))))

   (func (export "ml_z_of_int64") (param $a (ref eq)) (result (ref eq))
      (call $of_js (call $js_from_int64 (call $Int64_val (local.get $a)))))

   (func (export "ml_z_to_int64") (param $a (ref eq)) (result (ref eq))
      (if (i32.eqz (call $js_fits_int64 (call $to_js (local.get $a))))
         (then
            (call $caml_failwith (@string "Z.to_int64: out of range"))))
      (call $caml_copy_int64 (call $js_to_int64 (call $to_js (local.get $a)))))

   (func (export "ml_z_to_int64_unsigned") (param $a (ref eq)) (result (ref eq))
      (if (i32.eqz (call $js_fits_uint64 (call $to_js (local.get $a))))
         (then
            (call $caml_failwith (@string "Z.to_int64_unsigned: out of range"))))
      (call $caml_copy_int64 (call $js_to_int64 (call $to_js (local.get $a)))))

   (func (export "ml_z_format") (param $format (ref eq)) (param $a (ref eq)) (result (ref eq))
      (local $text anyref)
      (local.set $text
         (call $js_format
            (call $unwrap (call $caml_jsstring_of_string (local.get $format)))
            (call $to_js (local.get $a))))
      (if (ref.is_null (local.get $text))
         (then (call $caml_failwith (@string "Z.format: unsupported format"))))
      (call $caml_string_of_jsstring (call $wrap (local.get $text))))

   (func (export "ml_z_of_substring_base") (param $base (ref eq)) (param $text (ref eq)) (param $from (ref eq)) (param $length (ref eq)) (result (ref eq))
      (local $z anyref)
      (local.set $z
         (call $js_parse (call $int (local.get $base))
            (call $unwrap
               (call $caml_jsstring_of_string (local.get $text)))
            (call $int (local.get $from)) (call $int (local.get $length))))
      (if (ref.is_null (local.get $z))
         (then
            (call $caml_invalid_argument
               (@string "Z.of_substring_base: invalid digit"))))
      (call $of_js (local.get $z)))

   (func (export "ml_z_init") (param $unit (ref eq)) (result (ref eq))
      (ref.i31 (i32.const 0)))
)
