Regexes, built as run (M15, D0100, D0102). Each literal compiles to one program, which the
interpreter's Pike VM and the runtime's both run, so the two tiers find the same matches
and captures. `$` holds before a newline that ends the text, as in Perl.

  $ cat > regex.mori <<'MORI'
  > let date = /(?<year>\d{4})-(?<month>\d\d)-(?<day>\d\d)/
  > let word = /\b\w+\b/
  > print("#{date}")
  > print("#{"on 2024-03-15 and 1999-12-31" =~ date}")
  > print("#{"no dates" =~ date}")
  > match date.find("due 2024-03-15!") {
  >   Some(m) -> print("#{m.text()} at #{m.start()}: #{m.year} #{m.month} #{m.day}")
  >   None -> print("none")
  > }
  > for m in date.find_all("2020-01-02, 2021-03-04; 2022-05-06") {
  >   print("#{m.text()} #{m.day}")
  > }
  > print("#{"the quick, brown fox's den".scan(word)}")
  > print("#{"aaa".scan(/a*?/)}")
  > print("#{"abc".scan(/x*/)}")
  > print("#{"héllo wörld ünïcode".scan(/[^ ]+/)}")
  > print("#{"héllo wörld".scan(/\w+/).map { it.to_utf8().to_hex() }}")
  > print("#{"Hello HELLO hello".scan(/hello/i)}")
  > print("#{"line one\nline two\nlast".scan(/^\w+/m)}")
  > print("#{"line one\nline two\nlast".scan(/\w+$/m)}")
  > print("#{"ends\n".scan(/s$/)}")
  > print("#{"a.b*c".replace(matches: /[.*]/, with: { m -> "[#{m.text()}]" })}")
  > print("#{"abc".replace(matches: /x*/, with: { _ -> "-" })}")
  > print("#{"2024-03-15".replace(matches: date, with: { m -> "#{m.day}/#{m.month}/#{m.year}" })}")
  > let kv = /(?<key>[a-z]+)(?:=(?<value>[^;]*))?/
  > for m in kv.find_all("a=1;bee;c=;d=four") {
  >   print("#{m.key} #{m.value}")
  > }
  > fn classify(_ line: String) -> String {
  >   match line {
  >     /^(?<cmd>add|remove) (?<item>\w+)(?: x(?<count>\d+))?$/ -> "#{cmd} #{item} #{count}"
  >     /^\s*$/ -> "blank"
  >     /^#(?<rest>.*)/ -> "comment #{rest}"
  >     _ -> "other"
  >   }
  > }
  > for line in ["add apple x3", "remove pear", "   ", "# note", "add", "ADD x"] {
  >   print(classify(line))
  > }
  > print("#{"x1y22z333".scan(/\d{2,3}/)}")
  > print("#{"aaaa".scan(/a{1,2}?/)}")
  > print("#{"foo.bar(baz)".scan(/\B\w/)}")
  > print("#{"ÀÉÎ àéî".scan(/[à-ï]+/)}")
  > print("#{"tab\there".scan(/\S+/)}")
  > print("#{"a\nb".scan(/./s)}")
  > print("#{"a\nb".scan(/./)}")
  > print("#{"cat category concat".scan(/\bcat\w*/)}")
  > MORI
  $ mori run regex.mori > run.txt 2>&1
  $ mori build --check-leaks regex.mori && ./regex > built.txt 2>&1
  $ diff run.txt built.txt
  $ cat built.txt
  /(?<year>\d{4})-(?<month>\d\d)-(?<day>\d\d)/
  true
  false
  2024-03-15 at 4: 2024 03 15
  2020-01-02 02
  2021-03-04 04
  2022-05-06 06
  ["the", "quick", "brown", "fox", "s", "den"]
  ["", "", "", ""]
  ["", "", "", ""]
  ["héllo", "wörld", "ünïcode"]
  ["68", "6c6c6f", "77", "726c64"]
  ["Hello", "HELLO", "hello"]
  ["line", "line", "last"]
  ["one", "two", "last"]
  ["s"]
  a[.]b[*]c
  -a-b-c-
  15/03/2024
  a Some("1")
  bee None
  c Some("")
  d Some("four")
  add apple Some("3")
  remove pear None
  blank
  comment  note
  other
  other
  ["22", "333"]
  ["a", "a", "a", "a"]
  ["o", "o", "a", "r", "a", "z"]
  ["àéî"]
  ["tab", "here"]
  ["a", "\n", "b"]
  ["a", "b"]
  ["cat", "category"]

Where the `re` library differs from a backtracker, the program follows `re`, which the
interpreter matched with until D0102. Alternatives that start alike share their start, so the second alternative's capture is the one set here. A
greedy loop tries each way through its body that takes text before it leaves, and leaves
with the captures of an iteration that took none. A group inside `{0}` never takes text,
and a negated class excludes whole scalars. Ranges can span the surrogate gap.

  $ cat > rules.mori <<'MORI'
  > let r = /(?:a|ab)(?<g>c)|(?:a|ab)(?<h>bc)/
  > match r.find("abc") {
  >   Some(m) -> print("#{m.text()} #{m.g} #{m.h}")
  >   None -> print("none")
  > }
  > let s = /(?<x>[a-c]??)*_??[^é]/
  > for m in s.find_all("a_é1") {
  >   print("#{m.text()} #{m.x}")
  > }
  > let z = /a(?<never>b){0}c/
  > match z.find("xacx") {
  >   Some(m) -> print("#{m.text()} #{m.never}")
  >   None -> print("none")
  > }
  > print("#{"aéb".scan(/[^é]/)}")
  > print("#{"0aé1森😀z".scan(/[^éa-z0-9]/)}")
  > print("#{"aé3森".scan(/[^\D]/)}")
  > print("#{"aé森😀".scan(/[\u{80}-\u{10ffff}]/)}")
  > print("#{"ab".replace(matches: /a*/, with: { _ -> "_" })}")
  > MORI
  $ mori run rules.mori > run.txt 2>&1
  $ mori build --check-leaks rules.mori && ./rules > built.txt 2>&1
  $ diff run.txt built.txt
  $ cat built.txt
  abc None Some("bc")
  a_ Some("")
  1 Some("")
  ac None
  ["a", "b"]
  ["森", "😀"]
  ["3"]
  ["é", "森", "😀"]
  _b_

Matches are whole scalar values (D0102). `\w`, `\b` and the `i` flag know ASCII only, as
String's case conversions do, so `é` is not a word character and `É` is not `é` in another
case. No match starts or ends inside a scalar value, not even an empty one.

  $ cat > scalars.mori <<'MORI'
  > print("#{"café über naïve".scan(/\w+/)}")
  > print("#{"café über".scan(/\b\w+\b/)}")
  > print("#{"cafés" =~ /\bcaf\b/} #{"cafe" =~ /\bcaf\b/}")
  > print("#{"é".scan(/\W/)} #{"aé".scan(/\B/).length()}")
  > print("#{"É" =~ /é/i} #{"Straße STRASSE" =~ /straße/i} #{"ÉCOLE école".scan(/école/i)}")
  > print("#{"aA".scan(/[^a]/i)} #{"x\u{3a40}y" =~ /é/i}")
  > print("#{"né😀".replace(matches: /x*/, with: { _ -> "-" })}")
  > print("#{/x*/.find_all("é😀").map { it.start() }}")
  > print("#{"aé".scan(/\b/).length()} #{"éa".replace(matches: /\b/, with: { _ -> "|" })}")
  > MORI
  $ mori run scalars.mori > run.txt 2>&1
  $ mori build --check-leaks scalars.mori && ./scalars > built.txt 2>&1
  $ diff run.txt built.txt
  $ cat built.txt
  ["caf", "ber", "na", "ve"]
  ["caf", "ber"]
  true false
  ["é"] 1
  false true ["école"]
  [] false
  -n-é-😀-
  [0, 2, 6]
  2 é|a|

Matching takes time linear in the text, with no backtracking to blow up.

  $ cat > linear.mori <<'MORI'
  > let text = "a".repeat(20000)
  > print("#{text =~ /(?:a*)*b/} #{text =~ /(?:a|a)*b/} #{text =~ /(?:a?){30}a{30}$/}")
  > print("#{"#{text}b".scan(/(?<run>a+)+b/).length()}")
  > MORI
  $ mori build --check-leaks linear.mori && ./linear
  false false true
  1
