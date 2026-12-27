A directory handle reaches only its directory (D0063): a name that leads outside it fails
with `Outside` before anything is read. `create` makes the missing parents.

  $ cat > files.mori <<'MORI'
  > import std/fs.{FsError, NotFound}
  > pub fn main(env: Env) -> Result[(), FsError] {
  >   let notes = env.fs.dir("notes/2026")
  >   notes.create()?
  >   notes.write("today.txt", text: "water the ferns\n")?
  >   let view = notes.read_only()
  >   let today = view.read("today.txt")?
  >   env.stdio.print(today.trim())
  >   match view.read("missing.txt") {
  >     Err(NotFound(name)) -> env.stdio.print("no #{name}")
  >     _ -> env.stdio.print("found a missing file")
  >   }
  >   match view.read("../../secret.txt") {
  >     Err(error) -> env.stdio.print("refused: #{error}")
  >     Ok(_) -> env.stdio.print("read outside")
  >   }
  >   Ok(())
  > }
  > MORI
  $ echo "hidden" > secret.txt
  $ mori run files.mori
  water the ferns
  no missing.txt
  refused: ../../secret.txt is outside notes/2026
  $ cat notes/2026/today.txt
  water the ferns

A `Dir[Read]` can read but not change the disk: `create` and `write` belong to `Dir`, which
is `Dir[ReadWrite]` (D0063).

  $ cat > narrow.mori <<'MORI'
  > import std/fs.{Dir, Read, FsError}
  > fn load(dir: Dir[Read]) -> Result[String, FsError] {
  >   dir.create()?
  >   dir.write("today.txt", text: "")?
  >   dir.read("today.txt")
  > }
  > MORI
  $ mori check narrow.mori
  error[E0083]: `fs.Dir[fs.Read]` has no method `create`
   --> narrow.mori:3:7
    |
  3 |   dir.create()?
    |       ^^^^^^
    = note: `create` is a method of `fs.Dir[fs.ReadWrite]` only
  
  error[E0083]: `fs.Dir[fs.Read]` has no method `write`
   --> narrow.mori:4:7
    |
  4 |   dir.write("today.txt", text: "")?
    |       ^^^^^
    = note: `write` is a method of `fs.Dir[fs.ReadWrite]` only
  
  [1]

`env.random` draws strings from an alphabet. Each run differs, so this checks their
length and characters.

  $ cat > token.mori <<'MORI'
  > module Token
  > 
  > import std/random.{UrlSafe}
  > 
  > pub fn main(env: Env) -> Result[(), String] {
  >   let a = env.random.string(length: 12, from: UrlSafe)
  >   let b = env.random.string(length: 12, from: UrlSafe)
  >   env.stdio.print("#{a.length()} #{a =~ /^[A-Za-z0-9_-]+$/} #{a != b}")
  >   Ok(())
  > }
  > MORI
  $ mori run token.mori
  12 true true
  $ mori build token.mori && ./token
  12 true true

The bytes are the system's own, not numbers worked out from a seed (D0169): a built program asks for
them again once it has used a block of 256, which makes 320 characters.

  $ cat > many.mori <<'MORI'
  > import std/random.{UrlSafe}
  > let codes = (0..<2_000).map { _ -> env.random.string(length: 22, from: UrlSafe) }
  > print("#{codes.group_by { it }.length()}")
  > let letters = codes.join("").chars().group_by { it }
  > print("#{letters.length()} #{letters.values().all { it.length() > 500 && it.length() < 900 }}")
  > MORI
  $ mori run many.mori
  2000
  64 true
  $ mori build many.mori && ./many
  2000
  64 true

`env.clock` reads the time and sleeps, and `env.vars` reads environment variables.

  $ cat > clock.mori <<'MORI'
  > module Clock
  > 
  > pub fn main(env: Env) -> Result[(), String] {
  >   let start = env.clock.now()
  >   env.clock.sleep(for: 20ms)
  >   let waited = env.clock.now() - start
  >   env.stdio.print("#{waited >= 20ms} #{env.vars.get("GREETING") ?? "none"} #{env.vars.get("MISSING") ?? "none"}")
  >   env.stdio.print("#{"2500ms".to_duration()} #{"1.5s".to_duration()} #{"soon".to_duration()}")
  >   Ok(())
  > }
  > MORI
  $ GREETING=hello mori run clock.mori
  true hello none
  Some(2500ms) Some(1500ms) None
