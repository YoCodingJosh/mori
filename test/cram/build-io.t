A built main sees its arguments, standard input and environment. A directory handle
checks the whole path before touching the disk (D0063). The writable handle keeps its
rights after making a read-only view. File contents may include NULs.

  $ cat > files.mori <<'MORI'
  > import std/fs.{FsError}
  > pub fn main(env: Env) -> Result[(), FsError] {
  >   let out = env.stdio
  >   out.print("#{env.args} #{env.vars.get("GREETING")} #{env.vars.get("EMPTY")} #{env.vars.get("MISSING")}")
  >   let dir = env.fs.dir("notes/#{env.args[0]}")
  >   let view = dir.read_only()
  >   let missing = view.read("today")
  >   dir.create()?
  >   dir.create()?
  >   env.fs.dir("notes/#{env.args[0]}/sub").create()?
  >   let text = out.read_all()
  >   out.print("#{out.lines()}")
  >   dir.write("today", text: "replace me")?
  >   dir.write("sub//./../today", text: text)?
  >   out.print("#{view.read("today")} #{missing}")
  >   out.print("#{view.read("/absolute")} #{view.read("sub/../../secret")}")
  >   out.print("#{dir.write("../secret", text: "changed")} #{dir.write("absent/file", text: "")}")
  >   Ok(())
  > }
  > MORI
  $ mori build --check-leaks files.mori
  $ mkdir -p run/notes built/notes
  $ echo secret > run/notes/secret
  $ echo secret > built/notes/secret
  $ printf 'hé\000llo\r\n' > input
  $ mori=$(command -v mori)
  $ (cd run && env -i PATH="$PATH" GREETING=hello EMPTY= "$mori" run ../files.mori 2026 "a b") < input > run.txt
  $ (cd built && env -i PATH="$PATH" GREETING=hello EMPTY= ../files 2026 "a b") < input > built.txt
  $ cat built.txt
  ["2026", "a b"] Some("hello") Some("") None
  ["hé\u{0}llo"]
  Ok("hé\u{0}llo\r\n") Err(today was not found)
  Err(/absolute is outside notes/2026) Err(sub/../../secret is outside notes/2026)
  Err(../secret is outside notes/2026) Err(absent/file was not found)
  $ diff run.txt built.txt
  $ cmp input built/notes/2026/today
  $ cat built/notes/secret
  secret

Standard input survives concatenation and an actor call unchanged. Cross the
first buffer boundary with a NUL and a CRLF in the text, then try empty input.

  $ cat > reuse.mori <<'MORI'
  > actor Reader {
  >   on append_bang(_ text: String) -> String { "#{text}!" }
  > }
  > let reader = spawn Reader()
  > let extended = "#{stdin.read_all()}!"
  > let again = stdin.read_all()
  > let sent = reader.append_bang(again)
  > print("#{again.length()} #{extended == sent} #{stdin.lines() == again.lines()}")
  > print("#{stdin.read_all() == again} #{again.take(7).lines()}")
  > MORI
  $ printf '%4096s' '' >> input
  $ mori build --check-leaks reuse.mori
  $ mori run reuse.mori < input > run.txt
  $ ./reuse < input > built.txt && cat built.txt
  4104 true true
  true ["hé\u{0}llo"]
  $ diff run.txt built.txt
  $ ./reuse < /dev/null
  0 true true
  true []
