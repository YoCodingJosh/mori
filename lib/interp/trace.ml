(* A crash's trace (PLAN.md, M7): where the crash happened, then where each call it was
   inside was made, innermost first, each with the function it is in.

     crash: index 3 is out of bounds for a list of 3
       at shop.mori:12:5 in Cart.total()
       at shop.mori:30:3 in main(_:)

   A crash inside a built-in is reported where the program called it, so the built-in's
   own call is left out. Recursion repeats a line, which is written once with a count,
   and a long trace keeps its two ends. *)

open Mori_diag
module V = Value

(** What the outermost line is in: a script's statements show no name, a test's body is named for
    the test, and a module's `main` is called by the runtime, so the line for that call is left out.
*)
type bottom = Script | Test | Main

let callee_text = function "block" -> "a block" | "forall" -> "a forall" | name -> name

(* Runs of one line, as (line, how many). A trace can be a million calls long (D0073), so
   neither this nor [places] uses stack for each. *)
let runs lines =
  let add runs x =
    match runs with (y, n) :: more when y = x -> (x, n + 1) :: more | _ -> (x, 1) :: runs
  in
  List.rev (List.fold_left add [] lines)

(* Keeps the first and last lines of a trace too long to read. *)
let shorten lines =
  let n = List.length lines in
  if n <= 24 then lines
  else
    List.filteri (fun i _ -> i < 16) lines
    @ [ Printf.sprintf "... %d more calls" (n - 20) ]
    @ List.filteri (fun i _ -> i >= n - 4) lines

(** The trace's lines, unindented. *)
let lines ~(position : Span.t -> string) ~bottom (c : Rt.crashed) =
  let calls = match c.calls with { native = true; _ } :: rest -> rest | calls -> calls in
  (* Each line's place and the function it is in, with [None] for the outermost. *)
  let[@tail_mod_cons] rec places (loc : Span.t option) (calls : V.call list) =
    match calls with
    | [] -> [ (loc, None) ]
    | call :: rest -> (loc, Some call.callee) :: places call.site rest
  in
  let text ((loc : Span.t option), callee) =
    match (loc, callee) with
    | Some at, Some callee -> Some (Printf.sprintf "at %s in %s" (position at) (callee_text callee))
    | None, Some callee -> Some ("in " ^ callee_text callee)
    | Some at, None -> (
        match bottom with Script | Test -> Some ("at " ^ position at) | Main -> None)
    | None, None -> None
  in
  (* Two places may read alike, as [f(n) + 1] and the [f(n)] in it do, so lines join by their text
     too, as a built program's do. The places join first, since a trace may be a million long. *)
  let join joined (t, n) =
    match joined with (u, m) :: more when u = t -> (u, m + n) :: more | _ -> (t, n) :: joined
  in
  runs (places (Some c.at) calls)
  |> List.filter_map (fun (place, n) -> Option.map (fun t -> (t, n)) (text place))
  |> List.fold_left join [] |> List.rev
  |> List.map (fun (t, n) -> if n = 1 then t else Printf.sprintf "%s (%d times)" t n)
  |> shorten

(** The report of a crash: its message, then its trace, each line under the first indented by two
    spaces. *)
let report ~position ~bottom (c : Rt.crashed) =
  let message = String.concat "\n  " (String.split_on_char '\n' c.message) in
  String.concat "\n  " (message :: lines ~position ~bottom c)
