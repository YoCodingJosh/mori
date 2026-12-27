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

A write that fails says so, and why, however little it wrote (D0161). Linux's /dev/full refuses
every byte, as a full disk does, but only once the text leaves the program's own buffer. A
missing file is still `NotFound`, and anything else the system refuses is `Failed`.

  $ mkdir -p refused/folder
  $ echo hidden > refused/locked && chmod 000 refused/locked
  $ cat > failures.mori <<'MORI'
  > import std/fs.{NotFound}
  > let dev = env.fs.dir("/dev")
  > print("small: #{dev.write("full", text: "x")}")
  > print("large: #{dev.write("full", text: "x".repeat(300_000))}")
  > let dir = env.fs.dir("refused")
  > print("folder: #{dir.read("folder")} #{dir.write("folder", text: "x")}")
  > print("under a file: #{dir.read("locked/x")} #{env.fs.dir("refused/locked/x").create()}")
  > print("missing: #{dir.read("missing") == Err(NotFound("missing"))}")
  > MORI
  $ mori build --check-leaks failures.mori
  $ mori run failures.mori > run.txt
  $ ./failures > built.txt
  $ diff run.txt built.txt
  $ cat built.txt
  small: Err(could not use full: no space left on device)
  large: Err(could not use full: no space left on device)
  folder: Err(could not use folder: is a directory) Err(could not use folder: is a directory)
  under a file: Err(could not use locked/x: not a directory) Err(could not use refused/locked/x: not a directory)
  missing: true

A file that may not be read. Root may read any file, so this is tried only as another user.

  $ cat > locked.mori <<'MORI'
  > import std/fs.{Failed}
  > let dir = env.fs.dir("refused")
  > print("#{dir.read("locked") == Err(Failed("locked", why: "permission denied"))}")
  > MORI
  $ mori build --check-leaks locked.mori
  $ if [ "$(id -u)" = 0 ]; then echo true; echo true; else mori run locked.mori; ./locked; fi
  true
  true

A name that leads outside the directory gets the same answer whether or not something is there, so
a handle says nothing about what is beyond it (D0161). `create` fails when a file is in the way.

  $ mkdir -p yard/fence yard/folder && echo secret > yard/file && chmod 000 yard/file
  $ cat > beyond.mori <<'MORI'
  > import std/fs.{Outside}
  > let dir = env.fs.dir("yard/fence")
  > for name in ["../file", "../folder", "../missing", "../missing/x", "../file/x", "/etc", "/missing"] {
  >   let outside = Outside(name, dir: "yard/fence")
  >   print("#{name}: #{dir.read(name) == Err(outside)} #{dir.write(name, text: "") == Err(outside)}")
  > }
  > print("#{env.fs.dir("yard/file").create()} #{env.fs.dir("yard/file/x").create()}")
  > print("#{env.fs.dir("yard/folder").create()} #{env.fs.dir("yard/new/deep/").create()}")
  > MORI
  $ mori build --check-leaks beyond.mori
  $ mori run beyond.mori > run.txt
  $ rm -r yard/new
  $ ./beyond > built.txt
  $ diff run.txt built.txt
  $ cat built.txt
  ../file: true true
  ../folder: true true
  ../missing: true true
  ../missing/x: true true
  ../file/x: true true
  /etc: true true
  /missing: true true
  Err(could not use yard/file: not a directory) Err(could not use yard/file/x: not a directory)
  Ok(()) Ok(())

A handle follows a symlink while it stays inside the directory, and refuses one that leads out
whether or not anything is there (D0164). `..` after a link goes up from where the link led.

  $ setup() {
  >   rm -rf tree && mkdir -p tree/home/sub/deep tree/away
  >   echo secret > tree/away/secret
  >   echo top > tree/home/top && echo sub > tree/home/sub/file && echo deep > tree/home/sub/deep/file
  >   (cd tree/home
  >     ln -s sub/deep dir-in; ln -s sub/file file-in; ln -s file-in link-to-link; ln -s ../top sub/up
  >     ln -s ../away dir-out; ln -s ../away/secret file-out; ln -s ../away/missing gone-out
  >     ln -s file-out link-to-out; ln -s dir-in/../../../away/secret roundabout
  >     ln -s "$PWD/top" absolute; ln -s /nowhere absolute-gone
  >     ln -s new-file dangling; ln -s loop loop)
  >   ln -s home tree/home-link
  > }
  $ cat > links.mori <<'MORI'
  > import std/fs.{Outside}
  > let dir = env.fs.dir("tree/home-link")
  > print("inside")
  > for name in ["top", "dir-in/file", "dir-in/../file", "file-in", "link-to-link", "sub/up"] {
  >   print("  #{name}: #{dir.read(name)} #{dir.write(name, text: name)} #{dir.read(name)}")
  > }
  > print("outside")
  > for name in [
  >   "dir-out/secret",
  >   "dir-out/missing",
  >   "dir-out/../top",
  >   "dir-out/",
  >   "file-out",
  >   "gone-out",
  >   "link-to-out",
  >   "roundabout",
  >   "absolute",
  >   "absolute-gone",
  > ] {
  >   let outside = Outside(name, dir: "tree/home-link")
  >   print("  #{name}: #{dir.read(name) == Err(outside)} #{dir.write(name, text: "x") == Err(outside)}")
  > }
  > print("others")
  > for name in ["dangling", "loop", "dir-in", "dir-in/", "file-in/", "file-in/x", "missing/../top", "."] {
  >   print("  #{name}: #{dir.read(name)} #{dir.write(name, text: "made")}")
  > }
  > print("made: #{dir.read("new-file")}")
  > MORI
  $ mori build --check-leaks links.mori
  $ setup; mori run links.mori > run.txt; ls tree/away >> run.txt; cat tree/away/secret >> run.txt
  $ setup; ./links > built.txt; ls tree/away >> built.txt; cat tree/away/secret >> built.txt
  $ diff run.txt built.txt
  $ cat built.txt
  inside
    top: Ok("top\n") Ok(()) Ok("top")
    dir-in/file: Ok("deep\n") Ok(()) Ok("dir-in/file")
    dir-in/../file: Ok("sub\n") Ok(()) Ok("dir-in/../file")
    file-in: Ok("dir-in/../file") Ok(()) Ok("file-in")
    link-to-link: Ok("file-in") Ok(()) Ok("link-to-link")
    sub/up: Ok("top") Ok(()) Ok("sub/up")
  outside
    dir-out/secret: true true
    dir-out/missing: true true
    dir-out/../top: true true
    dir-out/: true true
    file-out: true true
    gone-out: true true
    link-to-out: true true
    roundabout: true true
    absolute: true true
    absolute-gone: true true
  others
    dangling: Err(dangling was not found) Ok(())
    loop: Err(could not use loop: too many levels of symbolic links) Err(could not use loop: too many levels of symbolic links)
    dir-in: Err(could not use dir-in: is a directory) Err(could not use dir-in: is a directory)
    dir-in/: Err(could not use dir-in/: is a directory) Err(could not use dir-in/: is a directory)
    file-in/: Err(could not use file-in/: not a directory) Err(could not use file-in/: not a directory)
    file-in/x: Err(could not use file-in/x: not a directory) Err(could not use file-in/x: not a directory)
    missing/../top: Err(missing/../top was not found) Err(missing/../top was not found)
    .: Err(could not use .: is a directory) Err(could not use .: is a directory)
  made: Ok("made")
  secret
  secret
