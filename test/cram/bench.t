The benchmarks in bench/ (bench/README.md) run here on small inputs, so they keep
working. With one outer iteration, `loops` adds no random offset.

  $ cp ../../bench/*.mori .
  $ mori run fibonacci.mori 20
  10945
  $ mori run loops.mori 40 1 100
  1750
  $ mori run levenshtein.mori kitten sitting saturday sunday
  times: 12
  min_distance: 3
