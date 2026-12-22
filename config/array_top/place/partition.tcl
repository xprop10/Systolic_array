# TritonPart, once after floorplan, before tapcells and the power grid. settings in partition.mk

proc partition_checks {} {
  if {$::env(PAR_PLACE_PARTS) < 2 || $::env(PAR_BEST) < 1 || $::env(PAR_BEST) > $::env(PAR_INITIAL)} {
    error "Require at least two parts and 1 <= PAR_BEST <= PAR_INITIAL"
  }
}

proc partition_array {} {
  set out_dir [file join $::env(REPORTS_DIR) partition_place]
  set netlist [file join $out_dir partitioned.v]
  file mkdir $out_dir
  puts "partition_place: TritonPart parts=$::env(PAR_PLACE_PARTS) seed=$::env(PAR_PLACE_SEED)"
  partition_checks
  triton_part_design \
    -top_n [expr {$::env(PAR_TIMING) ? $::env(PAR_TOP_N) : 0}] \
    -global_net_threshold $::env(PAR_GLOBAL_NET_THRESHOLD) \
    -num_parts $::env(PAR_PLACE_PARTS) \
    -balance_constraint $::env(PAR_BALANCE) \
    -seed $::env(PAR_PLACE_SEED) \
    -timing_aware_flag $::env(PAR_TIMING) \
    -placement_flag false \
    -num_initial_solutions $::env(PAR_INITIAL) \
    -num_best_initial_solutions $::env(PAR_BEST) \
    -refiner_iters $::env(PAR_REFINE_ITERS) \
    -max_coarsen_iters $::env(PAR_COARSEN_ITERS) \
    -num_coarsen_solutions $::env(PAR_COARSEN_SOLUTIONS) \
    -v_cycle_flag $::env(PAR_VCYCLE) \
    -solution_file [file join $out_dir partition.part]
  if {$::env(PAR_WRITE_VERILOG)} {
    write_partition_verilog $netlist
  } else {
    file delete $netlist
  }
}

partition_array
