What a built program keeps of the actors and connections it is done with (bench/README.md). The
workloads print the runtime's own counts: how many were done, then the process records there are, and
how many of them are alive. Sizes in bytes and times differ between machines, so they are cut.

  $ cp ../../bench/actor-churn.mori ../../bench/http-churn.mori .
  $ export CFLAGS="$CFLAGS -DMORI_COUNT_PROCS"
  $ mori build actor-churn.mori && mori build http-churn.mori
  $ ./actor-churn drop 3 1000 | cut -f1-3
  done	records	alive
  0	1	1
  1000	1001	1
  2000	2001	1
  3000	3001	1
  $ ./actor-churn keep 2 1000 | cut -f1-3
  done	records	alive
  0	1	1
  1000	1001	1
  2000	2001	1
  dropping 2000 refs
  2000	2001	1
  $ ./http-churn drop 3 400 | cut -f1-3
  done	records	alive
  0	6	6
  400	406	6
  800	806	6
  1200	1206	6
