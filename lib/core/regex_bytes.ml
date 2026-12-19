(* Regex atoms on UTF-8 (D0100, D0102): scalar values, classes and their complements as
   sequences of byte sets, each taking one whole scalar value. Regex_prog builds its
   program from them; a test builds `re` combinators from them to check the program
   against `re` on ASCII text. *)

module R = Mori_syntax.Regex

module type Builder = sig
  type t

  val range : int -> int -> t
  val seq : t list -> t
  val alt : t list -> t
  val diff : t -> t -> t
  val word : t
end

module Make (B : Builder) = struct
  open B

  let byte n = range n n
  let ascii = range 0 127
  let continuation = range 0x80 0xbf

  (* A scalar interval of one UTF-8 width. Split off the first and last partial
     prefixes. Every prefix in between takes every possible continuation, so even a
     class covering all Unicode needs only a handful of sequences. *)
  let interval lead shift lo hi =
    let rec parts acc prefix lead shift lo hi =
      let mask = (1 lsl shift) - 1 in
      let first = lo lsr shift and last = hi lsr shift in
      let emit acc a b =
        let tail = List.init (shift / 6) (fun _ -> continuation) in
        seq (List.rev_append prefix (range (lead + a) (lead + b) :: tail)) :: acc
      in
      let partial acc n a b = parts acc (byte (lead + n) :: prefix) 0x80 (shift - 6) a b in
      let a = lo land mask and b = hi land mask in
      if a = 0 && b = mask then emit acc first last
      else if first = last then partial acc first a b
      else
        let acc = if a = 0 then acc else partial acc first a mask in
        let l = if a = 0 then first else first + 1 in
        let h = if b = mask then last else last - 1 in
        let acc = if l <= h then emit acc l h else acc in
        if b = mask then acc else partial acc last 0 b
    in
    List.rev (parts [] [] lead shift lo hi)

  (* UTF-8 widths change at these boundaries. Surrogates are not scalar values. *)
  let scalars lo hi =
    let part lead shift a b =
      let l = max lo a and h = min hi b in
      if l > h then [] else interval lead shift l h
    in
    part 0 0 0 0x7f @ part 0xc0 6 0x80 0x7ff @ part 0xe0 12 0x800 0xd7ff
    @ part 0xe0 12 0xe000 0xffff @ part 0xf0 18 0x10000 0x10ffff

  let literal u = alt (scalars u u)
  let multibyte = alt (scalars 0x80 0x10ffff)
  let any ~dotall = alt [ (if dotall then ascii else diff ascii (byte 10)); multibyte ]
  let digit = range 48 57
  let space = alt [ range 9 13; byte 32 ]

  let escape_set : R.escape -> t = function
    | Digit -> digit
    | Word -> word
    | Space -> space
    | Not_digit -> diff ascii digit
    | Not_word -> diff ascii word
    | Not_space -> diff ascii space

  let includes_multibyte : R.escape -> bool = function
    | Digit | Word | Space -> false
    | Not_digit | Not_word | Not_space -> true

  let escape e =
    let set = escape_set e in
    if includes_multibyte e then alt [ set; multibyte ] else set

  let class_item : R.class_item -> t = function
    | Single u -> literal u
    | Range (lo, hi) -> alt (scalars lo hi)
    | Escape_set e -> escape e

  (* Difference applies only to sets of single bytes. Subtract the multibyte
     intervals as scalar values, before translating the gaps to sequences. *)
  let negated_class items =
    let inside =
      List.filter_map
        (function
          | R.Single u -> if u < 128 then Some (byte u) else None
          | Range (lo, hi) -> if lo < 128 then Some (range lo (min hi 127)) else None
          | Escape_set e -> Some (escape_set e))
        items
    in
    let outside = match inside with [] -> ascii | _ -> diff ascii (alt inside) in
    let excluded =
      List.filter_map
        (function
          | R.Single u -> Some (u, u)
          | Range (lo, hi) -> Some (lo, hi)
          | Escape_set e -> if includes_multibyte e then Some (128, 0x10ffff) else None)
        items
    in
    let rec gaps pos = function
      | [] -> scalars pos 0x10ffff
      | (lo, hi) :: rest -> scalars pos (lo - 1) @ gaps (max pos (hi + 1)) rest
    in
    match gaps 128 (List.sort compare excluded) with
    | [] -> outside
    | sequences -> alt [ outside; alt sequences ]
end
