(* What every part of the lexer shares while it reads one token: the source and the
   diagnostics found so far. A context lives for one call of [Lexer.next], so the
   parser can lex the same text twice (for a regex) without reporting twice. *)

open Mori_diag

type t = { src : Source.t; text : string; mutable diagnostics : Diagnostic.t list }

let make (src : Source.t) = { src; text = src.text; diagnostics = [] }
let length ctx = String.length ctx.text
let span ctx ~start ~stop = Span.make ~file:ctx.src.id ~start ~stop

let error ?notes ?fixes ctx code ~start ~stop message =
  let d = Diagnostic.error ?notes ?fixes code (span ctx ~start ~stop) message in
  ctx.diagnostics <- d :: ctx.diagnostics

(** The diagnostics in the order they were found. *)
let diagnostics ctx = List.rev ctx.diagnostics
