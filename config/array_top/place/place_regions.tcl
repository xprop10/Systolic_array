# PRE_GLOBAL_PLACE_TCL: hold blocks inside their boxes for global placement.
# REQUANT_REGION and SCHED_REGION: x0 y0 x1 y1 in um, empty for no box. the box sets the density:
# gpl fills it past PLACE_DENSITY when its cells need the room. release_regions.tcl drops the
# boxes before anything is buffered or legalized
source $::env(PD)/tcl/seed_place.tcl

# a box in um to dbu, on whole sites and rows
proc snap_box {box} {
  set block [ord::get_db_block]
  set site [[lindex [$block getRows] 0] getSite]
  set core [$block getCoreArea]
  set snapped {}
  foreach um $box step {getWidth getHeight getWidth getHeight} origin {xMin yMin xMin yMin} {
    set d [$site $step]
    set o [$core $origin]
    lappend snapped [expr {$o + round(([ord::microns_to_dbu $um] - $o) / double($d)) * $d}]
  }
  return $snapped
}

# a cell the seed left outside starts at the nearest edge. returns 1 if it moved
proc move_inside {inst box} {
  lassign $box x0 y0 x1 y1
  lassign [$inst getLocation] x y
  set nx [expr {min(max($x, $x0), $x1 - [[$inst getMaster] getWidth])}]
  set ny [expr {min(max($y, $y0), $y1 - [[$inst getMaster] getHeight])}]
  if {$nx == $x && $ny == $y} { return 0 }
  $inst setLocation $nx $ny
  return 1
}

# members, less the cells matching skip, start inside the box
proc place_region {name box members {skip {}}} {
  if {![llength $box]} return
  set block [ord::get_db_block]
  set snapped [snap_box $box]
  set region [odb::dbRegion_create $block $name]
  odb::dbBox_create $region {*}$snapped
  set group [odb::dbGroup_create $region $name]
  set area 0
  set count 0
  set moved 0
  foreach inst [$block getInsts] {
    set cell [$inst getName]
    if {![string match $members $cell] || [$inst isFixed]} continue
    if {$skip ne "" && [string match $skip $cell]} continue
    $group addInst $inst
    set area [expr {$area + double([[$inst getMaster] getWidth]) * [[$inst getMaster] getHeight]}]
    incr count
    incr moved [move_inside $inst $snapped]
  }
  if {!$count} { error "place_region $name: no $members cells" }
  lassign $snapped x0 y0 x1 y1
  puts [format "place_region %s: %d cells in %s um, %.0f%% full, %d moved in" $name $count \
    [lmap v $snapped {ord::dbu_to_microns $v}] [expr {100 * $area / (double($x1 - $x0) * ($y1 - $y0))}] $moved]
}

# the boxes go in right after the seed
rename pd_seed_cells regions_seed_cells
proc pd_seed_cells {file} {
  regions_seed_cells $file
  place_region requant $::env(REQUANT_REGION) u_requant/*
  # o_rq is the long wire to requant: its registers sit wherever that wire wants them
  place_region scheduler $::env(SCHED_REGION) u_scheduler/* {u_scheduler/o_rq\\\[*}
}
