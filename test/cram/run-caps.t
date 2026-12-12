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
