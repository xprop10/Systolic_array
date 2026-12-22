# static ir drop with a bump plan: vdd and vss bumps alternate like a checkerboard, centred on the die
#   pd -d array_top -v RUN tcl final orfs-macros/ir_drop.tcl
# BUMP_PITCH=40   um from a bump to the next one, vdd to vss. a list tries several: "40 30 20"
# BUMP_SIZE       um, default half the pitch
# IDEAL=1         also with power on every point of the top layer: the best this grid can do
# reads the run and changes nothing in it. writes reports/.../ir_drop.rpt

# {vdd volts vss 0.0}
proc supply_nets {} {
  lassign $::env(PWR_NETS_VOLTAGES) vdd volts
  return [list $vdd $volts [lindex $::env(GND_NETS_VOLTAGES) 0] 0.0]
}

# die width and height, um
proc die_size {} {
  set die [[ord::get_db_block] getDieArea]
  set dbu [ord::microns_to_dbu 1]
  return [list [expr {[$die dx] / double($dbu)}] [expr {[$die dy] / double($dbu)}]]
}

# {worst average} drop of a net, mV
proc drop {net args} {
  utl::redirectStringBegin
  set failed [catch { analyze_power_grid -net $net {*}$args } error]
  set text [utl::redirectStringEnd]
  if {$failed} { error "ir_drop: $net: $error" }
  regexp {Average IR drop\s*:\s*(\S+)} $text - average
  regexp {Worstcase IR drop\s*:\s*(\S+)} $text - worst
  return [list [expr {$worst * 1e3}] [expr {$average * 1e3}]]
}

# bump centres of one net: odd is 0 for the first net, 1 for the second
proc bumps {pitch odd} {
  lassign [die_size] wide high
  set nx [expr {max(1, int($wide / $pitch))}]
  set ny [expr {max(1, int($high / $pitch))}]
  set out {}
  for {set i 0} {$i < $nx} {incr i} {
    for {set j 0} {$j < $ny} {incr j} {
      if {($i + $j) % 2 != $odd} continue
      lappend out [list [expr {$wide / 2 + ($i - ($nx - 1) / 2.0) * $pitch}] \
        [expr {$high / 2 + ($j - ($ny - 1) / 2.0) * $pitch}]]
    }
  }
  return $out
}

proc write_bumps {file at side volts} {
  set out [open $file w]
  foreach xy $at { puts $out "[join $xy ,],$side,$volts" }
  close $out
}

# a report row: name, then bumps, worst and average of each net
proc bump_row {pitch side} {
  set row [list "$pitch um pitch, $side um bumps"]
  set odd 0
  foreach {net volts} [supply_nets] {
    set at [bumps $pitch $odd]
    set file $::env(OBJECTS_DIR)/bumps_$net.loc
    write_bumps $file $at $side $volts
    lappend row [llength $at] {*}[drop $net -vsrc $file]
    set odd 1
  }
  return $row
}

proc ideal_row {} {
  set row [list "ideal, power everywhere"]
  foreach {net volts} [supply_nets] { lappend row - {*}[drop $net -source_type FULL] }
  return $row
}

proc report_lines {rows} {
  set volts [lindex [supply_nets] 1]
  set lines [list "static ir drop, mV, supply [expr {$volts * 1e3}] mV" \
    [format "%-32s %6s %7s %7s   %6s %7s %7s   %7s %6s" bumps vdd worst average vss worst average sum "%"]]
  foreach row $rows {
    lassign $row name n1 w1 a1 n2 w2 a2
    lappend lines [format "%-32s %6s %7.1f %7.2f   %6s %7.1f %7.2f   %7.1f %6.1f" $name $n1 $w1 $a1 $n2 $w2 $a2 \
      [expr {$w1 + $w2}] [expr {($w1 + $w2) / ($volts * 10)}]]
  }
  return $lines
}

proc ir_drop {pitches size ideal} {
  foreach {net volts} [supply_nets] { set_pdnsim_net_voltage -net $net -voltage $volts }
  set rows {}
  foreach pitch $pitches {
    lappend rows [bump_row $pitch [expr {$size eq "" ? $pitch / 2.0 : $size}]]
  }
  if {$ideal} { lappend rows [ideal_row] }
  set report [open $::env(REPORTS_DIR)/ir_drop.rpt w]
  foreach line [report_lines $rows] {
    puts "ir_drop: $line"
    puts $report $line
  }
  close $report
}

ir_drop [env_value BUMP_PITCH 40] [env_value BUMP_SIZE ""] [env_value IDEAL 1]
