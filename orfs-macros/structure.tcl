# what the netlist is made of: area by block, cells, registers, fanout, redundant flops
#   pd -d array_top -v RUN tcl final orfs-macros/structure.tcl

# register name without yosys's suffix, bit indices folded
proc clean {name} {
  regsub {\$_.*$} [string map {\\ ""} $name] "" name
  regsub -all {\[\d+\]} $name {[*]} name
  return $name
}

# net on a pin, "" for none
proc pin_net {inst pin} {
  set iterm [$inst findITerm $pin]
  if {$iterm eq "NULL" || [$iterm getNet] eq "NULL"} { return "" }
  return [[$iterm getNet] getName]
}

proc is_icg {inst} { return [string match ICG* [[$inst getMaster] getName]] }

# top-level block an instance is in
proc block_of {inst} {
  set top [lindex [split [string map {\\ ""} [$inst getName]] "/."] 0]
  return [expr {[string match u_* $top] ? $top : "other"}]
}

proc area_by_block {insts} {
  set dbu [[ord::get_db_block] getDbUnitsPerMicron]
  set area [dict create]
  foreach inst $insts {
    set master [$inst getMaster]
    set block [block_of $inst]
    set um2 [expr {double([$master getWidth]) * [$master getHeight] / ($dbu * $dbu)}]
    dict set area $block [expr {([dict exists $area $block] ? [dict get $area $block] : 0) + $um2}]
  }
  return $area
}

proc cell_counts {insts} {
  set cells [dict create]
  foreach inst $insts { dict incr cells [[$inst getMaster] getName] }
  return $cells
}

proc registers_of {insts} {
  return [lmap inst $insts {
    if {![[$inst getMaster] isSequential] || [is_icg $inst]} continue
    set inst
  }]
}

proc register_counts {regs} {
  set flops [dict create]
  foreach inst $regs { dict incr flops [clean [$inst getName]] }
  return $flops
}

# pins on each net, less its driver
proc net_fanout {} {
  set fan [dict create]
  foreach net [[ord::get_db_block] getNets] {
    if {[$net getSigType] in {POWER GROUND}} continue
    dict set fan [$net getName] [expr {[llength [$net getITerms]] - 1}]
  }
  return $fan
}

# gated clock -> enable
proc gate_enables {insts} {
  set enable [dict create]
  foreach inst $insts {
    if {[is_icg $inst]} { dict set enable [pin_net $inst GCLK] [pin_net $inst ENA] }
  }
  return $enable
}

# register -> copies with the same d and the same clock or enable
proc redundant_flops {insts regs} {
  set enable [gate_enables $insts]
  set same [dict create]
  foreach inst $regs {
    set d [pin_net $inst D]
    set clock [pin_net $inst CLK]
    if {[dict exists $enable $clock]} { set clock "EN:[dict get $enable $clock]" }
    if {$d ne ""} { dict lappend same "$d $clock" [clean [$inst getName]] }
  }
  set extra [dict create]
  foreach names [dict values $same] {
    if {[llength $names] > 1} { dict incr extra [lindex $names 0] [expr {[llength $names] - 1}] }
  }
  return $extra
}

# the n largest entries
proc top {title counts {n 15}} {
  puts "\n== $title"
  set shown 0
  foreach {name value} [lsort -stride 2 -index 1 -real -decreasing $counts] {
    puts [format "  %10.0f  %s" $value $name]
    if {[incr shown] == $n} break
  }
}

proc structure {} {
  set insts [[ord::get_db_block] getInsts]
  set regs [registers_of $insts]
  top "Area by block (um2)" [area_by_block $insts]
  top "Cell types (count)" [cell_counts $insts]
  top "Registers (flop count)" [register_counts $regs]
  top "High fanout nets (pins)" [net_fanout]
  top "Redundant flops: same D, same clock or enable" [redundant_flops $insts $regs]
}

structure
