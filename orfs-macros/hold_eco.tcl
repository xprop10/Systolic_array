# hold eco: buffers in front of every endpoint that is short on hold after routing
# needs a copy from orfs-macros/eco_copy.sh, never the original run:
#   pd -d array_top -v RUN_eco tcl eco_base orfs-macros/hold_eco.tcl
#   pd -d array_top run RUN_eco finish
# HOLD_BELOW=15   buffer endpoints with less hold slack than this, ps
# HOLD_TARGET=25  until they have this much
# SETUP_KEEP=60   leave at least this much setup slack
# ECO_CELL        the buffer
# no placed cell moves: buffers go into gaps between cells. untouched nets keep their wires,
# changed nets lose theirs and get new guides. saved as the run's 5_1_grt, so the flow's own
# detailed route, extraction and reports finish it
set ::below [env_value HOLD_BELOW 15]
set ::target [env_value HOLD_TARGET 25]
set ::setup_keep [env_value SETUP_KEEP 60]
set ::cell [env_value ECO_CELL BUFx2_ASAP7_75t_R]
set ::out [env_value ECO_OUT $::env(RESULTS_DIR)/5_1_grt.odb]
set ::rounds 6
# farthest a buffer may sit from its pin, um
set ::reach 12.0
# ps one buffer adds and takes: low on purpose, later rounds top up
array set ::gain {WC 24 BC 12}
set ::setup_cost 45.0

proc plain {name} { string map {\\ {}} $name }

# boxes in the way of a new cell: placed cells and hard blockages
proc blocked_boxes {} {
  set boxes {}
  foreach inst [$::block getInsts] { if {[$inst isPlaced]} { lappend boxes [$inst getBBox] } }
  foreach b [$::block getBlockages] { if {![$b isSoft]} { lappend boxes [$b getBBox] } }
  return $boxes
}

# gaps a buffer fits in between x0 and x1, less the taken spans
proc free_spans {taken x0 x1} {
  set free {}
  set at $x0
  foreach span [lsort -integer -index 0 $taken] {
    lassign $span from to
    if {$to <= $at || $from >= $x1} continue
    if {$from - $at >= $::width} { lappend free [list $at $from] }
    set at [expr {max($at, $to)}]
  }
  if {$x1 - $at >= $::width} { lappend free [list $at $x1] }
  return $free
}

# ::gaps, per row y: sorted {x0 x1} free spans. ::orient, per row y: the row's orientation
proc find_gaps {} {
  set height [[[lindex [$::block getRows] 0] getSite] getHeight]
  set used [dict create]
  set tall {}
  foreach box [blocked_boxes] {
    if {[$box getDY] > $height} { lappend tall $box; continue }
    dict lappend used [$box yMin] [list [$box xMin] [$box xMax]]
  }
  set ::gaps [dict create]
  set ::orient [dict create]
  foreach row [$::block getRows] {
    set r [$row getBBox]
    set y [$r yMin]
    dict set ::orient $y [$row getOrient]
    set taken [expr {[dict exists $used $y] ? [dict get $used $y] : {}}]
    foreach box $tall {
      if {[$box yMin] < [$r yMax] && [$box yMax] > $y} { lappend taken [list [$box xMin] [$box xMax]] }
    }
    set free [free_spans $taken [$r xMin] [$r xMax]]
    if {[llength $free]} { dict lappend ::gaps $y {*}$free }
  }
}

# nearest gap to x y: {x y index}, or nothing within reach
proc nearest_gap {x y} {
  set best {}
  set limit [ord::microns_to_dbu $::reach]
  set site [[[lindex [$::block getRows] 0] getSite] getWidth]
  dict for {gy spans} $::gaps {
    set dy [expr {abs($gy - $y)}]
    if {$dy >= $limit} continue
    set i 0
    foreach span $spans {
      lassign $span x0 x1
      set at [expr {min(max($x, $x0), $x1 - $::width)}]
      set at [expr {$x0 + ($at - $x0) / $site * $site}]
      set d [expr {$dy + abs($at - $x)}]
      if {$d < $limit} { set limit $d; set best [list $at $gy $i] }
      incr i
    }
  }
  return $best
}

# take the nearest gap for one buffer: {x y orient}, or nothing
proc take_gap {x y} {
  set best [nearest_gap $x $y]
  if {![llength $best]} { return {} }
  lassign $best at gy i
  set spans [dict get $::gaps $gy]
  lassign [lindex $spans $i] x0 x1
  set rest {}
  if {$at - $x0 >= $::width} { lappend rest [list $x0 $at] }
  if {$x1 - $at - $::width >= $::width} { lappend rest [list [expr {$at + $::width}] $x1] }
  dict set ::gaps $gy [lreplace $spans $i $i {*}$rest]
  return [list $at $gy [dict get $::orient $gy]]
}

# endpoint -> {slack corner pin}: its worst hold path over the corners, below a limit
proc short_on_hold {limit} {
  set ends [dict create]
  foreach corner [corners] {
    foreach path [find_timing_paths -path_delay min -group_path_count 100000 -endpoint_path_count 1 \
      -slack_max $limit {*}[scene $corner]] {
      set pin [get_property $path endpoint]
      set name [plain [get_full_name $pin]]
      set slack [ui_ps [get_property $path slack]]
      if {$slack eq "" || $slack >= $limit} continue
      if {![dict exists $ends $name] || $slack < [lindex [dict get $ends $name] 0]} {
        dict set ends $name [list $slack $corner $pin]
      }
    }
  }
  return $ends
}

proc setup_slack {pin} {
  set worst 1e9
  foreach path [find_timing_paths -path_delay max -to $pin] {
    set worst [expr {min($worst, [ui_ps [get_property $path slack]])}]
  }
  return $worst
}

# one buffer in front of a pin, in a free gap. returns 0 when there is none close enough
proc buffer_pin {iterm} {
  set box [$iterm getBBox]
  set spot [take_gap [expr {([$box xMin] + [$box xMax]) / 2}] [expr {([$box yMin] + [$box yMax]) / 2}]]
  if {![llength $spot]} { return 0 }
  lassign $spot x y orient
  set net [$iterm getNet]
  set inst [$net insertBufferBeforeLoad $iterm $::master [odb::new_Point $x $y] eco_hold eco_hold]
  $inst setOrient $orient
  $inst setLocation $x $y
  $inst setPlacementStatus PLACED
  set ::touched([$net getName]) $net
  set new [$iterm getNet]
  set ::touched([$new getName]) $new
  return 1
}

# "layer x y" -> wire pieces that start or end there
proc wire_ends {wire decoder} {
  set ends [dict create]
  set from ""
  $decoder begin $wire
  while {[set op [$decoder next]] != $odb::dbWireDecoder_END_DECODE} {
    if {$op == $odb::dbWireDecoder_POINT} {
      lassign [$decoder getPoint] x y
    } elseif {$op == $odb::dbWireDecoder_POINT_EXT} {
      lassign [$decoder getPoint_ext] x y
    } else {
      set from ""
      continue
    }
    set at "[[$decoder getLayer] getName] $x $y"
    if {$from ne "" && $from ne $at} { dict incr ends $from; dict incr ends $at }
    set from $at
  }
  return $ends
}

# does one of the net's pins cover one of the points
proc on_a_pin {net points} {
  foreach iterm [$net getITerms] {
    foreach shape [$iterm getGeometries] {
      lassign $shape on box
      foreach at $points {
        lassign $at layer x y
        if {[$on getName] eq $layer && $x >= [$box xMin] && $x <= [$box xMax] && $y >= [$box yMin] && $y <= [$box yMax]} { return 1 }
      }
    }
  }
  return 0
}

# the router splits wires at its window edges and leaves the split where it lies on a pin.
# read back in, such a wire ends on the pin with no access point in the window: DRT-1231.
# drop those wires so they are routed again. a wire that only ends on a pin at a window edge
# is fine and stays. returns the dropped nets
proc drop_split_wires {} {
  set grid [$::block getGCellGrid]
  foreach x [$grid getGridX] { set on_x($x) 1 }
  foreach y [$grid getGridY] { set on_y($y) 1 }
  set decoder [odb::new_dbWireDecoder]
  set dropped {}
  foreach net [$::block getNets] {
    set wire [$net getWire]
    if {$wire eq "NULL" || [$net getSigType] in {POWER GROUND}} continue
    set splits {}
    dict for {at count} [wire_ends $wire $decoder] {
      lassign $at layer x y
      if {$count > 1 && ([info exists on_x($x)] || [info exists on_y($y)])} { lappend splits $at }
    }
    if {![llength $splits] || ![on_a_pin $net $splits]} continue
    odb::dbWire_destroy $wire
    lappend dropped [$net getName]
  }
  odb::delete_dbWireDecoder $decoder
  return $dropped
}

# {iterm buffers name} for each endpoint that can take some. ::no_setup gets the others
proc plan_round {work} {
  set plan {}
  foreach item [lsort -real -index 1 $work] {
    lassign $item name slack corner pin
    set per [expr {[info exists ::gain($corner)] ? $::gain($corner) : 12}]
    set want [expr {max(1, int(($::target - $slack) / $per))}]
    set spare [expr {int(([setup_slack $pin] - $::setup_keep) / $::setup_cost)}]
    if {$spare < 1} { lappend ::no_setup $name; continue }
    lappend plan [list [sta::sta_to_db_pin $pin] [expr {min($want, $spare, 3)}] $name]
  }
  return $plan
}

# returns the buffers added. ::no_room gets endpoints without a gap close enough
proc add_buffers {plan} {
  set added 0
  array unset ::touched
  foreach step $plan {
    lassign $step iterm count name
    for {set i 0} {$i < $count} {incr i} {
      if {![buffer_pin $iterm]} { lappend ::no_room $name; break }
      incr added
    }
  }
  foreach key [array names ::touched] { est::estimate_parasitic_net [sta::db_net_to_sta $::touched($key)] }
  return $added
}

# buffer in rounds until every endpoint has the target or nothing more fits. returns the buffers
proc fix_hold {} {
  set todo [dict keys [short_on_hold $::below]]
  set buffers 0
  for {set round 1} {$round <= $::rounds} {incr round} {
    set now [short_on_hold $::target]
    # a net that lost a load gets faster, so its other endpoints can drop under the limit too
    dict for {name item} $now { if {[lindex $item 0] < $::below && $name ni $todo} { lappend todo $name } }
    set work {}
    foreach name $todo {
      if {[dict exists $now $name] && $name ni $::no_room && $name ni $::no_setup} {
        lappend work [list $name {*}[dict get $now $name]]
      }
    }
    if {![llength $work]} break
    set added [add_buffers [plan_round $work]]
    incr buffers $added
    puts "hold_eco: round $round, $added buffers for [llength $work] endpoints, hold [wns min] ps, setup [wns max] ps"
    if {!$added} break
  }
  return $buffers
}

# {nets with wires, nets to route}
proc wire_counts {} {
  set bare 0
  set kept 0
  foreach net [$::block getNets] {
    if {[$net getSigType] in {POWER GROUND} || [$net getITermCount] + [$net getBTermCount] < 2} continue
    if {[$net getWire] eq "NULL"} { incr bare } else { incr kept }
  }
  return [list $kept $bare]
}

proc eco_summary {buffers} {
  lassign [wire_counts] kept bare
  set area [expr {$buffers * double($::width) * [$::master getHeight] / 1e6}]
  puts "hold_eco: $buffers $::cell added, [format %.0f $area] um2"
  puts "hold_eco: $kept nets keep their wires, $bare to route"
  puts "hold_eco: estimate before routing: setup [wns max] ps, hold [wns min] ps, [dict size [short_on_hold $::below]] endpoints under $::below ps"
  puts "hold_eco: no gap within $::reach um: [llength $::no_room], too little setup: [llength $::no_setup]"
}

proc save_eco {} {
  set sdc [file rootname $::out].sdc
  write_db $::out
  file copy -force $::env(RESULTS_DIR)/eco_base.sdc $sdc
  file mtime $sdc [clock seconds]
  puts "hold_eco: $::out"
}

proc load_eco {} {
  if {$::env(PD_STAGE) ne "eco_base"} { error "hold_eco: run it on eco_base, made by orfs-macros/eco_copy.sh" }
  set ::block [ord::get_db_block]
  set ::master [[ord::get_db] findMaster $::cell]
  if {$::master eq "NULL"} { error "hold_eco: no cell $::cell" }
  set ::width [$::master getWidth]
  set ::no_room {}
  set ::no_setup {}
  read_spef $::env(RESULTS_DIR)/eco_base.spef
  set_propagated_clock [all_clocks]
}

proc hold_eco {} {
  load_eco
  find_gaps
  set split [drop_split_wires]
  puts "hold_eco: [llength $split] wires split on a pin are dropped: $split"
  puts "hold_eco: before, setup [wns max] ps, hold [wns min] ps, [dict size [short_on_hold $::below]] endpoints under $::below ps"
  set congestion [expr {"-allow_congestion" in $::env(GLOBAL_ROUTE_ARGS) ? "-allow_congestion" : ""}]
  global_route -start_incremental {*}$congestion
  set buffers [fix_hold]
  global_route -end_incremental {*}$congestion
  check_placement -verbose
  puts "hold_eco: placement legal"
  eco_summary $buffers
  save_eco
}

hold_eco
