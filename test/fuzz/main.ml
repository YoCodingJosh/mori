(* Tries many changed programs, on several processes, and prints the smallest one found for each way
   the compiler raises, with the number that makes it again. *)

open Mori_fuzz

type found = { raised : string; text : string; number : int; times : int }
type report = { tried : int; passed : int; built : int; bugs : (string * found) list }

let also = function None -> fun _ _ -> None | Some b -> Built.compare b

(* One process's share: every [jobs]th program from [first], until [deadline] or [last]. Each is
   also built where there is a [runtime]. *)
let explore ~seeds ~seed ~first ~last ~jobs ~deadline ~runtime =
  let also = also runtime in
  let bugs = Hashtbl.create 16 in
  let rec go n tried passed =
    if n > last || Unix.gettimeofday () > deadline then (tried, passed)
    else
      let text = Mutate.program ~seeds ~seed n in
      match Oracle.outcome ~also text with
      | Rejected -> go (n + jobs) (tried + 1) passed
      | Passed -> go (n + jobs) (tried + 1) (passed + 1)
      | Raised raised ->
          let kind = Oracle.kind raised in
          (match Hashtbl.find_opt bugs kind with
          | Some b -> Hashtbl.replace bugs kind { b with times = b.times + 1 }
          | None ->
              let bad text =
                match Oracle.outcome ~also text with
                | Raised r -> Oracle.kind r = kind
                | Rejected | Passed -> false
              in
              let text = if bad text then Shrink.program ~bad text else text in
              Hashtbl.replace bugs kind { raised; text; number = n; times = 1 });
          go (n + jobs) (tried + 1) (passed + 1)
  in
  let tried, passed = go first 0 0 in
  let built = match runtime with Some (b : Built.t) -> b.builds | None -> 0 in
  { tried; passed; built; bugs = List.of_seq (Hashtbl.to_seq bugs) }

(* Runs [work] in a process of its own, whose output goes nowhere, and gives its result later. *)
let start work =
  let read, write = Unix.pipe () in
  match Unix.fork () with
  | 0 ->
      Unix.close read;
      let nowhere = Unix.openfile "/dev/null" [ O_RDWR ] 0 in
      List.iter (Unix.dup2 nowhere) [ Unix.stdin; Unix.stdout; Unix.stderr ];
      let out = Unix.out_channel_of_descr write in
      Marshal.to_channel out (work () : report) [];
      close_out out;
      Unix._exit 0
  | pid ->
      Unix.close write;
      fun () ->
        let input = Unix.in_channel_of_descr read in
        let report = try Some (Marshal.from_channel input : report) with End_of_file -> None in
        close_in input;
        ignore (Unix.waitpid [] pid);
        report

let smaller a b =
  let best = if String.length a.text <= String.length b.text then a else b in
  { best with times = a.times + b.times }

let () =
  let seconds = ref 60. and seed = ref 1 and jobs = ref 8 and root = ref "." in
  let only = ref (-1) and last = ref max_int and built = ref false in
  Arg.parse
    [
      ("--seconds", Set_float seconds, "N how long to look (60)");
      ( "--programs",
        Int
          (fun n ->
            last := n - 1;
            seconds := infinity),
        "N try this many, however long they take, instead of --seconds" );
      ("--seed", Set_int seed, "N which programs to try (1)");
      ("--jobs", Set_int jobs, "N how many processes (8)");
      ("--built", Set built, " also build each program, and compare what it does");
      ("--root", Set_string root, "DIR the repository (.)");
      ("--show", Set_int only, "N print program number N of the seed, and what happens to it");
    ]
    (fun word -> raise (Arg.Bad ("unexpected " ^ word)))
    "fuzz: look for programs that make the compiler raise";
  let seeds = Seeds.all ~root:!root in
  let dir = Filename.temp_dir "mori-fuzz" "" in
  let runtime = if !built then Some (Built.make ~root:(Unix.realpath !root) ~dir) else None in
  (* Each process builds in a directory of its own. *)
  let runtime job =
    Option.map
      (fun (b : Built.t) ->
        let dir = Filename.concat dir (string_of_int job) in
        Unix.mkdir dir 0o700;
        { b with dir })
      runtime
  in
  let finally () = ignore (Built.command [ "rm"; "-r"; dir ]) in
  Fun.protect ~finally @@ fun () ->
  if !only >= 0 then begin
    let text = Mutate.program ~seeds ~seed:!seed !only in
    print_endline text;
    match Oracle.outcome ~also:(also (runtime 0)) text with
    | Rejected -> print_endline "// rejected"
    | Passed -> print_endline "// passed"
    | Raised r -> print_endline ("// " ^ r)
  end
  else begin
    let deadline = Unix.gettimeofday () +. !seconds in
    let share first () =
      explore ~seeds ~seed:!seed ~first ~last:!last ~jobs:!jobs ~deadline ~runtime:(runtime first)
    in
    let results = List.map (fun wait -> wait ()) (List.init !jobs (fun i -> start (share i))) in
    let bugs = Hashtbl.create 16 in
    let add (kind, b) =
      Hashtbl.replace bugs kind
        (match Hashtbl.find_opt bugs kind with Some a -> smaller a b | None -> b)
    in
    let sum f = List.fold_left (fun n r -> n + f r) 0 (List.filter_map Fun.id results) in
    List.iter (Option.iter (fun r -> List.iter add r.bugs)) results;
    let bugs = Hashtbl.fold (fun _ b all -> b :: all) bugs [] in
    let bugs = List.sort (fun a b -> compare (b.times, a.raised) (a.times, b.raised)) bugs in
    List.iter
      (fun b ->
        Printf.printf "=== %s (%d times; --seed %d --show %d)\n%s\n\n" b.raised b.times !seed
          b.number b.text)
      bugs;
    let died = List.length (List.filter Option.is_none results) in
    if died > 0 then Printf.printf "%d processes died\n" died;
    let builds = sum (fun r -> r.built) in
    Printf.printf "%d programs, of which %d passed the check%s; %d ways to raise\n"
      (sum (fun r -> r.tried))
      (sum (fun r -> r.passed))
      (if !built then Printf.sprintf " and %d were built" builds else "")
      (List.length bugs);
    (* Finding nothing says nothing if no program was built. *)
    if bugs <> [] || died > 0 || (!built && builds = 0) then begin
      finally ();
      exit 1
    end
  end
