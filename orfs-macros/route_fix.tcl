# post-route repair of m4 and m1/v1 spacing the router can't see, a POST_DETAIL_ROUTE_TCL hook:
# m4_fix.py and v1_fix.py read the routed def and write patches, wire_patch adds them.
# nets they can't patch are ripped up and routed again, at most 3 times

# add a rectangle of metal to a net's wire
proc wire_patch {layer name x0 y0 x1 y1} {
  set net [find_routed_net $name]
  if {$net eq "NULL" || [$net getWire] eq "NULL"} { error "route_fix: no routed net $name" }
  set y [expr {($y0 + $y1) / 2}]
  set encoder [odb::new_dbWireEncoder]
  odb::dbWireEncoder_append $encoder [$net getWire]
  odb::dbWireEncoder_newPath $encoder [[ord::get_db_tech] findLayer $layer] ROUTED
  odb::dbWireEncoder_addPoint $encoder $x0 $y
  odb::dbWireEncoder_addRect $encoder 0 [expr {$y0 - $y}] [expr {$x1 - $x0}] [expr {$y1 - $y}]
  odb::dbWireEncoder_end $encoder
  odb::delete_dbWireEncoder $encoder
}

# def names escape brackets, the database may not
proc find_routed_net {name} {
  set block [ord::get_db_block]
  set net [$block findNet $name]
  if {$net ne "NULL"} { return $net }
  return [$block findNet [string map {\\ {}} $name]]
}

# nets in the "left ..." lines of the fixers' output
proc route_fix_stuck {report} {
  set nets {}
  foreach line [split $report \n] {
    if {![regexp {^\s+left \S+ at .*: (\S+) / (\S+)$} $line -> a b]} continue
    foreach name [list $a $b] {
      if {$name ne "None" && $name ni $nets} { lappend nets $name }
    }
  }
  return $nets
}

# run both fixers and add their patches. returns what they printed
proc route_fix_patch {here} {
  set def [file join $::env(OBJECTS_DIR) route_fix.def]
  set lefs [concat $::env(TECH_LEF) $::env(SC_LEF) [env_var_or_empty ADDITIONAL_LEFS]]
  set report ""
  write_def $def
  foreach fix {m4_fix v1_fix} {
    set patches [file join $::env(OBJECTS_DIR) $fix.tcl]
    set out [exec python3 $here/$fix.py $def {*}$lefs --tcl $patches 2>@1]
    puts $out
    append report $out \n
    source $patches
  }
  file delete $def
  return $report
}

proc route_fix_reroute {names} {
  set block [ord::get_db_block]
  foreach name $names {
    set net [$block findNet [string map {\\ {}} $name]]
    if {$net ne "NULL" && [$net getWire] ne "NULL"} { odb::dbWire_destroy [$net getWire] }
  }
  detailed_route {*}[expr {[info exists ::all_args] ? $::all_args : {-verbose 1}}]
}

proc route_fix {here} {
  for {set round 1} {1} {incr round} {
    set stuck [route_fix_stuck [route_fix_patch $here]]
    if {![llength $stuck]} return
    if {$round > 3} {
      puts "route_fix: WARNING pairs left after 3 reroutes, on [join $stuck {, }]: klayout drc will flag them"
      return
    }
    puts "route_fix: round $round, rerouting [join $stuck {, }]"
    route_fix_reroute $stuck
  }
}

route_fix [file dirname [file normalize [info script]]]
