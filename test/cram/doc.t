`mori doc` writes a project's reference from its `pub` declarations and their `///` comments
(D0158).

  $ mori new grove > /dev/null
  $ cd grove
  $ mori doc
  mori doc: nothing here is `pub`, so there is nothing to document
  [1]
  $ mkdir src/lib
  $ cat > src/lib/money.mori <<'MORI'
  > /// Exact amounts of money, and a `Purse` to keep them in.
  > ///
  > /// > Money.of(3).cents()
  > /// 300
  > module Money
  > 
  > import lib/shapes
  > 
  > /// An amount. Make one with `Money.of`.
  > pub opaque type Money = Int derive(Eq, Show)
  > 
  > type Hidden = { a: Int }
  > 
  > pub fn Hidden.secret() -> Int {
  >   1
  > }
  > 
  > /// `count` whole units.
  > pub fn Money.of(_ count: Int) -> Money {
  >   Money(count * 100)
  > }
  > 
  > pub fn Money.of(_ count: Int, cents: Int) -> Money {
  >   Money(count * 100 + cents)
  > }
  > 
  > pub fn Money.cents(self) -> Int {
  >   let Money(n) = self
  >   n
  > }
  > 
  > fn private() -> Int {
  >   1
  > }
  > 
  > pub type Problem =
  >   | Short(by: Money)
  >   | Closed
  >   derive(Eq)
  > 
  > impl shapes.Sized for Money {
  >   fn size(self) -> Int {
  >     self.cents()
  >   }
  > }
  > 
  > /// Keeps money.
  > pub actor Purse(owner: String) {
  >   state held: Money = Money.of(0)
  > 
  >   /// Puts `money` in.
  >   on put(_ money: Money) -> Result[Money, Problem] {
  >     held = money
  >     Ok(held)
  >   }
  > }
  > 
  > extend List[Money] {
  >   pub fn richest(self) -> Money? {
  >     self.last()
  >   }
  > }
  > MORI
  $ cat > src/lib/shapes.mori <<'MORI'
  > module Shapes
  > 
  > /// What has a size.
  > pub protocol Sized {
  >   fn size(self) -> Int
  > 
  >   fn is_big(self) -> Bool {
  >     self.size() > 10
  >   }
  > }
  > MORI
  $ mori fmt --check

A module's own examples are tests too.

  $ mori test src/lib/money.mori
  example at line 3 ... ok
  1 passed, 0 failed

The JSON has what the pages show. An opaque type keeps what it is made of to itself, and what is
private is not there.

  $ mori doc --json > doc.json
  $ python3 - <<'PY'
  > import json
  > def show(entries, depth):
  >     for e in entries:
  >         signature = "".join(p["text"] for p in e["signature"])
  >         links = [t["module"] + "." + t["name"] for p in e["signature"] if (t := p.get("target"))]
  >         print("  " * depth + e["kind"], e["anchor"], links)
  >         for line in signature.split("\n"):
  >             print("  " * depth + "  " + line)
  >         for key in ["docs", "variants", "extends", "provided", "examples"]:
  >             if e[key]:
  >                 print("  " * depth + "  " + key + ":", e[key])
  >         show(e["members"], depth + 1)
  > d = json.load(open("doc.json"))
  > print(d["name"], d["version"])
  > for m in d["modules"]:
  >     print("==", m["path"], m["examples"])
  >     show(m["entries"], 0)
  > PY
  grove 0.1.0
  == lib/money [{'code': 'Money.of(3).cents()', 'value': '300'}]
  type Money ['std/prelude.Eq', 'std/prelude.Show']
    opaque type Money derive(Eq, Show)
    docs: An amount. Make one with `Money.of`.
    function Money.of ['lib/money.Money', 'std/prelude.Int', 'lib/money.Money']
      fn Money.of(_ count: Int) -> Money
      docs: `count` whole units.
    function Money.of(_:cents:) ['lib/money.Money', 'std/prelude.Int', 'std/prelude.Int', 'lib/money.Money']
      fn Money.of(_ count: Int, cents: Int) -> Money
    method Money.cents ['lib/money.Money', 'std/prelude.Int']
      fn Money.cents(self) -> Int
    implementation impl-shapes.Sized-for-Money ['lib/shapes.Sized', 'lib/money.Money']
      impl shapes.Sized for Money
  type Problem ['lib/money.Money', 'std/prelude.Eq']
    type Problem =
      | Short(by: Money)
      | Closed
      derive(Eq)
    variants: ['Short', 'Closed']
  actor Purse ['std/prelude.String']
    actor Purse(owner: String)
    docs: Keeps money.
    message Purse.put ['lib/money.Money', 'std/prelude.Result', 'lib/money.Money', 'lib/money.Problem']
      on put(_ money: Money) -> Result[Money, Problem]
      docs: Puts `money` in.
  method List.richest ['lib/money.Money']
    fn richest(self) -> Money?
    extends: List[Money]
  == lib/shapes []
  protocol Sized []
    protocol Sized
    docs: What has a size.
    method Sized.size ['std/prelude.Int']
      fn size(self) -> Int
    method Sized.is_big ['std/prelude.Bool']
      fn is_big(self) -> Bool
      provided: True

The pages go to `doc`, which git ignores. A page of a module that is gone goes too. The standard
library's types link to its reference on the web (D0160).

  $ mori doc
  wrote doc/index.html, on 2 modules
  $ find doc -type f | sort
  doc/.gitignore
  doc/.mori-doc
  doc/doc.css
  doc/doc.js
  doc/index.html
  doc/modules/lib.money.html
  doc/modules/lib.shapes.html
  doc/names.js
  $ cat doc/.gitignore
  *
  $ grep -o '<h3>.*</h3>' doc/modules/lib.shapes.html
  <h3><a class="self" href="#Sized" aria-label="Link to Sized">#</a><code><span class="keyword">protocol</span> <b>Sized</b></code></h3>
  <h3><a class="self" href="#Sized.size" aria-label="Link to Sized.size">#</a><code><span class="keyword">fn</span> <b>size</b>(<span class="keyword">self</span>) -&gt; <a href="https://mori-lang.org/docs/std/prelude#Int">Int</a></code></h3>
  <h3><a class="self" href="#Sized.is_big" aria-label="Link to Sized.is_big">#</a><code><span class="keyword">fn</span> <b>is_big</b>(<span class="keyword">self</span>) -&gt; <a href="https://mori-lang.org/docs/std/prelude#Bool">Bool</a></code></h3>
  $ sed 's/^module Money/module Coins/' src/lib/money.mori > src/lib/coins.mori
  $ rm src/lib/money.mori
  $ (cd src/lib && mori doc)
  wrote ../../doc/index.html, on 2 modules
  $ ls doc/modules
  lib.coins.html
  lib.shapes.html

It writes into no folder with anything else in it, and one that is chosen may be kept in git.

  $ mkdir site
  $ touch site/mine
  $ mori doc -o site
  mori doc: site has files that `mori doc` did not write; give another folder with `-o`
  [1]
  $ ls site
  mine
  $ mori doc -o out/reference
  wrote out/reference/index.html, on 2 modules
  $ ls -A out/reference
  .mori-doc
  doc.css
  doc.js
  index.html
  modules
  names.js

What the list in the folder names outside it is left alone.

  $ printf '../../mine\n/etc/none\n' >> out/reference/.mori-doc
  $ touch mine
  $ mori doc -o out/reference
  wrote out/reference/index.html, on 2 modules
  $ ls mine
  mine

A project with errors has none.

  $ echo 'pub fn broken() -> Int { "1" }' >> src/lib/coins.mori
  $ mori doc
  error[E0057]: expected `Int`, found `String`
    --> src/lib/coins.mori:63:26
     |
  63 | pub fn broken() -> Int { "1" }
     |                          ^^^ expected `Int`
  
  [1]

Outside a project there is still the standard library.

  $ cd ..
  $ mori doc
  mori doc: give `--std` for the standard library, or run it in a project, which has a `mori.toml`
  [1]
  $ mori doc --std
  wrote std-doc/index.html, on 8 modules
  $ ls std-doc/modules
  std.fs.html
  std.http.html
  std.json.html
  std.prelude.html
  std.random.html
  std.script.html
  std.supervisor.html
  std.time.html
  $ grep -c 'class="entry"' std-doc/modules/std.time.html
  4
