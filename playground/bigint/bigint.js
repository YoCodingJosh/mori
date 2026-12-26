// What Zarith's C does, over JavaScript's BigInt, for bigint.wat. Only the operations the
// compiler and interpreter reach are here; linking fails loudly when one is missing.
// `bigint.wat` passes and expects a BigInt for every integer of Zarith's.

//Provides: mori_z_from_int
function mori_z_from_int(n) {
  return BigInt(n);
}

//Provides: mori_z_from_int64
function mori_z_from_int64(n) {
  return n;
}

//Provides: mori_z_is_small
// Whether z fits OCaml's 31-bit int, as which Zarith's OCaml code must see every such value.
function mori_z_is_small(z) {
  return z >= -0x40000000n && z <= 0x3fffffffn ? 1 : 0;
}

//Provides: mori_z_to_int
function mori_z_to_int(z) {
  return Number(z);
}

//Provides: mori_z_fits_int64
function mori_z_fits_int64(z) {
  return BigInt.asIntN(64, z) === z ? 1 : 0;
}

//Provides: mori_z_fits_uint64
function mori_z_fits_uint64(z) {
  return BigInt.asUintN(64, z) === z ? 1 : 0;
}

//Provides: mori_z_to_int64
function mori_z_to_int64(z) {
  return BigInt.asIntN(64, z);
}

//Provides: mori_z_compare
function mori_z_compare(a, b) {
  return a < b ? -1 : a > b ? 1 : 0;
}

//Provides: mori_z_neg
function mori_z_neg(a) {
  return -a;
}

//Provides: mori_z_abs
function mori_z_abs(a) {
  return a < 0n ? -a : a;
}

//Provides: mori_z_lognot
function mori_z_lognot(a) {
  return ~a;
}

//Provides: mori_z_sized
// What `make` gives, or null when it is a BigInt too long for JavaScript, which `of_js` in
// bigint.wat raises as OCaml's Out_of_memory.
function mori_z_sized(make) {
  try {
    return make();
  } catch (error) {
    if (error instanceof RangeError) return null;
    throw error;
  }
}

//Provides: mori_z_add
//Requires: mori_z_sized
function mori_z_add(a, b) {
  return mori_z_sized(() => a + b);
}

//Provides: mori_z_sub
//Requires: mori_z_sized
function mori_z_sub(a, b) {
  return mori_z_sized(() => a - b);
}

//Provides: mori_z_mul
//Requires: mori_z_sized
function mori_z_mul(a, b) {
  return mori_z_sized(() => a * b);
}

// BigInt's division truncates toward zero, as Zarith's does.
//Provides: mori_z_div
function mori_z_div(a, b) {
  return a / b;
}

//Provides: mori_z_rem
function mori_z_rem(a, b) {
  return a % b;
}

//Provides: mori_z_pow
//Requires: mori_z_sized
function mori_z_pow(a, n) {
  return mori_z_sized(() => a ** BigInt(n));
}

//Provides: mori_z_shift_left
//Requires: mori_z_sized
function mori_z_shift_left(a, n) {
  return mori_z_sized(() => a << BigInt(n));
}

//Provides: mori_z_shift_right
function mori_z_shift_right(a, n) {
  return a >> BigInt(n);
}

//Provides: mori_z_extract
function mori_z_extract(a, from, length) {
  return BigInt.asUintN(length, a >> BigInt(from));
}

//Provides: mori_z_numbits
function mori_z_numbits(a) {
  if (a === 0n) return 0;
  const hex = (a < 0n ? -a : a).toString(16);
  return 4 * hex.length - Math.clz32(parseInt(hex[0], 16)) + 28;
}

//Provides: mori_z_format
// The digits for %d, the one format Mori asks for; null for any other.
function mori_z_format(format, a) {
  return format === "%d" ? a.toString() : null;
}

//Provides: mori_z_parse
// The integer `length` characters of `text` write in `base`, or in the base its prefix names when `base` is 0; null
// when it writes none. Zarith allows underscores after the first digit.
function mori_z_parse(base, text, from, length) {
  const parts = /^([-+]?)(0[xX]|0[oO]|0[bB])?([0-9a-zA-Z][0-9a-zA-Z_]*)$/.exec(
    text.slice(from, from + length),
  );
  if (!parts) return null;
  const bases = { "": 10, "0x": 16, "0o": 8, "0b": 2 };
  const named = bases[(parts[2] || "").toLowerCase()];
  if (base !== 0 && parts[2] && base !== named) return null;
  const radix = base || named;
  const digits = parts[3].replaceAll("_", "");
  const prefix = { 2: "0b", 8: "0o", 10: "", 16: "0x" }[radix];
  if (prefix === undefined) return null;
  try {
    const size = BigInt(prefix + digits);
    return parts[1] === "-" ? -size : size;
  } catch {
    return null;
  }
}
