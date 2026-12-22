# in the OpenROAD window: the pe tiles' own cells in place of their boxes, wires hidden
#   source orfs-macros/show_cells.tcl
# only the open window changes: close it without saving

# the tile's logic cells as {master x y orient ...}, fillers and taps left out
proc read_tile_cells {def} {
  set turn {N R0 S R180 W R90 E R270 FN MY FS MX FW MXR90 FE MYR90}
  set cells {}
  set missing {}
  set scale 1
  set f [open $def]
  while {[gets $f line] >= 0 && ![string match "END COMPONENTS*" $line]} {
    if {[regexp {^UNITS DISTANCE MICRONS (\d+)} $line -> units]} {
      set scale [expr {double([[ord::get_db_block] getDbUnitsPerMicron]) / $units}]
    } elseif {[regexp {^\s+- \S+ (\S+) .*(?:PLACED|FIXED) \( (-?\d+) (-?\d+) \) (\S+)} $line -> name x y way]} {
      if {[regexp {^(FILLER|DECAP|TAPCELL)} $name]} { continue }
      if {![info exists master($name)]} { set master($name) [[ord::get_db] findMaster $name] }
      if {$master($name) eq "NULL"} { dict incr missing $name; continue }
      lappend cells $master($name) [expr {round($x * $scale)}] [expr {round($y * $scale)}] [dict get $turn $way]
    }
  }
  close $f
  if {[llength $missing]} { puts "show_cells: not in this design's library, left out: $missing" }
  return $cells
}

# draw the cells where a tile stands, turned the way it is
proc fill_tile {tile cells prefix} {
  set outer [$tile getTransform]
  set i 0
  foreach {master x y way} $cells {
    set inst [odb::dbInst_create [ord::get_db_block] $master "$prefix/$i"]
    $inst setOrient $way
    $inst setLocation $x $y
    set at [$inst getTransform]
    $at concat $outer
    $inst setTransform $at
    $inst setPlacementStatus PLACED
    incr i
  }
}

proc show_only_cells {} {
  gui::set_display_controls "Nets/*" visible false
  gui::set_display_controls "Instances/*" visible true
  gui::set_display_controls "Instances/Macro" visible false
  gui::set_display_controls "Instances/Physical/*" visible false
  gui::set_display_controls "Misc/Instances/*" visible false
  gui::set_display_controls "Blockages/*" visible false
}

proc show_cells {} {
  set block [ord::get_db_block]
  set variant [expr {[info exists ::env(TILE_VARIANT)] ? $::env(TILE_VARIANT) : "pe_tile_98_final"}]
  if {[$block findInst "u_tile_cells/0/0"] ne "NULL"} { puts "show_cells: already shown"; return }
  set cells [read_tile_cells [file normalize $::env(RESULTS_DIR)/../../pe_tile/$variant/6_final.def]]
  set n 0
  foreach inst [$block getInsts] {
    if {[[$inst getMaster] getName] ne "pe_tile"} continue
    fill_tile $inst $cells "u_tile_cells/$n"
    incr n
  }
  puts "show_cells: [expr {[llength $cells] / 4}] cells in each of $n tiles"
  show_only_cells
}

show_cells
