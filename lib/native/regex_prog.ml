(* A regex literal compiled at build time to a program for the runtime's matcher (rt_regex.c),
   which C writes as static data, so a built program needs no regex library and parses no
   pattern when it runs.

   The interpreter matches with the `re` library (Regex_rt), and a built program must find the
   same matches. So the tree becomes the bytes `re` would match, built as Regex_rt builds its
   combinators: a scalar value is its UTF-8 bytes, `.` and a negated class take one whole
   scalar value, and `\d \w \s` are `re`'s byte sets, whose letters include Latin-1's. The `i`
   flag closes each set under `re`'s case folding, ASCII's and Latin-1's, as `Re.no_case`
   does, before any set is subtracted from another.

   The program is a Pike VM's (Thompson's construction, as RE2 runs it): a thread for each
   instruction it can be at, in priority order, so the first match found is the leftmost-
   first one, in time linear in the text. Where `re` differs from a backtracker, in loops
   whose body can take no text and in alternatives that start alike, the program follows
   `re` (D0100). *)

module R = Mori_syntax.Regex

(** {1 Byte sets} *)

(* 256 bits, as a string of 32 bytes. *)
type set = Bytes.t

let empty () = Bytes.make 32 '\000'
let mem s c = Char.code (Bytes.get s (c lsr 3)) land (1 lsl (c land 7)) <> 0

let add s c =
  Bytes.set s (c lsr 3) (Char.chr (Char.code (Bytes.get s (c lsr 3)) lor (1 lsl (c land 7))))

let of_pred p =
  let s = empty () in
  for c = 0 to 255 do
    if p c then add s c
  done;
  s

let range lo hi = of_pred (fun c -> c >= lo && c <= hi)
let single c = range c c
let union a b = of_pred (fun c -> mem a c || mem b c)
let diff a b = of_pred (fun c -> mem a c && not (mem b c))

(* `re`'s Cset: [upper] and [clower] drive case folding; [alnum] is `Re.alnum`. *)
let in_ranges ranges c = List.exists (fun (lo, hi) -> c >= lo && c <= hi) ranges
let upper = of_pred (in_ranges [ (65, 90); (192, 214); (216, 222) ])
let clower = of_pred (in_ranges [ (97, 122); (224, 246); (248, 254) ])

let alnum =
  of_pred
    (in_ranges
       [
         (48, 57);
         (65, 90);
         (97, 122);
         (170, 170);
         (181, 181);
         (186, 186);
         (192, 214);
         (216, 246);
         (248, 255);
       ])

(* `Cset.case_insens`: each upper letter adds its lower, and each lower its upper. *)
let case_insens s =
  let from d c = c + d >= 0 && c + d <= 255 && mem s (c + d) in
  of_pred (fun c ->
      mem s c || (from (-32) c && mem upper (c - 32)) || (from 32 c && mem clower (c + 32)))

(** {1 The bytes `re` matches} *)

type assertion = Bol | Eol | Bos | Leol | Bow | Eow | Not_bound

type re =
  | Set of set_term
  | Seq of re list
  | Alt of re list
  | Rep of { body : re; min : int; max : int option; greedy : bool }
  | Group of int * re
  | Assert of assertion

(* A set as `re` keeps it until it compiles: case folding applies at the leaves, before a
   difference is taken (Ast.handle_case_cset). *)
and set_term = Leaf of set | Union of set_term list | Diff of set_term * set_term

let rec resolve ~fold = function
  | Leaf s -> if fold then case_insens s else s
  | Union ts -> List.fold_left (fun acc t -> union acc (resolve ~fold t)) (empty ()) ts
  | Diff (a, b) -> diff (resolve ~fold a) (resolve ~fold b)

let leaf s = Set (Leaf s)
let byte c = leaf (single c)

(* `Re.seq`: a sequence of one is that one. *)
let seq = function [ r ] -> r | rs -> Seq rs

(* `Re.alt`: alternatives that are all sets are one set. *)
let alt = function
  | [ x ] -> x
  | xs ->
      let sets =
        List.filter_map
          (function Set t -> Some t | Seq _ | Alt _ | Rep _ | Group _ | Assert _ -> None)
          xs
      in
      if List.length sets = List.length xs then Set (Union sets) else Alt xs

let set_of = function
  | Set t -> t
  | Seq _ | Alt _ | Rep _ | Group _ | Assert _ ->
      Mori_diag.Ice.fail "Regex_prog.set_of: a difference of something that is not a set"

module Atom = Mori_core.Regex_bytes.Make (struct
  type t = re

  let range a b = leaf (range a b)
  let seq = seq
  let alt = alt
  let diff a b = Set (Diff (set_of a, set_of b))
  let word = alt [ leaf alnum; byte (Char.code '_') ]
end)

(* Capture groups are numbered as they open, from 1, as `re` numbers them. *)
let rec node ~multiline ~dotall ~next (n : R.node) : re =
  let node = node ~multiline ~dotall ~next in
  match n with
  | Empty -> Seq []
  | Literal u -> Atom.literal u
  | Any -> Atom.any ~dotall
  | Line_start -> Assert (if multiline then Bol else Bos)
  | Line_end -> Assert (if multiline then Eol else Leol)
  | Word_boundary -> Alt [ Assert Bow; Assert Eow ]
  | Not_word_boundary -> Assert Not_bound
  | Escape_class e -> Atom.escape e
  | Class { negated = false; items } -> alt (List.map Atom.class_item items)
  | Class { negated = true; items } -> Atom.negated_class items
  | Group { capture = Some _; body } ->
      let i = !next in
      incr next;
      Group (i, node body)
  | Group { capture = None; body } -> node body
  | Concat ns -> seq (List.map node ns)
  | Alternation ns -> alt (List.map node ns)
  | Repeat { body; min; max; greedy } -> Rep { body = node body; min; max; greedy }

(* `re`'s structural equality, which never equates two groups. *)
let rec equal ~fold a b =
  match (a, b) with
  | Set s, Set t -> Bytes.equal (resolve ~fold s) (resolve ~fold t)
  | Seq xs, Seq ys | Alt xs, Alt ys -> List.equal (equal ~fold) xs ys
  | Rep r, Rep r' ->
      r.min = r'.min && r.max = r'.max && r.greedy = r'.greedy && equal ~fold r.body r'.body
  | Assert x, Assert y -> x = y
  | Group _, _ | (Set _ | Seq _ | Alt _ | Rep _ | Assert _), _ -> false

(* `Ast.merge_sequences`, which `re` applies to each alternation as it compiles it: nested
   alternatives are flattened, and neighbours that start alike share their start, as
   [x y | x z] becomes [x (y | z)]. Which captures a match sets can depend on it. *)
let rec merge_sequences ~fold = function
  | [] -> []
  | Alt more :: rest -> merge_sequences ~fold (more @ rest)
  | Seq (x :: y) :: rest -> (
      match merge_sequences ~fold rest with
      | Seq (x' :: y') :: rest' when equal ~fold x x' -> Seq [ x; Alt [ seq y; seq y' ] ] :: rest'
      | rest' -> Seq (x :: y) :: rest')
  | r :: rest -> r :: merge_sequences ~fold rest

(** {1 The program} *)

type inst =
  | Byte of int
  | Set_at of int  (** a set, by its place in the program's sets *)
  | Split of int * int  (** both ways, the first first *)
  | Jump of int
  | Save of int  (** the position, into capture slot n: group g opens at 2g and closes at 2g + 1 *)
  | Check of assertion
  | Loop of { greedy : bool; id : int; exit : int }
      (** an unbounded repetition, whose body follows; see the comment in [compile] *)
  | Loop_end of { id : int; start : int }  (** the end of loop [id]'s body *)
  | Match

type program = {
  code : inst array;
  sets : set list;
  groups : int;  (** capture groups, not counting the whole match *)
  loops : int;
  names : string list;  (** each group's name, in order *)
  source : string;  (** as written, flags included: [/a+/i] *)
}

let compile pattern flags =
  let parsed = R.parse ~file:0 ~offset:0 pattern in
  let has c = String.contains flags c in
  let next = ref 1 in
  let re = node ~multiline:(has 'm') ~dotall:(has 's') ~next parsed.tree in
  let fold = has 'i' in
  let code = ref [||] and count = ref 0 and loops = ref 0 in
  let emit i =
    if !count = Array.length !code then
      code := Array.append !code (Array.make (max 16 !count) Match);
    !code.(!count) <- i;
    incr count;
    !count - 1
  in
  let patch at i = !code.(at) <- i in
  let sets = ref [] and nsets = ref 0 in
  let set_index s =
    let rec find i = function
      | [] -> None
      | x :: rest -> if Bytes.equal x s then Some i else find (i + 1) rest
    in
    match find 0 !sets with
    | Some i -> i
    | None ->
        sets := !sets @ [ s ];
        incr nsets;
        !nsets - 1
  in
  let rec go = function
    | Set t -> (
        let s = resolve ~fold t in
        let members = List.filter (mem s) (List.init 256 Fun.id) in
        match members with
        | [ c ] -> ignore (emit (Byte c))
        | _ -> ignore (emit (Set_at (set_index s))))
    | Seq rs -> List.iter go rs
    | Alt rs -> alternatives (merge_sequences ~fold rs)
    | Group (g, r) ->
        ignore (emit (Save (2 * g)));
        go r;
        ignore (emit (Save ((2 * g) + 1)))
    | Assert a -> ignore (emit (Check a))
    | Rep { body; min; max; greedy } -> (
        for _ = 1 to min do
          go body
        done;
        let choose body_at out = if greedy then Split (body_at, out) else Split (out, body_at) in
        match max with
        | None ->
            (* `re`'s own rule for [x*] (Automata.delta_rep), which no split can say: an
               iteration that takes no text does not loop again, and does not go on itself.
               A greedy loop tries each way through the body that takes text, then leaves
               once, with the captures of the first way that took none; a lazy loop leaves
               first, with the captures it came in with. *)
            let id = !loops in
            incr loops;
            let start = emit Match in
            go body;
            ignore (emit (Loop_end { id; start }));
            patch start (Loop { greedy; id; exit = !count })
        | Some max ->
            let splits =
              List.init (max - min) (fun _ ->
                  let split = emit Match in
                  go body;
                  split)
            in
            List.iter (fun split -> patch split (choose (split + 1) !count)) splits)
  and alternatives = function
    | [] -> ignore (emit (Set_at (set_index (empty ()))))
    | [ r ] -> go r
    | r :: rest ->
        let split = emit Match in
        go r;
        let jump = emit Match in
        patch split (Split (split + 1, !count));
        alternatives rest;
        patch jump (Jump !count)
  in
  ignore (emit (Save 0));
  go re;
  ignore (emit (Save 1));
  ignore (emit Match);
  {
    code = Array.sub !code 0 !count;
    sets = !sets;
    groups = !next - 1;
    loops = !loops;
    names = R.capture_names parsed;
    source = "/" ^ pattern ^ "/" ^ flags;
  }
