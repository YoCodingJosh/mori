`mori query callers NAME` prints each use of a function in the files under the directories it is
given, or under this one, and what it is used in (D0146). An import is no use, and neither is
the declaration.

  $ mkdir -p app/lib app/.hidden app/_build
  $ cat > app/lib/store.mori <<'MORI'
  > module Store
  > 
  > pub type Store = { items: List[String] } derive(Show)
  > 
  > pub fn Store.resolve(self, _ name: String) -> String? {
  >   self.resolve(name, or: name)
  > }
  > pub fn Store.resolve(self, _ name: String, or other: String) -> String? {
  >   if name == other { self.items.find { it == name } } else { Some(other) }
  > }
  > pub fn open_store() -> Store { Store { items: ["fern"] } }
  > MORI
  $ cat > app/main.mori <<'MORI'
  > import lib/store.{Store, open_store}
  > 
  > protocol Label { fn label(self) -> String }
  > impl Label for Store { fn label(self) -> String { "store" } }
  > impl Label for Int { fn label(self) -> String { "number" } }
  > actor Clerk: Desk {
  >   on ask(_ name: String) -> String { name }
  > }
  > protocol Desk { on ask(_ name: String) -> String }
  > 
  > fn look(_ store: Store) -> String {
  >   store.resolve("fern") ?? store.label()
  > }
  > let store = open_store()
  > print(look(store))
  > test "a clerk answers" {
  >   let clerk = spawn Clerk()
  >   assert clerk.ask("a") == "a"
  > }
  > MORI
  $ cp app/main.mori app/_build/copy.mori
  $ cp app/main.mori app/.hidden/copy.mori
  $ mori check app/main.mori

  $ mori query callers Store.resolve
  app/lib/store.mori:6:8: in `Store.resolve`
  app/main.mori:12:9: in `look`
  $ mori query callers 'Store.resolve(_:or:)' app
  app/lib/store.mori:6:8: in `Store.resolve`
  $ mori query callers store.open_store app/main.mori
  app/main.mori:14:13: in the script
  $ mori query callers Label.label app/
  app/main.mori:12:34: in `look`
  $ mori query callers Desk.ask ./app
  app/main.mori:18:16: in test `a clerk answers`
  $ mori query callers Clerk app
  app/main.mori:17:21: in test `a clerk answers`
  $ mori query callers look app/lib
  mori query callers: no function `look` is used or declared in app/lib
  [1]
  $ mori query callers clamp
  mori query callers: no function `clamp` is used or declared in .
  [1]
  $ mori query callers print nowhere
  mori query callers: cannot read nowhere: no such file or directory
  [1]

A function in the standard library is found by its name too, and so is one that nothing calls.

  $ mori query callers List.find app
  app/lib/store.mori:9:33: in `Store.resolve`
  $ echo 'fn lonely() {}' > app/lonely.mori
  $ mori query callers lonely app
  mori query callers: nothing calls `lonely`

`mori query impls PROTOCOL` prints what implements a protocol: the project's first, then the
standard library's and what the compiler makes.

  $ mori query impls Label app
  app/main.mori:4:16: impl Label: store.Store
  app/main.mori:5:16: impl Label: Int
  $ mori query impls Desk app
  app/main.mori:6:7: actor Desk: Clerk
  $ mori query impls Show app | head -2
  app/lib/store.mori:3:49: derive Show: store.Store
  stdlib/fs.mori:24:15: impl Show: fs.FsError
  $ mkdir empty
  $ mori query impls Show empty | tail -2
  built-in Show: VersionError
  built-in Show: json.Error
  $ mori query impls Sho app
  mori query impls: no protocol `Sho` is used or declared in app
  [1]
