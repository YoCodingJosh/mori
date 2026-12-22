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
  $ mori run mandelbrot.mori 20
  33118
  $ mori run nbody.mori 10
  0.000061 1.500161 3.000252 4.500324 6.000313
  $ mori run matmul.mori 4
  63.0

`ring` casts tokens around a ring of actors. With more tokens than actors, several wait in
one relay's mailbox.

  $ mori run ring.mori 10 3 20
  3 tokens made 60 hops around 10 actors
  $ mori run ring.mori 3 10 20
  10 tokens made 200 hops around 3 actors
  $ mori run ring.mori 3 1
  error: give the number of actors, tokens and hops
  [1]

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
