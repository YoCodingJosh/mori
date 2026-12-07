(* Diagnostics shared by every stage: the diagnostic type with its code, spans,
   notes and fixes, the error-code registry, and the human and JSON renderers.
   Every stage reports user errors through this library instead of raising.

   It sits below lib/syntax because the lexer and parser emit diagnostics, so it
   depends on no other Mori library. Filled in by M3. *)
