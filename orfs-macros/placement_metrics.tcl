# placed checkpoint metrics, to compare variants.
# io span follows pins through buffer/inverter chains, so inserted io buffers don't count.
# tsv rows, dbu unless noted: D die, M macro, C role x_um y_um cell_area, R region, P pin
# VARIANT=byte_direct openroad -exit orfs-macros/placement_metrics.tcl
set variant $::env(VARIANT)
read_db build/pd/results/asap7/array_top/$variant/3_place.odb
set block [ord::get_db_block]
set dbu [$block getDbUnitsPerMicron]
file mkdir build/study
set out [open build/study/$variant.tsv w]

proc dx {box} { expr {[$box xMax] - [$box xMin]} }
proc dy {box} { expr {[$box yMax] - [$box yMin]} }
proc rect {box} { list [$box xMin] [$box yMin] [dx $box] [dy $box] }
proc center {box} {
  list [expr {([$box xMin] + [$box xMax]) / 2}] [expr {([$box yMin] + [$box yMax]) / 2}]
}
proc spread {vals} { expr {[tcl::mathfunc::max {*}$vals] - [tcl::mathfunc::min {*}$vals]} }

# logic cells a pin reaches through buffers and inverters.
# dir is the pin's own direction: sinks for an input, drivers for an output.
proc reach {net dir {depth 0}} {
  set pts {}
  if {$net eq "NULL" || $depth > 16} { return $pts }
  foreach it [$net getITerms] {
    if {[$it getIoType] ne $dir} continue
    set inst [$it getInst]
    if {![regexp {^(BUF|INV)} [[$inst getMaster] getName]]} {
      lappend pts [center [$inst getBBox]]
      continue
    }
    foreach next [$inst getITerms] {
      if {[$next getIoType] ne $dir && [$next getSigType] eq "SIGNAL"} {
        lappend pts {*}[reach [$next getNet] $dir [expr {$depth + 1}]]
      }
    }
  }
  return $pts
}

set die [$block getDieArea]
puts $out "D [dx $die] [dy $die] $dbu"

# macros by name, cell area by role in 1 um bins
set banks {A0 A1 A2 A3 W0 W1 R0 R1}
set roles {u_host u_requant u_scheduler u_csr u_array}
set bins {}
set area {}
foreach inst [$block getInsts] {
  set name [string map {\\ ""} [$inst getName]]
  set box [$inst getBBox]
  if {[[$inst getMaster] isBlock]} {
    if {[regexp {g_tr\[(\d)\].g_tc\[(\d)\]} $name -> r c]} {
      set id T$r$c
    } elseif {[regexp {g_buf\[(\d)\]} $name -> b]} {
      set id [lindex $banks $b]
    } else {
      error "unknown macro $name"
    }
    puts $out "M $id [rect $box]"
    continue
  }
  set role [lindex [split $name /] 0]
  if {$role ni $roles} { set role other }
  lassign [center $box] x y
  set a [expr {[dx $box] * [dy $box]}]
  dict incr bins "$role [expr {$x / $dbu}] [expr {$y / $dbu}]" $a
  dict incr area $role $a
}
dict for {key a} $bins { puts $out "C $key $a" }
dict for {role a} $area { puts "AREA $role [expr {$a / double($dbu * $dbu)}]" }

foreach group [$block getGroups] {
  set region [$group getRegion]
  if {$region eq "NULL"} continue
  foreach box [$region getBoundaries] { puts $out "R [$group getName] [rect $box]" }
}

set hpwl 0
foreach net [$block getNets] {
  if {[$net getSigType] ne "SIGNAL" || [$net getITermCount] + [$net getBTermCount] < 2} continue
  set box [$net getTermBBox]
  incr hpwl [expr {[dx $box] + [dy $box]}]
}
puts "SIGNAL_HPWL [expr {$hpwl / double($dbu)}]"

# io span: x + y extent of each pin and the logic it reaches
set span 0
set status {}
foreach pin [$block getBTerms] {
  if {[$pin getSigType] ni {SIGNAL CLOCK}} continue
  set p [center [$pin getBBox]]
  puts $out "P [$pin getName] [join $p]"
  if {[$pin getName] in {i_clk i_clk_io i_rstn}} continue
  set pts [list $p {*}[reach [$pin getNet] [$pin getIoType]]]
  incr span [spread [lmap pt $pts {lindex $pt 0}]]
  incr span [spread [lmap pt $pts {lindex $pt 1}]]
  dict incr status [$pin getFirstPinPlacementStatus]
}
puts "IO_SPAN [expr {$span / double($dbu)}] $status"
close $out
