(* A plugin's memory (D0085). OCaml's heap is shared by every process, so what one holds can
   only be estimated: while any plugin runs, the GC samples about one word in a thousand
   that is allocated (Gc.Memprof), and a sample taken while a plugin's process runs counts
   towards that plugin, and every plugin it is inside, from when its block outlives a minor
   collection until the GC frees it. What the compiler allocates while the plugin's process
   checks its code is not the plugin's, but what its compile-time code allocates is, since
   that runs in processes of their own. So young garbage, the bulk of what an interpreter
   allocates, never counts; what a plugin keeps counts once it leaves the minor heap; and
   what it drops counts until the GC frees it. A sample that takes a plugin over its budget
   ends the running slice, and the scheduler, which compares the count with the budget where
   slices end, stops the plugin there (Rt, D0086).

   Code that runs while compiling is sampled in the same way, for its allowance (D0155). *)

type held = {
  plugins : Proc.plugin list;
  allowance : Rt.allowance option;
  n : int;  (** how many samples the block holds *)
}
(* A sampled block, and what it counts towards. *)

let over_budget (pl : Proc.plugin) =
  Option.is_some (Proc.exhausted ~bytes_per_sample:Rt.bytes_per_sample pl)

let count held n =
  List.iter (fun (pl : Proc.plugin) -> pl.samples <- pl.samples + n) held.plugins;
  Option.iter (fun (a : Rt.allowance) -> a.samples <- a.samples + n) held.allowance

(* Counts [held]'s samples, ending the running slice if that takes anything over what it may hold. *)
let hold st held =
  count held held.n;
  if
    List.exists over_budget held.plugins
    || Option.fold ~none:false ~some:Rt.holds_too_much held.allowance
  then Rt.cut_slice st

let release held = count held (-held.n)

let tracker (st : Rt.state) : (held, held) Gc.Memprof.tracker =
  let sampled (info : Gc.Memprof.allocation) =
    let plugins =
      match st.sched.running with
      | Some p when not p.compiling -> Proc.plugins p.plugin
      | Some _ | None -> []
    in
    match (plugins, st.allowance) with
    | [], None -> None
    | plugins, allowance -> Some { plugins; allowance; n = info.n_samples }
  in
  {
    alloc_minor = sampled;
    alloc_major =
      (fun info ->
        let held = sampled info in
        Option.iter (hold st) held;
        held);
    promote =
      (fun held ->
        hold st held;
        Some held);
    dealloc_minor = (fun _ -> ());
    dealloc_major = release;
  }

(** Samples memory for one more plugin or program being compiled, starting the sampling if none was
    running. *)
let start (st : Rt.state) =
  if st.sampled = 0 then
    st.profile <-
      Some (Gc.Memprof.start ~sampling_rate:Rt.sampling_rate ~callstack_size:0 (tracker st));
  st.sampled <- st.sampled + 1

(** Stops sampling for one of them, and stops the sampling when none is left. *)
let stop (st : Rt.state) =
  st.sampled <- st.sampled - 1;
  if st.sampled = 0 then
    match st.profile with
    | Some profile ->
        if Gc.Memprof.is_sampling () then Gc.Memprof.stop ();
        Gc.Memprof.discard profile;
        st.profile <- None
    | None -> Mori_diag.Ice.fail "Sampling.stop: no plugin's memory was being sampled"
