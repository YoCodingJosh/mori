Listing a directory, files of bytes and adding to a file, in both tiers (D0169). D0161 and D0164 hold
for each: what leads outside is `Outside`, and any other failure says why.

  $ setup() {
  >   rm -rf tree away && mkdir -p tree/sub/deep tree/empty away/there
  >   echo secret > away/secret
  >   (cd tree
  >    echo b > b.txt; echo 10 > a10; echo 9 > a9; echo é > é; echo Z > Z; : > .hidden
  >    printf 'x' > "$(printf 'bad\377')"
  >    printf '\377\000\n' > raw
  >    mkfifo pipe
  >    ln -s sub folder-link; ln -s b.txt file-link; ln -s nowhere dangling; ln -s ../away out
  >    echo deep > sub/deep/file)
  > }
  $ cat > files.mori <<'MORI'
  > import std/fs.{FsError, NotFound}
  > pub fn main(env: Env) -> Result[(), FsError] {
  >   let out = env.stdio
  >   let dir = env.fs.dir("tree")
  >   for entry in dir.list(".")? { out.print("#{entry}") }
  >   out.print("#{dir.list(".")? == dir.read_only().list("sub/..")?}")
  >   for name in ["empty", "sub/", "folder-link", "folder-link/deep", "b.txt", "nothing", "", "raw/x"] {
  >     out.print("#{name}: #{dir.list(name)}")
  >   }
  >   for name in ["out", "out/there", "..", "../away", "/", "sub/../.."] {
  >     out.print("#{[name]}: #{dir.list(name)} #{dir.read_bytes(name)}")
  >   }
  >   let nul = "b.txt\u{0}x"
  >   out.print("nul: #{dir.list(nul) == Err(NotFound(nul))} #{dir.append(nul, text: "") == Err(NotFound(nul))}")
  >   out.print("raw: #{dir.read_bytes("raw")} #{dir.read("raw")}")
  >   out.print("bytes: #{dir.read_bytes("b.txt")} #{dir.read_bytes("nothing")} #{dir.read_bytes("sub")}")
  >   let big = (0..<100_000).map { UInt8.from(it % 256) }
  >   let bytes = big.fold(<<>>) { so_far, b -> <<so_far: bytes, b>> }
  >   out.print("#{dir.write("sub/image", bytes: bytes)} #{dir.read_bytes("sub/image") == Ok(bytes)}")
  >   out.print("#{dir.write("sub/image", bytes: <<1, 0, 255>>)} #{dir.read_bytes("sub/image")}")
  >   for text in ["one\n", "", "two\n"] { dir.append("journal", text: text)? }
  >   dir.append("file-link", text: "more\n")?
  >   out.print("#{dir.read("journal")} #{dir.read("b.txt")} #{dir.append("made", text: "")} #{dir.read("made")}")
  >   for name in ["out/new", "../new", "sub", "nothing/new"] {
  >     out.print("#{name}: #{dir.append(name, text: "x")} #{dir.write(name, bytes: <<1>>)}")
  >   }
  >   out.print("#{env.fs.dir("missing").list(".")} #{env.fs.dir("tree/b.txt").list(".")}")
  >   Ok(())
  > }
  > MORI
  $ mori build --check-leaks files.mori
  $ setup; mori run files.mori > run.txt; echo "[$?]"; (cd tree && find . | LC_ALL=C sort | cat -v) >> run.txt; ls away >> run.txt
  [0]
  $ setup; ./files > built.txt; echo "[$?]"; (cd tree && find . | LC_ALL=C sort | cat -v) >> built.txt; ls away >> built.txt
  [0]
  $ diff run.txt built.txt
  $ cat built.txt
  Entry { name: ".hidden", kind: File }
  Entry { name: "Z", kind: File }
  Entry { name: "a10", kind: File }
  Entry { name: "a9", kind: File }
  Entry { name: "b.txt", kind: File }
  Entry { name: "bad�", kind: File }
  Entry { name: "dangling", kind: Symlink }
  Entry { name: "empty", kind: Directory }
  Entry { name: "file-link", kind: Symlink }
  Entry { name: "folder-link", kind: Symlink }
  Entry { name: "out", kind: Symlink }
  Entry { name: "pipe", kind: Other }
  Entry { name: "raw", kind: File }
  Entry { name: "sub", kind: Directory }
  Entry { name: "é", kind: File }
  true
  empty: Ok([])
  sub/: Ok([Entry { name: "deep", kind: Directory }])
  folder-link: Ok([Entry { name: "deep", kind: Directory }])
  folder-link/deep: Ok([Entry { name: "file", kind: File }])
  b.txt: Err(could not use b.txt: not a directory)
  nothing: Err(nothing was not found)
  : Ok([Entry { name: ".hidden", kind: File }, Entry { name: "Z", kind: File }, Entry { name: "a10", kind: File }, Entry { name: "a9", kind: File }, Entry { name: "b.txt", kind: File }, Entry { name: "bad�", kind: File }, Entry { name: "dangling", kind: Symlink }, Entry { name: "empty", kind: Directory }, Entry { name: "file-link", kind: Symlink }, Entry { name: "folder-link", kind: Symlink }, Entry { name: "out", kind: Symlink }, Entry { name: "pipe", kind: Other }, Entry { name: "raw", kind: File }, Entry { name: "sub", kind: Directory }, Entry { name: "é", kind: File }])
  raw/x: Err(could not use raw/x: not a directory)
  ["out"]: Err(out is outside tree) Err(out is outside tree)
  ["out/there"]: Err(out/there is outside tree) Err(out/there is outside tree)
  [".."]: Err(.. is outside tree) Err(.. is outside tree)
  ["../away"]: Err(../away is outside tree) Err(../away is outside tree)
  ["/"]: Err(/ is outside tree) Err(/ is outside tree)
  ["sub/../.."]: Err(sub/../.. is outside tree) Err(sub/../.. is outside tree)
  nul: true true
  raw: Ok(<<255, 0, 10>>) Err(could not use raw: it is not UTF-8 text)
  bytes: Ok(<<98, 10>>) Err(nothing was not found) Err(could not use sub: is a directory)
  Ok(()) true
  Ok(()) Ok(<<1, 0, 255>>)
  Ok("one\ntwo\n") Ok("b\nmore\n") Ok(()) Ok("")
  out/new: Err(out/new is outside tree) Err(out/new is outside tree)
  ../new: Err(../new is outside tree) Err(../new is outside tree)
  sub: Err(could not use sub: is a directory) Err(could not use sub: is a directory)
  nothing/new: Err(nothing/new was not found) Err(nothing/new was not found)
  Err(. was not found) Err(could not use .: not a directory)
  .
  ./.hidden
  ./Z
  ./a10
  ./a9
  ./b.txt
  ./badM-^?
  ./dangling
  ./empty
  ./file-link
  ./folder-link
  ./journal
  ./made
  ./out
  ./pipe
  ./raw
  ./sub
  ./sub/deep
  ./sub/deep/file
  ./sub/image
  ./M-CM-)
  secret
  there

A full disk refuses what is added, and a directory that may not be read does not open. Root may read
any directory, so that is tried only as another user.

  $ mkdir shut && chmod 000 shut
  $ cat > refused.mori <<'MORI'
  > let dev = env.fs.dir("/dev")
  > print("#{dev.append("full", text: "x")} #{dev.write("full", bytes: <<1>>)}")
  > if env.args == ["user"] { print("#{env.fs.dir(".").list("shut")}") }
  > MORI
  $ mori build --check-leaks refused.mori
  $ who=$(test "$(id -u)" = 0 && echo root || echo user)
  $ for run in "mori run refused.mori" ./refused; do $run $who; done | grep -v shut
  Err(could not use full: no space left on device) Err(could not use full: no space left on device)
  Err(could not use full: no space left on device) Err(could not use full: no space left on device)
  $ for run in "mori run refused.mori" ./refused; do $run $who; done | grep -c "could not use shut: permission denied" | sed "s/^0$/$(test $who = root && echo 2)/"
  2
  $ chmod 700 shut

A program walks a tree, and a link back to its top does not send it round for ever. A handle that can
only read adds nothing.

  $ cat > walk.mori <<'MORI'
  > import std/fs.{Dir, Directory, FsError, Read}
  > fn walk(_ dir: Dir[Read], _ at: String) -> Result[List[String], FsError] {
  >   var found = []
  >   for entry in dir.list(at)? {
  >     let path = "#{at}/#{entry.name}"
  >     found.append(path)
  >     if entry.kind == Directory { found.append(all: walk(dir, path)?) }
  >   }
  >   Ok(found)
  > }
  > print("#{walk(env.fs.dir("loop").read_only(), ".")}")
  > MORI
  $ mkdir -p loop/a/b && ln -s ../.. loop/a/b/top && : > loop/a/leaf
  $ mori build --check-leaks walk.mori
  $ mori run walk.mori && ./walk
  Ok(["./a", "./a/b", "./a/b/top", "./a/leaf"])
  Ok(["./a", "./a/b", "./a/b/top", "./a/leaf"])
  $ printf 'env.fs.dir(".").read_only().append("x", text: "y")\n' > reader.mori
  $ mori check reader.mori
  error[E0083]: `fs.Dir[fs.Read]` has no method `append`
   --> reader.mori:1:29
    |
  1 | env.fs.dir(".").read_only().append("x", text: "y")
    |                             ^^^^^^
    = note: `append` is a method of `fs.Dir[fs.ReadWrite]` only
  
  [1]
