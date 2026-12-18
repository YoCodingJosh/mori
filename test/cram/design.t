Read the examples from the design, so a change to a signature or diagnostic is
checked against what readers see. Each example starts at its section's first
fence of the requested language.

  $ example() {
  >   awk -v heading="$1" -v lang="$2" '
  >     /^#+ / { section = ($0 == heading) }
  >     section && $0 == "```" lang { copying = 1; next }
  >     copying && $0 == "```" { closed = 1; exit }
  >     copying { print }
  >     END { if (!closed) exit 1 }
  >   ' "../../docs/$3.md"
  > }
  $ example '## A taste: a URL shortener' mori design > url_shortener.mori
  $ mori check url_shortener.mori
  $ example '### Typed protocols' mori design > protocols.mori
  $ mori check protocols.mori
  $ example '### Declaring an actor' mori design > limiter.mori
  $ example '### Deterministic tests' mori design >> limiter.mori
  $ mori test --seed 42 limiter.mori
  test "limiter never over-admits under contention" ... ok (1 run)
  1 passed, 0 failed
  $ example '### Testing' mori design > reverse.mori
  $ mori test reverse.mori > /dev/null

The CLI leaves one blank line after each text diagnostic. A hole lets the check
pass while a misspelled field fails it.

  $ example '### Errors, for both readers' mori design > parse.mori
  $ example '### Errors, for both readers' text design > expected.txt
  $ echo >> expected.txt
  $ mori check parse.mori > actual.txt 2>&1
  [1]
  $ diff expected.txt actual.txt
  $ example '### Holes' mori design > billing.mori
  $ example '### Holes' text design > expected.txt
  $ echo >> expected.txt
  $ mori check billing.mori > actual.txt 2>&1
  $ diff expected.txt actual.txt

The JSON example includes the exact span and edit for an invalid regex flag.

  $ awk -F '`' '$2 == "bad.mori" { print $4; exit }' ../../docs/diagnostics.md > bad.mori
  $ example '# Diagnostics as JSON' json diagnostics > expected.json
  $ mori parse --json bad.mori > actual.json
  [1]
  $ diff expected.json actual.json
