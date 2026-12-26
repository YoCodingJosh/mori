Keys chosen to share a place in a built program's map cost no more than any others (D0166). Built
with `MORI_COUNT_PROBES`, the runtime counts the slots its maps look at, which says more than a time
would.

  $ cat > flood.mori <<'MORI'
  > let numbers = env.args[0] == "int"
  > var texts: Map[String, Int] = %{}
  > var ints: Map[Int, Int] = %{}
  > for line in stdin.lines() {
  >   if numbers { ints[line.to_int() ?? 0] = 1 } else { texts[line] = 1 }
  > }
  > print("#{ints.length() + texts.length()}")
  > MORI
  $ CFLAGS="$CFLAGS -DMORI_COUNT_PROBES" mori build flood.mori

The crafted keys are those that shared a place when the hash was FNV-1a for text, and a product with
a constant for an `Int`. `far` are numbers that differ only in their highest bits.

  $ cat > keys.c <<'C'
  > #include <stdint.h>
  > #include <stdio.h>
  > #include <string.h>
  > static uint64_t old_hash(const char *t) {
  >   uint64_t z = 0xCBF29CE484222325u;
  >   while (*t) z = (z ^ (unsigned char)*t++) * 0x100000001B3u;
  >   z = (z ^ (z >> 30)) * 0xBF58476D1CE4E5B9u;
  >   z = (z ^ (z >> 27)) * 0x94D049BB133111EBu;
  >   return z ^ (z >> 31);
  > }
  > int main(int argc, char **argv) {
  >   uint64_t k = 0x9E3779B97F4A7C15u, inverse = k;
  >   for (int i = 0; i < 6; i++) inverse *= 2 - k * inverse;
  >   for (uint64_t i = 0, n = 0; n < 5000; i++) {
  >     char key[24];
  >     snprintf(key, sizeof key, "%llx", (unsigned long long)i);
  >     if (!strcmp(argv[1], "crafted-text") && old_hash(key) >> 50) continue;
  >     n++;
  >     if (strstr(argv[1], "text")) puts(key);
  >     else if (!strcmp(argv[1], "crafted-int")) printf("%lld\n", (long long)((i + 1) * inverse));
  >     else if (!strcmp(argv[1], "far-int")) printf("%lld\n", (long long)(i << 50));
  >     else printf("%lld\n", (long long)(i * i));
  >   }
  > }
  > C
  $ ${CC:-cc} keys.c -o keys
  $ for keys in plain-text crafted-text plain-int crafted-int far-int; do
  >   ./keys $keys > input
  >   ./flood ${keys#*-} < input > out.txt 2> probes.txt
  >   echo "$keys: $(cat out.txt) keys, few probes: $([ $(sed 's/probes: //' probes.txt) -lt 60000 ] && echo yes || echo no)"
  > done
  plain-text: 5000 keys, few probes: yes
  crafted-text: 5000 keys, few probes: yes
  plain-int: 5000 keys, few probes: yes
  crafted-int: 5000 keys, few probes: yes
  far-int: 5000 keys, few probes: yes

Each run draws its own seed, so nobody can work out from one what the next will do.

  $ for i in 1 2 3 4 5 6; do ./flood text < input 2>&1 > out.txt; done | sort -u | wc -l | awk '{ print ($1 > 1) }'
  1
