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

The runtime's own benchmarks print what they did, never how long it took.

  $ mori run slices.mori 128 10
  10
  $ mori run map-key.mori 128
  Some(1)
  $ mori run supervise.mori 50
  supervising 50 workers, 0 restarts
  $ mori run search.mori 100 5
  found: 5
  $ mori run monitor-churn.mori 50
  cancelled: 50
  $ mori run retention.mori 2
  results: 2, bytes: 2000000
