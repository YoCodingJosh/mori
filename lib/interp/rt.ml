(* What a running program has: its arguments, standard input once read, and the means to
   call a function value, which primitives such as `List.map` need. One record per run,
   so nothing about a run lives in a global (CLAUDE.md). *)

module V = Value

type t = {
  args : string list;  (** the command-line arguments after the program's path (D0035) *)
  mutable input : string option;  (** standard input, read the first time it is asked for *)
  mutable apply : V.t -> V.t array -> V.t;  (** calls a function value; set by [Eval] *)
  mutable test_name : string;  (** the test running, whose name seeds its `forall`s (D0039) *)
  mutable cases : int;  (** how many cases the running test's `forall`s have run *)
}

let create ~args =
  {
    args;
    input = None;
    apply = (fun _ _ -> Mori_diag.Ice.fail "Rt.apply: called before the evaluator was ready");
    test_name = "";
    cases = 0;
  }

let input rt =
  match rt.input with
  | Some text -> text
  | None ->
      let text = In_channel.input_all stdin in
      rt.input <- Some text;
      text

(** The lines of [text], without a final empty one (coverage.md). *)
let lines text =
  match String.split_on_char '\n' text with
  | [] -> []
  | parts -> (
      let parts =
        List.map
          (fun l ->
            if String.ends_with ~suffix:"\r" l then String.sub l 0 (String.length l - 1) else l)
          parts
      in
      match List.rev parts with "" :: rest -> List.rev rest | _ -> parts)
