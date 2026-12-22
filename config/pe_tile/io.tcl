# configuration
set io_buses {
  left {buses {i_a_left i_a_sel_left} mirror 1}
  top  {buses {i_psum_top i_w_top}    mirror 1}
}

set io_pins {
  i_clk_adv {edge top at middle}
  i_clk_w0  {edge top at middle}
  i_clk_w1  {edge top at middle}
  i_w_sel   {edge top at middle}
}

set io_layer_horizontal [lindex $::env(PIN_LAYERS) 0]
set io_layer_vertical   [lindex $::env(PIN_LAYERS) 1]
set io_min_tracks $::env(PIN_SPACING_TRACKS)

if {[info exists io_pin_overrides]} {
  set io_pins [dict merge $io_pins $io_pin_overrides]
}

source $::env(PD_DESIGN_TCL)

# validation and planning
proc io_fail {msg} {
  error "io.tcl: $msg"
}

proc io_signals {} {
  lmap bterm [[ord::get_db_block] getBTerms] {
    if {[$bterm getSigType] in {POWER GROUND}} continue
    $bterm getName
  }
}

proc io_bits {bus} {
  set block [ord::get_db_block]
  set bits {}

  for {set i 0} {[$block findBTerm "$bus\[$i\]"] ne "NULL"} {incr i} {
    lappend bits "$bus\[$i\]"
  }

  return $bits
}

# Reorder complete mirror pairs. RTL lane 0 is the top row / left column.
proc io_lane_slots {buses lane} {
  if {$buses eq {i_a_left i_a_sel_left} && [llength $lane] == 9} {
    # A[3:0], bank select, A[7:4].
    return [linsert [lrange $lane 0 7] 4 [lindex $lane 8]]
  }
  if {$buses ne {i_psum_top i_w_top} || [llength $lane] != 46} {
    io_fail "expected 8 activation bits + select or 38 psum bits + 8 weights per PE"
  }
  # Packed psum_link_t has s[19:0] at offsets 0..19 and c[19:2]
  # at 20..37. Keep equal bit weights together on both tile edges.
  set ordered [lrange $lane 0 1]
  for {set bit 2} {$bit < 20} {incr bit} {
    if {$bit == 10} { lappend ordered {*}[lrange $lane 38 45] }
    lappend ordered [lindex $lane $bit] [lindex $lane [expr {$bit + 18}]]
  }
  return $ordered
}

proc io_bus_slots {buses mirror tiles} {
  set slots {}

  # each pe zone holds its buses back to back, in the order given
  for {set pe 0} {$pe < $tiles} {incr pe} {
    set lane {}
    foreach bus $buses {
      set far [expr {$mirror ? [string trimright [mirror $bus] *] : ""}]
      set bits [io_bits $bus]
      set n [expr {[llength $bits] / $tiles}]

      foreach bit [lrange $bits [expr {$pe * $n}] [expr {($pe + 1) * $n - 1}]] {
        lappend lane [list $bit [expr {$mirror ? [string map [list $bus $far] $bit] : ""}]]
      }
    }
    if {[info exists ::env(PE_LANE_IO)] && $::env(PE_LANE_IO)} {
      set lane [io_lane_slots $buses $lane]
    }
    lappend slots {*}$lane
  }

  return $slots
}

proc io_plan {buses pins tiles} {
  set edges {left right top bottom}
  set owner [dict create]

  set claim {{pin by} {
    upvar owner owner
    if {[dict exists $owner $pin]} {
      io_fail "$pin is in [dict get $owner $pin] and $by"
    }
    dict set owner $pin $by
  }}

  set plan [dict create]

  dict for {edge group} $buses {
    if {$edge ni $edges} {
      io_fail "edge '$edge' (left right top bottom)"
    }

    set mirror [dict get $group mirror]

    foreach bus [dict get $group buses] {
      set bits [io_bits $bus]

      if {![llength $bits]} {
        io_fail "bus $bus on $edge: no such bus"
      }

      if {[llength $bits] % $tiles} {
        io_fail "bus $bus: [llength $bits] bits don't split into $tiles pes"
      }

      set fars {}

      if {$mirror} {
        set far [string trimright [mirror $bus] *]

        if {$far eq ""} {
          io_fail "bus $bus on $edge has mirror 1 but no mirror name (i_x_<edge> / o_x_<edge>)"
        }

        set fars [io_bits $far]

        if {[llength $fars] != [llength $bits]} {
          io_fail "bus $bus has [llength $bits] bits, its mirror $far [llength $fars]"
        }
      }

      foreach bit $bits {
        apply $claim $bit "$edge's bus $bus"
      }

      foreach bit $fars {
        apply $claim $bit "the mirror of $edge's bus $bus"
      }
    }

    dict set plan $edge [io_bus_slots [dict get $group buses] $mirror $tiles]
  }

  set spots [dict create]

  dict for {pin where} $pins {
    if {[[ord::get_db_block] findBTerm $pin] eq "NULL"} {
      io_fail "pin $pin: no such pin"
    }

    set edge [dict get $where edge]

    if {$edge ni $edges} {
      io_fail "pin $pin: edge '$edge' (left right top bottom)"
    }

    set at [dict get $where at]
    set at [dict get [dict merge [list $at $at] {start 0.0 middle 0.5 end 1.0}] $at]

    if {![string is double -strict $at] || $at < 0 || $at > 1} {
      io_fail "pin $pin: at '$at' (start middle end or 0..1)"
    }

    apply $claim $pin "the single pins"
    dict lappend spots $edge [list $at $pin]
  }

  dict for {edge list} $spots {
    set slots [expr {[dict exists $plan $edge] ? [dict get $plan $edge] : {}}]
    set n [llength $slots]
    set added 0

    foreach spot [lsort -real -index 0 $list] {
      set slots [linsert $slots [expr {int([lindex $spot 0] * $n) + $added}] [list [lindex $spot 1] ""]]
      incr added
    }

    dict set plan $edge $slots
  }

  set missing [lmap pin [io_signals] {
    if {[dict exists $owner $pin]} continue
    set pin
  }]

  if {[llength $missing]} {
    io_fail "no edge for [join $missing {, }]: add them to io_buses or io_pins"
  }

  return $plan
}

# geometry
proc io_edge_for {origin step n g} {
  ord::dbu_to_microns [expr {2 * $origin + $n * $g * $step}]
}

proc io_spread {edge layer n min} {
  set axis [dict get {left Y right Y top X bottom X} $edge]
  set grid [[ord::get_db_block] findTrackGrid [[ord::get_db_tech] findLayer $layer]]

  lassign [$grid getGridPattern$axis 0] origin t step

  # real pitch over the edge minus a 2% margin, each pin snapped to a track:
  # neighbours stay floor(pitch) or more tracks apart, and a mirror pair shares these positions
  set m [expr {int(0.02 * ($t - 1))}]
  set pitch [expr {double($t - 1 - 2 * $m) / max($n - 1, 1)}]
  set g [expr {int($pitch)}]

  puts [format "io.tcl: %-6s %3d pins every %.2f %s tracks (%.3f um); %d tracks needs %.2f um" $edge $n $pitch \
    $layer [ord::dbu_to_microns [expr {int($pitch * $step)}]] [expr {$g + 1}] [io_edge_for $origin $step $n [expr {$g + 1}]]]

  if {$g < $min} {
    io_fail [format "%d pins %d %s tracks apart (PIN_SPACING_TRACKS) need a %.2f um %s edge,\
      lengthen it in DIE_AREA and CORE_AREA" $n $min $layer [io_edge_for $origin $step $n $min] $edge]
  }

  set at {}

  for {set i 0} {$i < $n} {incr i} {
    set k [expr {$m + int(round($i * $pitch))}]

    if {$axis eq "Y"} {
      set k [expr {$t - 1 - $k}]
    }

    lappend at [ord::dbu_to_microns [expr {$origin + $k * $step}]]
  }

  return $at
}

proc io_on_edge {edge pos} {
  set die [[ord::get_db_block] getDieArea]
  set w [ord::dbu_to_microns [$die dx]]
  set h [ord::dbu_to_microns [$die dy]]

  dict get [list left "0 $pos" right "$w $pos" top "$pos $h" bottom "$pos 0"] $edge
}

# placement and dry run
proc io_apply {plan layers min dry} {
  if {$dry} {
    puts [format "%-20s %-6s %-4s %4s %9s %9s   %s" pin edge lyr slot x_um y_um "mirror (edge)"]
  }

  dict for {edge slots} $plan {
    set layer [lindex $layers [expr {$edge in {left right} ? 0 : 1}]]
    set far [opposite $edge]
    set i 0

    foreach slot $slots pos [io_spread $edge $layer [llength $slots] $min] {
      lassign $slot pin counterpart

      if {$dry} {
        puts [format "%-20s %-6s %-4s %4d %9.3f %9.3f   %s" $pin $edge $layer $i {*}[io_on_edge $edge $pos] \
          [expr {$counterpart eq "" ? "-" : "$counterpart ($far)"}]]
      } else {
        foreach p [list $pin $counterpart] side [list $edge $far] {
          if {$p ne ""} {
            place_pin -pin_name $p -layer $layer -location [io_on_edge $side $pos] -force_to_die_boundary
          }
        }
      }

      incr i
    }
  }
}

# execution
io_apply [io_plan $io_buses $io_pins $::env(ARRAY_TILE)] [list $io_layer_horizontal $io_layer_vertical] \
  $io_min_tracks [expr {[info exists ::env(IO_DRY_RUN)] && $::env(IO_DRY_RUN) eq "1"}]
