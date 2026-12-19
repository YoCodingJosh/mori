(lang dune 3.20)

(name mori)

(version 0.1.0-dev)

(generate_opam_files true)

; Each stage must name every library it uses, so the one-way stage order in
; CLAUDE.md shows up in the dune files instead of hiding behind re-exports.

(implicit_transitive_deps false)

(authors "Josh Kennedy")

(license Apache-2.0)

(package
 (name mori)
 (synopsis "Bootstrap compiler and interpreter for the Mori language")
 (description
  "Mori is a statically typed, actor-based language. This package is its bootstrap front end and tree-walking interpreter, written in OCaml 5.")
 (depends
  (ocaml
   (>= 5.5.0))
  (cmdliner
   (>= 2.1.0))
  (ppx_expect
   (and
    :with-test
    (>= v0.17.3)))
  (qcheck-core
   (and
    :with-test
    (>= 0.91)))
  (yojson
   (>= 3.0.0))
  (re
   (and
    :with-test
    (>= 1.14.0)))
  (zarith
   (>= 1.14))
  (ocamlformat
   (and
    :with-dev-setup
    (= 0.30.0)))))
