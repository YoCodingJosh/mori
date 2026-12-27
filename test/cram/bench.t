The benchmarks in bench/ (bench/README.md) run here on small inputs, so they keep
working. With one outer iteration, `loops` adds no random offset.

  $ cp ../../bench/*.mori .
  $ mori run tak.mori 18 12 6
  7
  $ mori run trees.mori 3 4
  93
  $ mori run trees.mori 3
  error: give the number of trees and their depth
  [1]
  $ mori build --check-leaks trees.mori && ./trees 3 4
  93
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
  $ mori run ring.mori 4 2 10 listen
  2 tokens made 20 hops around 4 actors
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
  $ mori run timers.mori 32 1 50
  51
  $ mori run timers.mori 32 0 50
  51
  $ mori run extrema.mori 3 2
  31676
  $ for op in split lines replace hex utf8 mixed encode; do mori run bulk.mori $op 17 3 2; done
  8
  6
  102
  204
  2
  2
  112

Partition the same work across actors. Check an empty input, more workers than
words, duplicate words, and a grid and JSON batch that do not divide evenly.

  $ mori run parallel.mori 8 pairs
  times: 0
  min_distance: -1
  $ mori run parallel.mori 3 pairs kitten sitting saturday sunday
  times: 12
  min_distance: 3
  $ mori run parallel.mori 8 pairs 森 林 森
  times: 6
  min_distance: 0
  $ mori run parallel.mori 3 grid 20
  33118
  $ doc='{"id":2,"name":"Mori","active":true,"note":"森"}'
  $ mori run parallel.mori 3 json 7 "$doc"
  14

`rows` gives the checksums that the same rows give in Blood and Rust.

  $ mori build --release rows.mori
  $ ./rows vec_index_write closure_hof_chain service_dispatch str_join | cut -f 1,2
  vec_index_write	585
  closure_hof_chain	512388086628231246
  service_dispatch	1238993384745835304
  str_join	1578049624353074157

The paired Blood benchmarks also run here without a Blood installation. The native
drain exercises repeated compaction. The key stays unboxed in both loops.
Its immediate `??` needs neither a result tuple nor an Option allocation.

  $ cp ../../bench/blood/*.mori .
  $ printf '%s' '"森\n"' | mori run encode.mori 3
  3
  $ printf '%s' '"森\u000a"' | mori run encode.mori 3
  0
  $ printf 0009abff | mori run hex.mori 4 3
  3
  $ printf 0009ABFF | mori run hex.mori 4 3
  0
  $ echo "$doc" | mori run events.mori
  1 7
  $ mori run churn.mori 1000 17
  517653
  $ mori run drain.mori 257
  33153
  $ mori run repeat-drain.mori 257 3 1
  17073795
  $ mori build --check-leaks repeat-drain.mori
  $ ./repeat-drain 257 3 1
  17073795
  $ ./repeat-drain 257 3 3
  51022467
  $ mori build --check-leaks drain.mori && ./drain 100000
  5000050000
  $ mori build --emit-c drain.mori > drain.c
  $ grep -c 'mori_map_set_i(' drain.c
  1
  $ grep -c 'mori_map_prepare_i(' drain.c
  1
  $ grep -c 'mori_map_take_i(' drain.c
  1
  $ grep -Ec 'mori_option\(|mori_tuple2\(|MK_TUPLE' drain.c
  0
  [1]
