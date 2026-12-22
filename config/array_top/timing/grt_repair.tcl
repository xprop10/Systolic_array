# POST_GLOBAL_ROUTE_TCL: repair slew and hold once more after global route is final.
# grt legalizes, reroutes and swaps vts after its own repair, which undoes some of it

# slew margin 60: nets in the strip east of the activation banks route at up to twice the
# capacitance grt estimates (8.8 fF estimated, 18.7 routed). capping wire length at 50 um
# instead buffered setup-critical nets: -117 ps
proc repair_slew {} {
  log_cmd estimate_parasitics
  log_cmd repair_design -slew_margin 60 -verbose
}

proc post_grt_wns {check} { return [sta::time_sta_ui [sta::worst_slack_cmd $check]] }

# add buffers, legalize them and reroute what changed
proc hold_round {margin} {
  log_cmd repair_timing -hold -hold_margin $margin -verbose
  log_cmd global_route -start_incremental {*}$::allow_congestion
  detailed_placement_helper -quiet
  log_cmd check_placement -placeable -verbose
  log_cmd global_route -end_incremental {*}$::res_aware {*}$::allow_congestion
  log_cmd estimate_parasitics
}

# each reroute moves neighbouring paths by up to ~13 ps: repeat until all but 3 ps survives it.
# detailed route then takes 3 to 11 ps, so aim 6 ps above the flow's margin
proc repair_hold {} {
  set margin [expr {$::env(HOLD_SLACK_MARGIN) + 6}]
  for {set round 1} {$round <= 4} {incr round} {
    hold_round $margin
    puts [format "post_grt: round %d hold WNS %.2f" $round [post_grt_wns min]]
    if {[post_grt_wns min] >= $margin - 3} break
  }
}

proc grt_repair {} {
  repair_slew
  repair_hold
  report_check_types -max_slew -max_capacitance -violators
  puts [format "post_grt: setup WNS %.2f" [post_grt_wns max]]
}

grt_repair
