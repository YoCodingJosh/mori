(* A plugin's memory (D0085). OCaml's heap is shared by every process, so what one holds can
   only be estimated: while any plugin runs, the GC samples about one word in a thousand
   that is allocated (Gc.Memprof), and a sample taken while a plugin's process runs counts
   towards that plugin, and every plugin it is inside, from when its block outlives a minor
   collection until the GC frees it. What the compiler allocates while it checks the plugin's
   code is not the plugin's. So young garbage, the bulk of what an interpreter
   allocates, never counts; what a plugin keeps counts once it leaves the minor heap; and
   what it drops counts until the GC frees it. The scheduler compares the count with the
   budget where slices end (Rt). *)

(* A sampled block's plugins, and how many samples it holds. *)
type held = Proc.plugin list * int

let hold (plugins, n) = List.iter (fun (pl : Proc.plugin) -> pl.samples <- pl.samples + n) plugins
let release (plugins, n) = hold (plugins, -n)

let tracker (st : Rt.state) : (held, held) Gc.Memprof.tracker =
  let sampled (info : Gc.Memprof.allocation) =
    match Rt.running_plugins st with
    | [] -> None
    | inner :: _ when inner.compiling -> None
    | plugins -> Some (plugins, info.n_samples)
  in
  {
    alloc_minor = sampled;
    alloc_major =
      (fun info ->
        let held = sampled info in
        Option.iter hold held;
        held);
    promote =
      (fun held ->
        hold held;
        Some held);
    dealloc_minor = (fun _ -> ());
    dealloc_major = release;
  }

(** Samples memory for one more plugin, starting the sampling if none was running. *)
let start (st : Rt.state) =
  if st.sampled = 0 then
    st.profile <-
      Some (Gc.Memprof.start ~sampling_rate:Rt.sampling_rate ~callstack_size:0 (tracker st));
  st.sampled <- st.sampled + 1

(** Stops sampling for one plugin, and stops the sampling when no plugin runs. *)
let stop (st : Rt.state) =
  st.sampled <- st.sampled - 1;
  if st.sampled = 0 then
    match st.profile with
    | Some profile ->
        if Gc.Memprof.is_sampling () then Gc.Memprof.stop ();
        Gc.Memprof.discard profile;
        st.profile <- None
    | None -> Mori_diag.Ice.fail "Sampling.stop: no plugin's memory was being sampled"
