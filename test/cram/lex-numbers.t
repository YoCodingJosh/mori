Numbers keep their digits as text, without underscores. A float needs a digit on each
side of its dot, so a range and a method call on an integer keep theirs.

  $ cat > numbers.mori <<'MORI'
  > 1_000 0xCA 0xFF_FF 4.5 1e9 2.5E-3 19.99d 7d
  > 250ms 5s 2h 10ns 3us 1m
  > 1..<10 3.abs()
  > MORI
  $ mori parse --tokens numbers.mori
     1:1-1:6         int 1000
     1:7-1:11        int 0xCA
     1:12-1:19       int 0xFFFF
     1:20-1:23       float 4.5
     1:24-1:27       float 1e9
     1:28-1:34       float 2.5E-3
     1:35-1:41       decimal 19.99
     1:42-1:44       decimal 7
  nl 2:1-2:6         duration 250 ms
     2:7-2:9         duration 5 s
     2:10-2:12       duration 2 h
     2:13-2:17       duration 10 ns
     2:18-2:21       duration 3 us
     2:22-2:24       duration 1 m
  nl 3:1-3:2         int 1
     3:2-3:5         ..<
     3:5-3:7         int 10
     3:8-3:9         int 3
     3:9-3:10        .
     3:10-3:13       lower abs
     3:13-3:14       (
     3:14-3:15       )
  nl 4:1-4:1         eof

Letters glued to a number are a bad suffix, not a new name. The number itself still
becomes a token, so later stages see it.

  $ cat > suffixes.mori <<'MORI'
  > 10px 2.5s 1e3d 0xFFms
  > MORI
  $ mori parse --tokens suffixes.mori
     1:1-1:5         int 10
     1:6-1:10        float 2.5
     1:11-1:15       float 1e3
     1:16-1:22       int 0xFF
  nl 2:1-2:1         eof
  error[E0003]: `px` is not a number suffix
   --> suffixes.mori:1:3
    |
  1 | 10px 2.5s 1e3d 0xFFms
    |   ^^
    = note: a number may end in `d`, for a Decimal, or in a duration unit: `ns`, `us`, `ms`, `s`, `m` or `h`
  
  error[E0003]: a duration needs a whole number, but `2.5s` has a fraction or exponent
   --> suffixes.mori:1:6
    |
  1 | 10px 2.5s 1e3d 0xFFms
    |      ^^^^
    = note: use a smaller unit: `2500ms` rather than `2.5s`
  
  error[E0003]: `d` is not a number suffix
   --> suffixes.mori:1:14
    |
  1 | 10px 2.5s 1e3d 0xFFms
    |              ^
    = note: a number may end in `d`, for a Decimal, or in a duration unit: `ns`, `us`, `ms`, `s`, `m` or `h`
  
  error[E0003]: `ms` is not a suffix a hex number can take
   --> suffixes.mori:1:20
    |
  1 | 10px 2.5s 1e3d 0xFFms
    |                    ^^
    = note: a number may end in `d`, for a Decimal, or in a duration unit: `ns`, `us`, `ms`, `s`, `m` or `h`
  
  [1]

`0x` needs at least one hex digit.

  $ echo 'let mask = 0xg0' > hex.mori
  $ mori parse --tokens hex.mori
     1:1-1:4         keyword let
     1:5-1:9         lower mask
     1:10-1:11       =
     1:12-1:16       int 0x0
  nl 2:1-2:1         eof
  error[E0004]: `0xg0` has no hex digits after `0x`
   --> hex.mori:1:12
    |
  1 | let mask = 0xg0
    |            ^^^^
  
  [1]
