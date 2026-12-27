(* What primitives charge code that has a budget (D0167, Cost). Test/cram/eval-work.t shows that the
   ones that charge run out. *)

open Mori_interp

(* A primitive pays for the size of what it is given and makes unless Cost.rule exempts it. This
   lists the exempt ones, so a new exemption is a change to review: its work must not grow, or it
   must charge for the work itself. *)
let%expect_test "primitives that do not pay for all they are given" =
  let with_rule rule = List.filter (fun name -> Cost.rule name = rule) (Prims.names ()) in
  print_endline ("only what they make: " ^ String.concat ", " (with_rule Made));
  List.iter print_endline (with_rule Inside);
  [%expect
    {|
    only what they make: Bytes.take(_:), List.drop(_:), List.drop_last(_:), List.take(_:), String.concat, String.drop(_:), String.drop_last(_:), String.take(_:)
    !=
    %
    *
    **
    +
    -
    /
    <
    <=
    ==
    =~
    >
    >=
    BigInt.debug
    BigInt.show
    Bytes.length()
    Bytes.raw
    Bytes.zeroed(_:)
    Decimal.debug
    Decimal.show
    List.all(_:)
    List.any(_:)
    List.append(_:)
    List.appended(_:)
    List.contains(_:)
    List.count(_:)
    List.filter(_:)
    List.filter_map(_:)
    List.find(_:)
    List.fold(_:_:)
    List.get(_:)
    List.index
    List.index_of(_:)
    List.last()
    List.length()
    List.map(_:)
    List.of
    List.set
    Map.get(_:)
    Map.index
    Map.length()
    Map.of
    Map.remove(_:)
    Map.set
    Range.map(_:)
    Range.to_list()
    Regex.find(_:)
    Regex.find_all(_:)
    Regex.match_pattern
    String.ends_with(_:)
    String.from_json_key
    String.repeat(_:)
    String.replace(matches:with:)
    String.scan(_:)
    String.show
    String.starts_with(_:)
    String.to_json
    String.to_json_key
    String.to_utf8()
    assert.failed
    dbg(_:)
    max(_:_:)
    min(_:_:)
    |}]

(* Decimal.compare tells most numbers apart without giving them the same places. *)
let%test_unit "decimals compare by value, whatever their places" =
  let decimal =
    QCheck.Gen.(
      map2
        (fun units places : Decimal.t -> { units = Z.of_int units; places })
        (oneof [ int_range (-20) 20; int_range (-100_000) 100_000; int ])
        (int_range 0 30))
  in
  let exact (a : Decimal.t) (b : Decimal.t) =
    let ten n = Z.pow (Z.of_int 10) n in
    Z.compare (Z.mul a.units (ten b.places)) (Z.mul b.units (ten a.places))
  in
  let same (a, b) = Int.compare (Decimal.compare a b) 0 = Int.compare (exact a b) 0 in
  (* Near a power of ten, where sizes are hardest to tell. *)
  let edges =
    List.concat_map
      (fun n ->
        List.map
          (fun d : Decimal.t -> { units = Z.add (Z.pow (Z.of_int 10) n) (Z.of_int d); places = n })
          [ -1; 0; 1 ])
      [ 0; 1; 5; 19; 40 ]
  in
  List.iter (fun a -> List.iter (fun b -> assert (same (a, b))) edges) edges;
  QCheck.Test.check_exn
    (QCheck.Test.make ~count:5000 ~name:"compare"
       (QCheck.make QCheck.Gen.(pair decimal decimal))
       same)

(* A primitive that charged too little would still end, by the processor's clock (D0155). *)
let%expect_test "code that never looks at a budget is stopped" =
  let spin () =
    while Sys.opaque_identity true do
      ignore (Sys.opaque_identity (ref 0))
    done
  in
  let ended = Interrupt.within ~clock:Processor 0.05 spin in
  print_endline (if Option.is_none ended then "stopped" else "ended");
  [%expect {| stopped |}]
