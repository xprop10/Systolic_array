# Compare placed checkpoints in microns. Skip buffer/inverter chains to
# measure pin-to-logic distance independently of inserted IO buffers.
# VARIANT=byte_direct openroad -exit orfs-macros/placement_metrics.tcl
set variant $::env(VARIANT)
read_db build/pd/results/asap7/array_top/$variant/3_place.odb
set block [ord::get_db_block]
set dbu [$block getDbUnitsPerMicron]
set die [$block getDieArea]
file mkdir build/study
set f [open build/study/$variant.tsv w]
puts $f "D [$die dx] [$die dy] $dbu"
foreach inst [$block getInsts] {
  set m [$inst getMaster]
  set bb [$inst getBBox]
  set name [string map [list "\\" ""] [$inst getName]]
  if {[$m isBlock]} {
    if {[regexp {g_tr\[(\d)\].g_tc\[(\d)\]} $name -> r c]} {
      set id T$r$c
    } elseif {[regexp {g_buf\[(\d)\]} $name -> bank]} {
      set id [lindex {A0 A1 A2 A3 W0 W1 R0 R1} $bank]
    } else {error "unknown macro $name"}
    puts $f "M $id [$bb xMin] [$bb yMin] [expr {[$bb xMax]-[$bb xMin]}] [expr {[$bb yMax]-[$bb yMin]}]"
  } else {
    set role [lindex [split $name /] 0]
    if {$role ni {u_host u_requant u_scheduler u_csr u_array}} {set role other}
    set x [expr {([$bb xMin]+[$bb xMax])/(2*$dbu)}]
    set y [expr {([$bb yMin]+[$bb yMax])/(2*$dbu)}]
    incr bins($role,$x,$y) [expr {[expr {[$bb xMax]-[$bb xMin]}]*[expr {[$bb yMax]-[$bb yMin]}]}]
    incr area($role) [expr {[expr {[$bb xMax]-[$bb xMin]}]*[expr {[$bb yMax]-[$bb yMin]}]}]
  }
}
foreach k [array names bins] {puts $f "C [join [split $k ,]] $bins($k)"}
foreach role [array names area] {puts "AREA $role [expr {$area($role)/double($dbu*$dbu)}]"}
foreach group [$block getGroups] {
  if {[$group getRegion] eq "NULL"} continue
  foreach box [[$group getRegion] getBoundaries] {
    puts $f "R [$group getName] [$box xMin] [$box yMin] [expr {[$box xMax]-[$box xMin]}] [expr {[$box yMax]-[$box yMin]}]"
  }
}
set length 0
foreach net [$block getNets] {
  if {[$net getSigType] ne "SIGNAL" || [$net getITermCount]+[$net getBTermCount] < 2} continue
  set box [$net getTermBBox]
  incr length [expr {[expr {[$box xMax]-[$box xMin]}]+[expr {[$box yMax]-[$box yMin]}]}]
}
puts "SIGNAL_HPWL [expr {$length/double($dbu)}]"
proc visit {net dir depth} {
 if {$depth > 16 || $net eq "NULL"} return
 foreach it [$net getITerms] {
  if {[$it getIoType] ne $dir} continue
  set inst [$it getInst]
  if {[regexp {^(BUF|INV)} [[$inst getMaster] getName]]} {
   foreach ot [$inst getITerms] {
    if {[$ot getIoType] ne $dir && [$ot getSigType] eq "SIGNAL"} {visit [$ot getNet] $dir [expr {$depth+1}]}
   }
  } else {
   set bb [$inst getBBox]
   foreach ax {x y} {lappend ::coords($ax) [expr {([$bb ${ax}Min]+[$bb ${ax}Max])/2}]}
  }
 }
}
set total 0
set counts {}
foreach pin [$block getBTerms] {
 if {[$pin getSigType] ni {SIGNAL CLOCK}} continue
 set bb [$pin getBBox]
 foreach ax {x y} {set coords($ax) [list [expr {([$bb ${ax}Min]+[$bb ${ax}Max])/2}]]}
 puts $f "P [$pin getName] $coords(x) $coords(y)"
 if {[$pin getName] in {i_clk i_clk_io i_rstn}} continue
 visit [$pin getNet] [$pin getIoType] 0
 foreach ax {x y} {incr total [expr {[tcl::mathfunc::max {*}$coords($ax)]-[tcl::mathfunc::min {*}$coords($ax)]}]}
 dict incr counts [$pin getFirstPinPlacementStatus]
}
puts "IO_SPAN [expr {$total/double($dbu)}] $counts"
close $f
