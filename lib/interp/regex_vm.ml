(* The interpreter's regex matcher: a Pike VM running the program Regex_prog compiles, as
   runtime/rt_regex.c runs it for a built program. Both tiers run one program on one
   machine, so they find the same matches; keep this file and rt_regex.c in step.

   The VM steps through the text once, keeping each thread that is still matching, in
   priority order, at most one to an instruction. The first thread to reach [Match] is the
   match backtracking would find, so matches are leftmost-first, and the time is linear in
   the text. A match starts only between scalar values, and the program reads whole
   scalar values, so a match never splits one (D0102).

   A match is its capture slots: the byte offsets where each group opened and closed, the
   whole match first, with -1 for a group the match did not reach. *)

module P = Mori_core.Regex_prog

(** {1 Assertions} *)

(* What a byte at either side of a position is: no byte at all, a word byte, a newline
   (and whether it ends the text), or something else. A position is between scalar values,
   so a byte of a longer UTF-8 sequence beside it counts as something else. *)
let c_none = 1
let c_letter = 2
let c_other = 4
let c_newline = 8
let c_last_newline = 16

let word_byte c =
  (c >= '0' && c <= '9') || (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || c = '_'

let category s at ~before =
  let len = String.length s in
  let outside = if before then at = 0 else at >= len in
  if outside then c_none
  else
    let i = if before then at - 1 else at in
    match s.[i] with
    | '\n' -> c_other lor c_newline lor if i = len - 1 then c_last_newline else 0
    | c -> if word_byte c then c_letter else c_other

let holds (check : P.assertion) s at =
  let b = category s at ~before:true and a = category s at ~before:false in
  let is x kinds = x land kinds <> 0 in
  let edge = c_none lor c_other in
  match check with
  | Bol -> is b (c_none lor c_newline)
  | Eol -> is a (c_none lor c_newline)
  | Bos -> is b c_none
  | Leol -> is a (c_none lor c_last_newline)
  | Bow -> is b edge && is a c_letter
  | Eow -> is b c_letter && is a edge
  | Not_bound -> (is b c_letter && is a c_letter) || (is b edge && is a edge)

(** {1 The machine} *)

(* The threads at a position wait at instructions that read a byte or end a match, at most
   one at each: a later, lower-priority thread that arrives at one is dropped. Getting
   there, through splits, saves, assertions and loops, is worked out afresh for each
   thread; an instruction met twice within that is gone over once. A loop's body starts
   over with each iteration, so entering the loop forgets which of the body's instructions
   were met. *)
type threads = {
  mutable n : int;
  mutable gen : int;
  pc : int array;
  caps : int array;  (** each thread's slots, one after another *)
  mark : int array;  (** whether a thread waits at each instruction, when it equals [gen] *)
}

(* Work left while a thread is added. *)
type frame =
  | Go of int  (** go on from this instruction *)
  | Restore of { slot : int; old : int }
  | Leave of { id : int; exit : int }  (** a greedy loop's body is done: leave it *)
  | Enter of { id : int; body : int }  (** a lazy loop has left: now try its body *)
  | Done of int  (** a lazy loop's body is done *)
  | Unsave of int  (** set every slot back to those the loop was entered with *)

type vm = {
  program : P.program;
  charge : int -> unit;
      (** told of the work done, in units of about a byte read (Cost), before each step in the text
      *)
  mutable work : int;  (** the work not told of yet *)
  text : string;
  nslots : int;
  mutable now : threads;
  mutable next : threads;
  caps : int array;  (** the slots of the thread being added *)
  stack : frame Stack.t;
  met : int array;  (** the instructions met while one thread is added, at [met_gen] *)
  mutable met_gen : int;
  (* Each loop's state while a thread is added: whether its body is being tried from the
     loop's start at this position, so that reaching its end took no text; the slots of
     the first such iteration; and the slots it was entered with. *)
  active : bool array;
  has_empty : bool array;
  empty : int array;
  saved : int array;
}

let threads ninst nslots =
  {
    n = 0;
    gen = 1;
    pc = Array.make ninst 0;
    caps = Array.make (ninst * nslots) 0;
    mark = Array.make ninst 0;
  }

let make (program : P.program) ~charge text =
  let ninst = Array.length program.code and nslots = 2 * (program.groups + 1) in
  charge (ninst * (nslots + 4));
  {
    program;
    charge;
    work = 0;
    text;
    nslots;
    now = threads ninst nslots;
    next = threads ninst nslots;
    caps = Array.make nslots (-1);
    stack = Stack.create ();
    met = Array.make ninst 0;
    met_gen = 0;
    active = Array.make program.loops false;
    has_empty = Array.make program.loops false;
    empty = Array.make (program.loops * nslots) 0;
    saved = Array.make (program.loops * nslots) 0;
  }

let clear t =
  t.n <- 0;
  t.gen <- t.gen + 1

(* Whether this is the first time instruction [pc] is met while adding this thread. *)
let first_visit m pc =
  m.met.(pc) <> m.met_gen
  && begin
    m.met.(pc) <- m.met_gen;
    true
  end

(* What going over one instruction costs, besides copying slots. *)
let per_instruction = 16

(* From [pc], with the slots in [m.caps], follow jumps, splits (the first way first), saves,
   assertions and loops to the instructions that read a byte or match. *)
let rec follow m t pc at =
  let size = m.nslots in
  m.work <- m.work + per_instruction + size;
  match m.program.code.(pc) with
  | Loop_end { id; start } ->
      if not m.active.(id) then follow m t start at (* the iteration took text: loop again *)
      else if not m.has_empty.(id) then begin
        (* An iteration that took no text goes no further; a greedy loop leaves with the
           slots of the first. *)
        Array.blit m.caps 0 m.empty (id * size) size;
        m.has_empty.(id) <- true
      end
  | Byte _ | Set_at _ | Match ->
      if t.mark.(pc) <> t.gen then begin
        t.mark.(pc) <- t.gen;
        t.pc.(t.n) <- pc;
        Array.blit m.caps 0 t.caps (t.n * size) size;
        t.n <- t.n + 1
      end
  | Jump x -> if first_visit m pc then follow m t x at
  | Split (x, y) ->
      if first_visit m pc then begin
        Stack.push (Go y) m.stack;
        follow m t x at
      end
  | Save slot ->
      if first_visit m pc then begin
        Stack.push (Restore { slot; old = m.caps.(slot) }) m.stack;
        m.caps.(slot) <- at;
        follow m t (pc + 1) at
      end
  | Check a -> if first_visit m pc && holds a m.text at then follow m t (pc + 1) at
  | Loop { greedy; id; exit } ->
      if first_visit m pc then begin
        (* Its body, up to the Loop_end before [exit], starts over. *)
        m.work <- m.work + exit - pc;
        Array.fill m.met (pc + 1) (exit - pc - 1) 0;
        if greedy then begin
          m.active.(id) <- true;
          m.has_empty.(id) <- false;
          Stack.push (Leave { id; exit }) m.stack;
          follow m t (pc + 1) at
        end
        else begin
          Stack.push (Enter { id; body = pc + 1 }) m.stack;
          follow m t exit at
        end
      end

(* Adds a thread at [pc] with the slots in [m.caps]. *)
let add m t pc at =
  let size = m.nslots in
  m.met_gen <- m.met_gen + 1;
  follow m t pc at;
  while not (Stack.is_empty m.stack) do
    match Stack.pop m.stack with
    | Go pc -> follow m t pc at
    | Restore { slot; old } -> m.caps.(slot) <- old
    | Done id -> m.active.(id) <- false
    | Unsave id -> Array.blit m.saved (id * size) m.caps 0 size
    | Leave { id; exit } ->
        m.active.(id) <- false;
        if m.has_empty.(id) then begin
          Array.blit m.caps 0 m.saved (id * size) size;
          Array.blit m.empty (id * size) m.caps 0 size;
          Stack.push (Unsave id) m.stack
        end;
        follow m t exit at
    | Enter { id; body } ->
        m.active.(id) <- true;
        Stack.push (Done id) m.stack;
        follow m t body at
  done

let reads m (inst : P.inst) c =
  match inst with
  | Byte b -> Char.code c = b
  | Set_at i -> P.mem m.program.sets.(i) (Char.code c)
  | Split _ | Jump _ | Save _ | Check _ | Loop _ | Loop_end _ | Match -> false

(* Whether a scalar value starts at [at], or the text ends there. *)
let boundary s at = at >= String.length s || Char.code s.[at] land 0xc0 <> 0x80

(* Only a nullable pattern can start at EOF. Even while there are live threads, the
   current byte can rule out starting another one here. *)
let[@inline] starts (first : P.first) text at =
  match first with
  | Anywhere -> true
  | First_byte c -> at < String.length text && text.[at] = c
  | First_pair (a, b) -> at < String.length text && (text.[at] = a || text.[at] = b)
  | First_set s -> at < String.length text && s.[Char.code text.[at]] <> '\000'

(* One past EOF means no possible start. *)
let next_start (first : P.first) text at =
  let len = String.length text in
  match first with
  | Anywhere -> at
  | First_byte c -> (
      if at < len && text.[at] = c then at
      else match String.index_from_opt text at c with Some i -> i | None -> len + 1)
  | First_pair _ | First_set _ ->
      let rec go at =
        if at = len then len + 1 else if starts first text at then at else go (at + 1)
      in
      go at

(* The leftmost-first match that starts at [from] or later, as its slots. A new thread
   starts at each scalar value's start, after every older one, until a match is found.
   While no thread is alive, the search skips to where a match can start. *)
let search m from =
  let len = String.length m.text and size = m.nslots in
  clear m.now;
  let found = ref None in
  let rec step at =
    let at =
      if m.now.n = 0 && Option.is_none !found then begin
        let start = next_start m.program.first m.text at in
        m.work <- m.work + start - at;
        start
      end
      else at
    in
    m.charge (m.work + (per_instruction * m.now.n));
    m.work <- 0;
    if Option.is_none !found && starts m.program.first m.text at && boundary m.text at then begin
      Array.fill m.caps 0 size (-1);
      add m m.now 0 at
    end;
    if not (m.now.n = 0 && (Option.is_some !found || at >= len)) then begin
      let now = m.now and next = m.next in
      clear next;
      let i = ref 0 in
      while !i < now.n do
        let pc = now.pc.(!i) in
        (match m.program.code.(pc) with
        | Match ->
            (* Every thread after this one has a lower priority. *)
            found := Some (Array.sub now.caps (!i * size) size);
            i := now.n
        | (Byte _ | Set_at _) as inst ->
            if at < len && reads m inst m.text.[at] then begin
              Array.blit now.caps (!i * size) m.caps 0 size;
              add m next (pc + 1) (at + 1)
            end
        | Split _ | Jump _ | Save _ | Check _ | Loop _ | Loop_end _ -> ());
        incr i
      done;
      m.now <- next;
      m.next <- now;
      if at < len then step (at + 1)
    end
  in
  step from;
  !found

(** {1 Searching} *)

let free (_ : int) = ()

(* Where the first match can start. *)
let first_start (program : P.program) ~charge text =
  let start = next_start program.first text 0 in
  charge start;
  start

(** The first match's slots. Avoid allocating the VM if no byte can start a match. [charge] is told
    of the work as it is done, for code that has a budget (Rt.work). *)
let find ?(charge = free) (program : P.program) text =
  let start = first_start program ~charge text in
  if start > String.length text then None else search (make program ~charge text) start

let matches ?charge program text = Option.is_some (find ?charge program text)

(* Where the scalar value after the one at [at] starts. *)
let next_scalar s at =
  let rec go i = if boundary s i then i else go (i + 1) in
  go (at + 1)

(** Every match's slots, in order, as `find_all`, `scan` and `replace` take them: the next search
    starts where a match ended, one scalar value further after an empty one, and an empty match
    right where the last one ended does not count. *)
let all ?(charge = free) (program : P.program) text =
  let start = first_start program ~charge text and len = String.length text in
  if start > len then []
  else
    let m = make program ~charge text in
    let rec from pos ~after_match acc =
      if pos > len then List.rev acc
      else
        match search m pos with
        | None -> List.rev acc
        | Some slots ->
            let p1 = slots.(0) and p2 = slots.(1) in
            if after_match && p1 = pos && p1 = p2 then
              from (next_scalar text pos) ~after_match:false acc
            else
              let pos = if p1 = p2 then next_scalar text p2 else p2 in
              from pos ~after_match:(p1 <> p2) (slots :: acc)
    in
    from start ~after_match:false []

(** The group a capture's name gives, from 1. The checker has seen that the regex has it. *)
let group (program : P.program) name =
  let rec go g = function
    | [] -> Mori_diag.Ice.fail "Regex_vm.group: %s has no capture `%s`" program.source name
    | n :: rest -> if n = name then g else go (g + 1) rest
  in
  go 1 program.names

(** The text group [g] took in a match, if it took any. *)
let group_text text slots g =
  let start = slots.(2 * g) in
  if start < 0 then None else Some (String.sub text start (slots.((2 * g) + 1) - start))
