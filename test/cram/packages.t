Packages (D0149): `mori add` takes one from a folder or a git repository, and `mori.lock` says
exactly which a project has.

  $ export GIT_AUTHOR_NAME=a GIT_AUTHOR_EMAIL=a@example.com GIT_COMMITTER_NAME=a
  $ export GIT_COMMITTER_EMAIL=a@example.com GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
  $ release() { # DIRECTORY VERSION
  >   (cd "$1" && { [ -d .git ] || git init -q .; } && sed -i.old "s/^version = .*/version = \"$2\"/" mori.toml &&
  >     rm mori.toml.old && git add -A && git commit -q -m "$2" && git tag "v$2")
  > }
  $ hashes() { sed -E 's/"[0-9a-f]{40,64}"/"COMMIT"/; s/blake2b-256:[0-9a-f]{64}/HASH/; s/commit [0-9a-f]{40,64}/commit COMMIT/; s/gives [0-9a-f]{40,64}/gives COMMIT/' | sed "s|$PWD|PWD|; s|$ROOT|ROOT|"; }
  $ ROOT=$PWD

A package in a repository, whose own `util` is no other package's, and one in a folder.

  $ mkdir -p shapes/src/lib colors/src
  $ cat > shapes/mori.toml <<'TOML'
  > [package]
  > name = "shapes"
  > version = "1.0.0"
  > TOML
  $ cat > shapes/src/lib/util.mori <<'MORI'
  > module Util
  > 
  > pub fn name() -> String { "shapes" }
  > MORI
  $ cat > shapes/src/circle.mori <<'MORI'
  > module Circle
  > 
  > import lib/util
  > 
  > pub type Circle = { radius: Float } derive(Show)
  > pub protocol Area { fn area(self) -> Float }
  > impl Area for Circle { fn area(self) -> Float { 3.0 * self.radius * self.radius } }
  > pub fn made_by() -> String { util.name() }
  > fn secret() -> Int { 1 }
  > MORI
  $ echo 'print("not part of the package")' > shapes/notes.mori
  $ release shapes 1.0.0
  $ release shapes 1.2.0
  $ cat > colors/mori.toml <<'TOML'
  > [package]
  > name = "colors"
  > version = "0.3.0"
  > TOML
  $ cat > colors/src/util.mori <<'MORI'
  > module Util
  > 
  > pub type Color = | Red | Green derive(Show)
  > pub fn name() -> String { "colors" }
  > MORI

  $ mori new forest
  made forest; `cd forest`, then `mori run`
  $ cd forest
  $ mori add file://$ROOT/shapes 1.0.0
  added shapes 1.0.0
  $ mori add ../colors
  added colors 0.3.0
  $ hashes < mori.toml
  [package]
  name = "forest"
  version = "0.1.0"
  
  [dependencies]
  shapes = { git = "file://ROOT/shapes", version = "1.0.0" }
  colors = { path = "../colors" }
  $ hashes < mori.lock
  # `mori add` writes this file. Commit it, so that everyone gets these exact packages.
  
  [colors]
  version = "0.3.0"
  path = "../colors"
  
  [shapes]
  version = "1.0.0"
  git = "file://ROOT/shapes"
  commit = "COMMIT"
  hash = "HASH"
  $ (cd .mori && find . -type f | sort)
  ./.gitignore
  ./packages/shapes/mori.toml
  ./packages/shapes/src/circle.mori
  ./packages/shapes/src/lib/util.mori
  $ git init -q . && git status --short --untracked-files=all
  ?? .gitignore
  ?? mori.lock
  ?? mori.toml
  ?? src/main.mori

With the repository gone, and so nothing to download from, the project works.

  $ mv ../shapes ../gone
  $ mkdir src/lib
  $ cat > src/lib/util.mori <<'MORI'
  > module Util
  > 
  > pub fn name() -> String { "forest" }
  > MORI
  $ cat > src/lib/tree.mori <<'MORI'
  > module Tree
  > 
  > import lib/util
  > import shapes/circle.{Area, Circle}
  > 
  > pub type Tree = { trunk: Circle }
  > impl Area for Tree { fn area(self) -> Float { self.trunk.area() } }
  > pub fn planted_by() -> String { util.name() }
  > MORI
  $ cat > src/main.mori <<'MORI'
  > module Main
  > 
  > import colors/util
  > import lib/tree.{Tree, planted_by}
  > import shapes/circle.{Area, Circle, made_by}
  > 
  > pub fn main(env: Env) -> Result[(), String] {
  >   let tree = Tree { trunk: Circle { radius: 2.0 } }
  >   env.stdio.print("#{tree.area()} #{planted_by()} #{made_by()} #{util.name()} #{util.Red}")
  >   Ok(())
  > }
  > 
  > test "a tree is as wide as its trunk" {
  >   assert Tree { trunk: Circle { radius: 1.0 } }.area() == Circle { radius: 1.0 }.area()
  > }
  > MORI
  $ mori check
  $ mori run
  12.0 forest shapes colors Red
  $ mori test
  src/main.mori
  test "a tree is as wide as its trunk" ... ok
  1 passed, 0 failed
  $ mori build && ./forest
  12.0 forest shapes colors Red
  $ mori add
  every package is installed
  $ (cd src/lib && mori check tree.mori)

A package's private names, its missing modules, and what it owns.

  $ cat > src/wrong.mori <<'MORI'
  > module Wrong
  > 
  > import colors/util.{Color}
  > import shapes/circle.{Area, Circle, secret}
  > import shapes/square
  > import shape/circle
  > 
  > impl Area for Color { fn area(self) -> Float { 0.0 } }
  > MORI
  $ mori check src/wrong.mori
  error[E0045]: `secret` is private to `shapes/circle`
   --> src/wrong.mori:4:37
    |
  4 | import shapes/circle.{Area, Circle, secret}
    |                                     ^^^^^^
    = note: only `pub` names can be used outside `shapes/circle`
  
  error[E0043]: there is no module `shapes/square`
   --> src/wrong.mori:5:8
    |
  5 | import shapes/square
    |        ^^^^^^^^^^^^^
    = note: looked for .mori/packages/shapes/src/square.mori
  
  error[E0043]: there is no module `shape/circle`
   --> src/wrong.mori:6:8
    |
  6 | import shape/circle
    |        ^^^^^^^^^^^^
    = note: looked for src/shape/circle.mori
  
  [1]
  $ cat > src/wrong.mori <<'MORI'
  > module Wrong
  > 
  > import colors/util.{Color}
  > import shapes/circle.{Area, Circle}
  > 
  > impl Area for Color { fn area(self) -> Float { 0.0 } }
  > impl Show for Circle { fn show(self) -> String { "round" } }
  > MORI
  $ mori check src/wrong.mori
  error[E0080]: this package owns neither `Area` nor `util.Color`
   --> src/wrong.mori:6:15
    |
  6 | impl Area for Color { fn area(self) -> Float { 0.0 } }
    |               ^^^^^
    = note: an `impl` belongs to the package that defines its protocol or its type, so two packages cannot both implement one protocol for one type
  
  error[E0080]: this package owns neither `Show` nor `circle.Circle`
   --> src/wrong.mori:7:15
    |
  7 | impl Show for Circle { fn show(self) -> String { "round" } }
    |               ^^^^^^
    = note: an `impl` belongs to the package that defines its protocol or its type, so two packages cannot both implement one protocol for one type
  
  [1]
  $ rm src/wrong.mori

A package whose files were changed is refused, wherever they are read.

  $ chmod u+w .mori/packages/shapes/src/circle.mori
  $ echo '// changed' >> .mori/packages/shapes/src/circle.mori
  $ mori check
  error[E0124]: the files of the package `shapes` were changed
   --> src/main.mori:5:8
    |
  5 | import shapes/circle.{Area, Circle, made_by}
    |        ^^^^^^
    = note: .mori/packages/shapes does not have the hash in `mori.lock`
    = note: to change a package, copy it and depend on the folder
    = note: `mori add` installs what `mori.toml` lists
  
  error[E0042]: unknown type `Circle`
   --> src/main.mori:8:28
    |
  8 |   let tree = Tree { trunk: Circle { radius: 2.0 } }
    |                            ^^^^^^
  
  error[E0041]: unknown name `made_by`
   --> src/main.mori:9:53
    |
  9 |   env.stdio.print("#{tree.area()} #{planted_by()} #{made_by()} #{util.name()} #{util.Red}")
    |                                                     ^^^^^^^
  
  error[E0042]: unknown type `Circle`
    --> src/main.mori:14:24
     |
  14 |   assert Tree { trunk: Circle { radius: 1.0 } }.area() == Circle { radius: 1.0 }.area()
     |                        ^^^^^^
  
  error[E0042]: unknown type `Circle`
    --> src/main.mori:14:59
     |
  14 |   assert Tree { trunk: Circle { radius: 1.0 } }.area() == Circle { radius: 1.0 }.area()
     |                                                           ^^^^^^
  
  error[E0124]: the files of the package `shapes` were changed
   --> src/lib/tree.mori:4:8
    |
  4 | import shapes/circle.{Area, Circle}
    |        ^^^^^^
    = note: .mori/packages/shapes does not have the hash in `mori.lock`
    = note: to change a package, copy it and depend on the folder
    = note: `mori add` installs what `mori.toml` lists
  
  error[E0042]: unknown type `Circle`
   --> src/lib/tree.mori:6:26
    |
  6 | pub type Tree = { trunk: Circle }
    |                          ^^^^^^
  
  error[E0042]: unknown type `Area`
   --> src/lib/tree.mori:7:6
    |
  7 | impl Area for Tree { fn area(self) -> Float { self.trunk.area() } }
    |      ^^^^
  
  [1]
  $ mori run 2>&1 | head -1
  error[E0124]: the files of the package `shapes` were changed
  $ mori add 2>&1 | head -1
  mori add: git could not read the repository
  $ mv ../gone ../shapes
  $ mori add
  every package is installed
  $ mori run
  12.0 forest shapes colors Red

A clone of the project has the lock and not the packages.

  $ rm -r .mori
  $ mori check src/lib/tree.mori
  error[E0124]: the package `shapes` is not installed
   --> src/lib/tree.mori:4:8
    |
  4 | import shapes/circle.{Area, Circle}
    |        ^^^^^^
    = note: `mori add` installs what `mori.toml` lists
  
  error[E0042]: unknown type `Circle`
   --> src/lib/tree.mori:6:26
    |
  6 | pub type Tree = { trunk: Circle }
    |                          ^^^^^^
  
  error[E0042]: unknown type `Area`
   --> src/lib/tree.mori:7:6
    |
  7 | impl Area for Tree { fn area(self) -> Float { self.trunk.area() } }
    |      ^^^^
  
  [1]
  $ mori add
  every package is installed
  $ mori run
  12.0 forest shapes colors Red

A repository that now gives something else for a version is refused.

  $ rm -r .mori
  $ (cd ../shapes && git checkout -q v1.0.0 && echo '// moved' >> src/circle.mori && git commit -q -a -m moved && git tag -f v1.0.0 > /dev/null && git checkout -q - 2> /dev/null)
  $ mori add 2>&1 | hashes
  mori add: refused `shapes` 1.0.0: it is not the package that `mori.lock` has
    the lock has commit COMMIT, and the repository now gives COMMIT
  $ (cd ../shapes && git tag -f v1.0.0 v1.0.0~1 > /dev/null)
  $ mori add
  every package is installed

The newest version is the default, and a folder of the package's name is an error.

  $ mori add file://$ROOT/shapes
  changed shapes 1.0.0 to 1.2.0
  $ mori add file://$ROOT/shapes 1.1.0 2>&1 | hashes
  mori add: file://ROOT/shapes has no version 1.1.0: it has 1.2.0, 1.0.0
  $ mkdir src/shapes
  $ mori check src/lib/tree.mori
  error[E0125]: `shapes` is a package and a folder in `src/`
   --> src/lib/tree.mori:4:8
    |
  4 | import shapes/circle.{Area, Circle}
    |        ^^^^^^
    = note: an import could mean either, so rename the folder
  
  error[E0042]: unknown type `Circle`
   --> src/lib/tree.mori:6:26
    |
  6 | pub type Tree = { trunk: Circle }
    |                          ^^^^^^
  
  error[E0042]: unknown type `Area`
   --> src/lib/tree.mori:7:6
    |
  7 | impl Area for Tree { fn area(self) -> Float { self.trunk.area() } }
    |      ^^^^
  
  [1]
  $ mori add
  mori add: this project has a folder `src/shapes`, which imports could not tell from the package `shapes`
  [1]
  $ rmdir src/shapes

When two packages need different versions of a third, both get the lowest that suits both. A
newer release changes nothing.

  $ cd ..
  $ for name in left:1.0.0 right:1.2.0; do
  >   mkdir -p ${name%:*}/src
  >   printf '[package]\nname = "%s"\nversion = "1.0.0"\n\n[dependencies]\nshapes = { git = "file://%s/shapes", version = "%s" }\n' ${name%:*} $ROOT ${name#*:} > ${name%:*}/mori.toml
  >   printf 'module Made\n\nimport shapes/circle\n\npub fn made() -> String { circle.made_by() }\n' > ${name%:*}/src/made.mori
  > done
  $ sed -i.old 's/^version.*/version = "1.3.0"/' shapes/mori.toml && rm shapes/mori.toml.old && release shapes 1.3.0
  $ mori new both
  made both; `cd both`, then `mori run`
  $ cd both
  $ mori add ../left
  added left 1.0.0
  added shapes 1.0.0
  $ mori add ../right
  added right 1.0.0
  changed shapes 1.0.0 to 1.2.0
  $ grep -A1 '^.shapes' mori.lock
  [shapes]
  version = "1.2.0"
  $ printf 'import left/made\nprint(made.made())\n' > src/main.mori
  $ mori run
  shapes
  $ cd ..

One name is one package, of one major version.

  $ release shapes 2.0.0
  $ (cd both && mori add file://$ROOT/shapes 2>&1 | hashes; cat mori.toml)
  mori add: `left` needs `shapes` 1.2.0 and `both` needs 2.0.0: Mori cannot use two major versions of one package yet
  [package]
  name = "both"
  version = "0.1.0"
  
  [dependencies]
  left = { path = "../left" }
  right = { path = "../right" }
  $ cp -r colors impostor && sed -i.old 's/"colors"/"shapes"/' impostor/mori.toml
  $ (cd both && mori add ../impostor 2>&1 | hashes)
  mori add: two packages are called `shapes`:
    file://ROOT/shapes, which `left` lists
    the folder ../impostor, which `both` lists

A package says whether it calls C or has `unsafe` code, and `mori add` asks before installing one
that does. Undeclared, it is refused.

  $ mkdir -p clock/src
  $ printf '[package]\nname = "clock"\nversion = "1.0.0"\n' > clock/mori.toml
  $ cat > clock/src/clock.mori <<'MORI'
  > module Clock
  > 
  > extern "C" {
  >   fn abs(n: CInt) -> CInt
  > }
  > pub fn size(_ n: Int) -> Int { unsafe { abs(CInt.from(n)).to_int() } }
  > MORI
  $ release clock 1.0.0
  $ mori check clock/src/clock.mori
  error[E0126]: `mori.toml` does not say that this package calls C
   --> clock/src/clock.mori:3:1
    |
  3 | extern "C" {
    | ^^^^^^
    = note: under `[package]`, `uses = ["ffi"]` says so, and `mori add` asks before it installs such a package (D0149)
  
  error[E0126]: `mori.toml` does not say that this package has `unsafe` code
   --> clock/src/clock.mori:6:32
    |
  6 | pub fn size(_ n: Int) -> Int { unsafe { abs(CInt.from(n)).to_int() } }
    |                                ^^^^^^
    = note: under `[package]`, `uses = ["unsafe"]` says so, and `mori add` asks before it installs such a package (D0149)
  
  [1]
  $ cd forest
  $ mori add file://$ROOT/clock 2>&1 | hashes
  mori add: file://ROOT/clock at 1.0.0 uses "ffi" at src/clock.mori:3, which its `mori.toml` does not say
  $ sed -i.old 's/^version.*/&\nuses = ["unsafe", "ffi"]/' ../clock/mori.toml && rm ../clock/mori.toml.old && release ../clock 1.1.0
  $ mori check ../clock/src/clock.mori
  $ echo n | mori add file://$ROOT/clock 2>&1 | hashes
  `clock` 1.1.0, from file://ROOT/clock, calls C ("ffi") and has "unsafe" code.
  Mori cannot limit what such code does. Install it? [y/N] 
  mori add: nothing was added
  $ grep -c clock mori.toml mori.lock
  mori.toml:0
  mori.lock:0
  [1]
  $ echo y | mori add file://$ROOT/clock 2>&1 | hashes
  `clock` 1.1.0, from file://ROOT/clock, calls C ("ffi") and has "unsafe" code.
  Mori cannot limit what such code does. Install it? [y/N] 
  added clock 1.1.0
  $ mori add
  every package is installed
  $ grep uses mori.lock
  uses = ["ffi", "unsafe"]
  $ printf 'import clock/clock\nprint("#{clock.size(-3)}")\n' > src/size.mori
  $ mori run src/size.mori
  3
  $ mori build src/size.mori && ./size && rm src/size.mori size
  3

A folder's package is read as it is now, so what it comes to need is agreed to again.

  $ sed -i.old 's/^version.*/&\nuses = ["unsafe"]/' ../colors/mori.toml
  $ mori check
  error[E0124]: the package `colors` has changed what it needs
   --> src/main.mori:3:8
    |
  3 | import colors/util
    |        ^^^^^^
    = note: its `mori.toml` does not agree with `mori.lock`
    = note: `mori add` installs what `mori.toml` lists
  
  error[E0041]: unknown name `util`
   --> src/main.mori:9:66
    |
  9 |   env.stdio.print("#{tree.area()} #{planted_by()} #{made_by()} #{util.name()} #{util.Red}")
    |                                                                  ^^^^
  
  error[E0041]: unknown name `util`
   --> src/main.mori:9:81
    |
  9 |   env.stdio.print("#{tree.area()} #{planted_by()} #{made_by()} #{util.name()} #{util.Red}")
    |                                                                                 ^^^^
  
  [1]
  $ echo y | mori add
  `colors` 0.3.0, from the folder ../colors, has "unsafe" code.
  Mori cannot limit what such code does. Install it? [y/N] 
  every package is installed
  $ mori check

What is taken out of `mori.toml` is removed.

  $ grep -v clock mori.toml > new && mv new mori.toml
  $ mori add
  removed clock
  $ ls .mori/packages
  shapes

What cannot be added changes nothing.

  $ cp mori.toml before
  $ mori add ../nowhere
  mori add: ../nowhere is no folder here, and no address of a repository: it should start with `https://`, `ssh://`, `file:///` or `git@host:`
  [1]
  $ mori add http://example.com/shapes
  mori add: http://example.com/shapes is no folder here, and no address of a repository: it should start with `https://`, `ssh://`, `file:///` or `git@host:`
  [1]
  $ mori add https://me:secret@example.com/shapes
  mori add: https://me:secret@example.com/shapes is no folder here, and no address of a repository: it has a user or password in it, which `mori.toml` would show to everyone
  [1]
  $ mori add 'ext::sh -c true'
  mori add: ext::sh -c true is no folder here, and no address of a repository: it has a space or another character no address has
  [1]
  $ mori add --  --upload-pack=true
  mori add: --upload-pack=true is no folder here, and no address of a repository: it should start with `https://`, `ssh://`, `file:///` or `git@host:`
  [1]
  $ mori add file:///nowhere/at/all 2>&1 | head -1
  mori add: git could not read the repository
  $ mori add .
  mori add: . is this project
  [1]
  $ mkdir ../empty && mori add ../empty
  mori add: ../empty has no `mori.toml`, so it is not a package
  [1]
  $ mori add ../colors 1.0.0
  mori add: a folder has no versions to choose from
  [1]
  $ cmp mori.toml before && ls .mori
  packages
  $ cd .. && mori add colors
  mori add: run it in a project, which has a `mori.toml`
  [1]

A repository's links are not followed, and its other files are left out.

  $ mkdir -p linked/src && printf '[package]\nname = "linked"\nversion = "1.0.0"\n' > linked/mori.toml
  $ ln -s /etc/passwd linked/src/passwd.mori
  $ release linked 1.0.0
  $ (cd forest && mori add file://$ROOT/linked)
  mori add: src/passwd.mori in the repository is a link, not a file
  [1]

Mistakes in what a project lists.

  $ mori new wrong > /dev/null
  $ cat >> wrong/mori.toml <<'TOML'
  > uses = ["net"]
  > 
  > [dependencies]
  > wrong = { path = "." }
  > a = "1.0.0"
  > b = { git = "http://example.com/b", version = "one" }
  > c = { git = "https://example.com/c" }
  > d = { path = "../d", version = "1.0.0" }
  > e = {}
  > TOML
  $ (cd wrong && mori add)
  error[E0123]: a package cannot use `net`
   --> mori.toml:4:9
    |
  4 | uses = ["net"]
    |         ^^^^^
    = note: `uses` may have "ffi", for code that calls C, and "unsafe"
  
  error[E0123]: this is not a source of a package
   --> mori.toml:8:5
    |
  8 | a = "1.0.0"
    |     ^^^^^^^
    = note: a package comes from a repository, `{ git = "https://...", version = "1.2.0" }`, or from a folder, `{ path = "../shapes" }`
  
  error[E0123]: this is not an address of a repository
   --> mori.toml:9:13
    |
  9 | b = { git = "http://example.com/b", version = "one" }
    |             ^^^^^^^^^^^^^^^^^^^^^^
    = note: it should start with `https://`, `ssh://`, `file:///` or `git@host:`
  
  error[E0123]: `one` is not a version
   --> mori.toml:9:47
    |
  9 | b = { git = "http://example.com/b", version = "one" }
    |                                               ^^^^^
    = note: a version is three numbers, as `1.2.0`
  
  error[E0123]: this package has no `version`
    --> mori.toml:10:5
     |
  10 | c = { git = "https://example.com/c" }
     |     ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^
  
  error[E0123]: `mori.toml` has no key `version`
    --> mori.toml:11:22
     |
  11 | d = { path = "../d", version = "1.0.0" }
     |                      ^^^^^^^
     = note: it may have `path`
  
  error[E0123]: this package has no source
    --> mori.toml:12:5
     |
  12 | e = {}
     |     ^^
     = note: a package comes from a repository, `{ git = "https://...", version = "1.2.0" }`, or from a folder, `{ path = "../shapes" }`
  
  [1]
