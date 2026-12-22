# soft blockages in the channels between the pe tiles, macros.tcl calls this last

# lower left corners and size of the tiles: {xs ys width height}
proc tile_grid {} {
  set xs {}
  set ys {}
  foreach inst [[ord::get_db_block] getInsts] {
    if {![[$inst getMaster] isBlock] || ![regexp {g_tr.*g_tc} [$inst getName]]} continue
    set box [$inst getBBox]
    lappend xs [$box xMin]
    lappend ys [$box yMin]
  }
  return [list [lsort -integer -unique $xs] [lsort -integer -unique $ys] [$box getDX] [$box getDY]]
}

proc soft_blockage {x0 y0 x1 y1} {
  [odb::dbBlockage_create [ord::get_db_block] $x0 $y0 $x1 $y1] setSoft
}

proc block_channels {} {
  lassign [tile_grid] xs ys w h
  set left [lindex $xs 0]
  set bottom [lindex $ys 0]
  set right [expr {[lindex $xs end] + $w}]
  set top [expr {[lindex $ys end] + $h}]
  foreach a [lrange $xs 0 end-1] b [lrange $xs 1 end] { soft_blockage [expr {$a + $w}] $bottom $b $top }
  foreach a [lrange $ys 0 end-1] b [lrange $ys 1 end] { soft_blockage $left [expr {$a + $h}] $right $b }
  puts "fp: soft blockages in [expr {[llength $xs] + [llength $ys] - 2}] grid channels"
}

block_channels
