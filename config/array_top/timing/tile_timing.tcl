# POST_CTS_TCL: slack on the links between tiles, beside the budgets the tile was released with.
# real pin to pin sta: the tile's own io delays here would charge launch and setup twice
namespace eval tile_report {
  # bus -> min, max input delay in the released tile's sdc
  proc budgets {} {
    set found {}
    set file [open $::env(PE_RELEASE_SDC) r]
    while {[gets $file line] >= 0} {
      if {[regexp {^set_input_delay ([0-9.]+) .* -(min|max) .*get_ports \{(i_[a-z_]+)} $line -> delay kind bus]} {
        dict set found $bus $kind $delay
      }
    }
    close $file
    return $found
  }

  # bus -> input pins fed by another tile: column 0 and row 0 take the array's own inputs
  proc links {} {
    set found {}
    foreach inst [get_cells -hierarchical -quiet *] {
      if {![regexp {g_tr\[([0-3])\]\.g_tc\[([0-3])\]\.u_tile$} [get_full_name $inst] -> r c]} continue
      foreach pin [get_pins -of_objects $inst] {
        if {![regexp {/(i_a_left|i_a_sel_left|i_psum_top|i_w_top)\[} [get_full_name $pin] -> bus]} continue
        if {($bus in {i_a_left i_a_sel_left} ? $c : $r) > 0} { dict lappend found $bus $pin }
      }
    }
    return $found
  }

  # {slack endpoint} of the worst path into the pins
  proc worst {bus pins kind} {
    set path [lindex [find_timing_paths -to $pins -path_delay $kind -sort_by_slack -group_path_count 1] 0]
    if {$path eq ""} { error "No timed $kind path for $bus" }
    return [list [format %.2f [get_property $path slack]] [get_full_name [get_property $path endpoint]]]
  }

  proc write {} {
    set budgets [budgets]
    set links [links]
    set out [open [file join $::env(REPORTS_DIR) tile_links.rpt] w]
    puts $out "PS | Bus  bits  released input min/max  linked hold/setup slack  worst endpoints"
    foreach {bus width} {i_a_left 32 i_a_sel_left 4 i_psum_top 152 i_w_top 32} {
      set pins [dict get $links $bus]
      if {[llength $pins] != 12 * $width} { error "Incomplete tile links on $bus" }
      lassign [worst $bus $pins min] hold hold_end
      lassign [worst $bus $pins max] setup setup_end
      puts $out [join [list $bus [llength $pins] [dict get $budgets $bus min] [dict get $budgets $bus max] \
        $hold $setup $hold_end $setup_end] "  "]
    }
    close $out
  }
}

tile_report::write
namespace delete tile_report
