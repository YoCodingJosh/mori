`mori fmt` rewrites each file in the canonical style.

  $ cat > messy.mori <<'MORI'
  > fn add( a :Int,b:Int )->Int{ a+b } // sums
  > let total=add(1,2)
  > MORI
  $ cp messy.mori tidy.mori
  $ mori fmt tidy.mori
  $ cat tidy.mori
  fn add(a: Int, b: Int) -> Int {
    a + b
  } // sums
  let total = add(1, 2)

Formatting again changes nothing.

  $ cp tidy.mori again.mori
  $ mori fmt again.mori
  $ cmp tidy.mori again.mori

With --check, it rewrites nothing. It lists each file that would change, and exits 1
if there is one.

  $ mori fmt --check tidy.mori
  $ mori fmt --check messy.mori tidy.mori
  messy.mori
  [1]
  $ cat messy.mori
  fn add( a :Int,b:Int )->Int{ a+b } // sums
  let total=add(1,2)

A directory stands for every `.mori` file under it, in name order. Other files are
skipped.

  $ mkdir -p tree/nested
  $ cp messy.mori tree/b.mori
  $ cp messy.mori tree/nested/a.mori
  $ cp tidy.mori tree/c.mori
  $ echo "not mori" > tree/notes.txt
  $ mori fmt --check tree
  tree/b.mori
  tree/nested/a.mori
  [1]
  $ mori fmt tree
  $ mori fmt --check tree
  $ cat tree/notes.txt
  not mori

A file that does not parse is reported and left as it is. The other files are still
formatted, and the exit code is 1.

  $ printf 'fn broken( {\n' > broken.mori
  $ cp messy.mori fine.mori
  $ mori fmt broken.mori fine.mori
  error[E0018]: this `(` is never closed
   --> broken.mori:1:10
    |
  1 | fn broken( {
    |          ^
    |             - expected `)` here
    = help: insert `)`
  
  error[E0017]: expected a parameter, such as `name: Type`, found `{`
   --> broken.mori:1:12
    |
  1 | fn broken( {
    |            ^
  
  [1]
  $ cat broken.mori
  fn broken( {
  $ mori fmt --check fine.mori

A missing file is an error, and so is giving no path at all.

  $ mori fmt missing.mori
  mori fmt: cannot read missing.mori: No such file or directory
  [1]
  $ mori fmt
  mori fmt: give one or more files or directories, or run it in a project, which has a `mori.toml`
  [1]
