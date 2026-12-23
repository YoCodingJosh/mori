(* The native backend names each primitive twice: as Core names it, and as the C function
   in runtime/ that does it. A name Core never uses would leave a primitive unreachable, and
   a C function the runtime does not declare would fail at the C compiler, after `mori build`
   promised the program compiles. These tests catch both when the table changes. *)

module P = Mori_native.Prim_table

let read path = In_channel.with_open_bin path In_channel.input_all

let contains text pattern =
  let n = String.length pattern in
  let rec from i = i + n <= String.length text && (String.sub text i n = pattern || from (i + 1)) in
  from 0

let steps =
  [ P.iter_empty; P.iter_first; P.iter_last; P.iter_at; P.iter_succ; P.equal; P.index_borrowed ]

let%expect_test "every primitive is one the interpreter has" =
  List.iter
    (fun (e : P.entry) -> if not (Mori_interp.Prims.mem e.name) then print_endline e.name)
    (P.entries ());
  [%expect {| |}]

let%expect_test "every C function is declared in the runtime's headers" =
  let headers = read "../../runtime/mori.h" ^ read "../../runtime/prims.h" in
  List.iter
    (fun (e : P.entry) ->
      if not (contains headers (" " ^ e.c ^ "(")) then Printf.printf "%s (%s)\n" e.c e.name)
    (P.entries () @ steps);
  [%expect {| |}]
