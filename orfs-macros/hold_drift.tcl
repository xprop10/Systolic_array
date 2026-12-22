# why hold got worse between global route and the routed wires
# run on final first (picks the failing paths), then on grt (same paths, prints the comparison):
#   pd -d array_top -v RUN tcl final orfs-macros/hold_drift.tcl
#   pd -d array_top -v RUN tcl grt orfs-macros/hold_drift.tcl
# HOLD_PATHS=100: how many paths. writes reports/.../hold_drift_{final,grt}.tcl and hold_drift.rpt
# paths come from report_checks, wire loads from report_net, lengths from report_wire_length
proc plain {name} { string map {\\ {}} $name }
proc text {script} { sta::with_output_to_variable out $script; return $out }

# report_checks text -> launch clock, data and capture clock times, and each clock cell's load and delay
proc trace_path {from to corner start_inst} {
  set out [text [list report_checks -path_delay min -format full_clock_expanded -fields {slew cap} \
    -digits 3 -from $from -to $to {*}[scene $corner]]]
  set d [dict create launch 0 arrive 0 capture 0 need 0 slack "" cells {}]
  set part launch
  foreach line [split $out \n] {
    if {[regexp {([-\d.]+)\s+[\^v] (\S+)/(\S+) \((\S+)\)} $line -> time inst pin cell]} {
      set nums [regexp -all -inline {[-\d.]+(?=\s)} [lindex [split $line ^v] 0]]
      if {$part eq "launch" && [plain $inst] eq [plain $start_inst]} {
        dict set d launch $time
        set part data
      }
      if {$part eq "capture"} { dict set d capture $time }
      if {$part ne "data" && [llength $nums] == 4} { dict set d cells [plain $inst/$pin] [list $part {*}$nums] }
    } elseif {[regexp {([-\d.]+)\s+data arrival time} $line -> v] && $part ne "capture"} {
      dict set d arrive $v
      set part capture
    } elseif {[regexp {([-\d.]+)\s+data required time} $line -> v]} {
      dict set d need $v
    } elseif {[regexp {([-\d.]+)\s+slack} $line -> v]} {
      dict set d slack $v
    }
  }
  return $d
}

# final's failing endpoints, worst first: {slack corner start end}
proc failing_paths {limit} {
  set picks {}
  foreach corner [corners] {
    foreach item [sta_failing min $corner] {
      lassign $item slack path
      lappend picks [list $slack $corner [get_full_name [get_property $path startpoint]] \
        [get_full_name [get_property $path endpoint]]]
    }
  }
  return [lrange [lsort -real -index 0 $picks] 0 $limit-1]
}

# ::cell_of, instance name -> cell: names carry brackets and slashes get_pins would read as patterns
proc index_cells {} {
  foreach cell [get_cells -hierarchical *] { set ::cell_of([plain [get_full_name $cell]]) $cell }
}

proc find_pin {name} {
  set name [plain $name]
  if {![info exists ::cell_of([file dirname $name])]} { return [get_ports -quiet $name] }
  foreach pin [get_pins -of_objects $::cell_of([file dirname $name])] {
    if {[plain [get_full_name $pin]] eq $name} { return $pin }
  }
  return {}
}

# worst setup slack into a pin, "" for none
proc setup_into {pin} {
  set worst ""
  foreach path [find_timing_paths -path_delay max -to $pin] {
    set slack [ui_ps [get_property $path slack]]
    if {$worst eq "" || $slack < $worst} { set worst $slack }
  }
  return $worst
}

# "corner start end" -> trace_path's dict, plus setup
proc trace_paths {picks} {
  set traced {}
  foreach pick $picks {
    lassign $pick - corner start end
    set from [find_pin $start]
    set to [find_pin $end]
    if {![llength $from] || ![llength $to]} { puts "hold_drift: not in $::env(PD_STAGE): $start -> $end"; continue }
    set d [trace_path $from $to $corner [file dirname $start]]
    dict set d setup [setup_into $to]
    dict set traced "$corner [plain $start] [plain $end]" $d
  }
  return $traced
}

# every clock net -> {wire cap in fF, length in um, share of the length on m7 and up}
proc clock_wires {dir} {
  set clocks {}
  set nets {}
  foreach net [get_nets -hierarchical *] {
    set db_net [sta::sta_to_db_net $net]
    if {$db_net eq "NULL" || [$db_net getSigType] ne "CLOCK" || [$db_net getITermCount] < 2} continue
    set out [text [list report_net [get_full_name $net]]]
    if {![regexp {Wire capacitance: ([\d.]+)} $out -> cap]} continue
    dict set clocks [plain [$db_net getName]] [list $cap 0 0]
    lappend nets $net
  }
  set lengths $dir/hold_drift_len.txt
  report_wire_length -net $nets -verbose -file $lengths \
    [expr {$::env(PD_STAGE) eq "final" ? "-detailed_route" : "-global_route"}]
  foreach line [lrange [split [read_file $lengths] \n] 1 end] {
    set um_of [lassign $line - name um - -]
    set name [plain $name]
    if {![dict exists $clocks $name] || !$um} continue
    set high 0
    foreach v [lrange $um_of 6 end] { set high [expr {$high + $v}] }
    dict set clocks $name [list [lindex [dict get $clocks $name] 0] $um [expr {100 * $high / $um}]]
  }
  file delete $lengths
  return $clocks
}

proc change {a b} { format %+.1f [expr {$b - $a}] }
proc median {v} { expr {[llength $v] ? [lindex [lsort -real $v] [expr {[llength $v] / 2}]] : 0} }
proc data_delay {d} { expr {[dict get $d arrive] - [dict get $d launch]} }

# each path at grt and at final
proc paths_table {grt final} {
  set rows {}
  dict for {key f} $final {
    if {![dict exists $grt $key]} continue
    set g [dict get $grt $key]
    lassign $key corner start end
    lappend rows [list $corner [num [dict get $g slack]] [num [dict get $f slack]] \
      [change [dict get $g launch] [dict get $f launch]] [change [data_delay $g] [data_delay $f]] \
      [change [dict get $g capture] [dict get $f capture]] [num [dict get $f setup] 0] $end]
  }
  return [table {corner grt final launch data capture setup endpoint} $rows]
}

# clock pin -> {side, load at grt, load at final, added delay} for each path through it
proc moved_cells {grt final} {
  set moved {}
  dict for {key f} $final {
    if {![dict exists $grt $key]} continue
    set before [dict get $grt $key cells]
    dict for {pin v} [dict get $f cells] {
      if {![dict exists $before $pin]} continue
      set w [dict get $before $pin]
      dict lappend moved $pin [list [lindex $v 0] [lindex $w 1] [lindex $v 1] [expr {[lindex $v 3] - [lindex $w 3]}]]
    }
  }
  return $moved
}

# the 12 clock cells that slowed the most
proc cells_table {moved} {
  set rows {}
  dict for {pin seen} $moved {
    lassign [lindex [lsort -real -index 3 $seen] end] side load_grt load_final
    set n [llength $seen]
    set d 0
    foreach s $seen { set d [expr {$d + [lindex $s 3]}] }
    lappend rows [list $side $n [num $load_grt] [num $load_final] \
      [format %+.0f%% [expr {100 * ($load_final / max($load_grt, 0.001) - 1)}]] [format %+.1f [expr {$d / $n}]] $pin]
  }
  set rows [lrange [lsort -real -decreasing -index 5 $rows] 0 11]
  return [table {side paths load_grt load_final change added_ps cell} $rows]
}

# clock nets over 1 fF: a summary line and the 10 that grew the most
proc wires_table {grt final} {
  set ratios {}
  set rows {}
  dict for {name f} $final {
    if {![dict exists $grt $name]} continue
    lassign [dict get $grt $name] cg lg hg
    lassign $f cf lf hf
    if {$cg < 1} continue
    lappend ratios [expr {$cf / $cg}]
    lappend rows [list [num $cg] [num $cf] [num [expr {$cf / $cg}] 2] [num $lg 0] [num $lf 0] [num $hg 0] [num $hf 0] $name]
  }
  set sorted [lsort -real $ratios]
  set n [llength $sorted]
  set out "every clock net over 1 fF of wire: final / grt wire cap, $n nets: median [num [median $ratios] 2]"
  append out ", 90% under [num [lindex $sorted [expr {int(0.9 * $n)}]] 2], worst [num [lindex $sorted end] 2]\n"
  append out [table {cap_grt cap_final ratio um_grt um_final m7up%_grt m7up%_final net} \
    [lrange [lsort -real -decreasing -index 2 $rows] 0 9]]
  return $out
}

proc drift_report {saved traced clocks} {
  set final [dict get $saved traced]
  set out "ps. launch, data and capture: change from grt to final. hold loses what data gains early and capture gains late\n"
  append out [paths_table $traced $final]
  append out "\n\nclock cells these paths share, most slowed first. load in fF at grt and final, added delay in ps\n"
  append out [cells_table [moved_cells $traced $final]]
  append out "\n\n[wires_table $clocks [dict get $saved clocks]]"
  return $out
}

proc hold_drift {} {
  set dir $::env(REPORTS_DIR)
  set stage $::env(PD_STAGE)
  set saved {}
  if {$stage eq "final"} {
    set picks [failing_paths [env_value HOLD_PATHS 100]]
  } else {
    if {![file exists $dir/hold_drift_final.tcl]} { error "hold_drift: run it on final first" }
    set saved [read_file $dir/hold_drift_final.tcl]
    set picks [dict get $saved picks]
  }
  index_cells
  set traced [trace_paths $picks]
  set clocks [clock_wires $dir]
  write_file $dir/hold_drift_$stage.tcl [dict create picks $picks traced $traced clocks $clocks]
  puts "hold_drift: $stage, [dict size $traced] paths, [dict size $clocks] clock nets"
  if {$stage eq "final"} { puts "hold_drift: now run it on grt"; return }
  set out [drift_report $saved $traced $clocks]
  write_file $dir/hold_drift.rpt $out
  puts $out
  puts "hold_drift: $dir/hold_drift.rpt"
}

hold_drift
