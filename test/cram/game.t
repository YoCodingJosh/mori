The M19 gate: firefly-jar, a small game drawn with raylib, plays the round its `.in`
scripts in a virtual display and prints exactly its `.out`, both run and built. raylib must
be installed, as a shared library for `mori run` (D0122). `xvfb-run` starts a display of its
own for each run, so the test needs no screen. The program sees only that display and
`PATH`, which `mori run` needs to find the C compiler: raylib 5.5 crashes in `InitWindow`
when it finds no display, so the empty environment of the other corpus tests would not do.
The game reads its last frame back from the GPU, here Mesa's software renderer, and checks
that the jar is drawn where it is.

  $ ex=$(cd ../../examples && pwd)
  $ mori=$(command -v mori)
  $ mkdir run built
  $ display() {
  >   xvfb-run -a sh -c 'exec env -i PATH="$PATH" DISPLAY="$DISPLAY" XAUTHORITY="$XAUTHORITY" "$@"' sh "$@"
  > }
  $ (cd run && display "$mori" run "$ex/firefly-jar.mori") < "$ex/firefly-jar.in" > run.txt
  $ diff "$ex/firefly-jar.out" run.txt
  $ "$mori" build --check-leaks "$ex/firefly-jar.mori" -o firefly-jar.bin
  $ (cd built && display ../firefly-jar.bin) < "$ex/firefly-jar.in" > built.txt
  $ diff "$ex/firefly-jar.out" built.txt
