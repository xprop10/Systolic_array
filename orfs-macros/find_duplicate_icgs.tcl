# clock gates that share an enable and a clock, so could be merged
#   pd -d array_top -v RUN tcl final orfs-macros/find_duplicate_icgs.tcl

proc pin_net {inst pin} { return [[$inst findITerm $pin] getNet] }

# gate name with bit indices folded
proc gate_name {inst} {
  set name [string map {\\ ""} [$inst getName]]
  regsub {/g_[lr]\.g_x\d+\.latch$} $name "" name
  regsub -all {\[\d+\]} $name {[*]} name
  return $name
}

# "enable (clock ck)" -> gate name -> pins each copy drives
proc icg_groups {} {
  set groups [dict create]
  foreach inst [[ord::get_db_block] getInsts] {
    if {![string match -nocase *ICG* [[$inst getMaster] getName]]} continue
    set enable [string map {\\ ""} [[pin_net $inst ENA] getName]]
    set key "$enable (clock [[pin_net $inst CLK] getName])"
    set pins [expr {[llength [[pin_net $inst GCLK] getITerms]] - 1}]
    dict update groups $key gates { dict lappend gates [gate_name $inst] $pins }
  }
  return $groups
}

proc report_group {key gates} {
  puts "\nEnable: $key"
  puts [format "  %-42s %6s %10s %6s" "gate" "copies" "pins each" "total"]
  dict for {name pins} $gates {
    set pins [lsort -integer $pins]
    set low [lindex $pins 0]
    set high [lindex $pins end]
    set each [expr {$low == $high ? $low : "$low-$high"}]
    puts [format "  %-42s %6d %10s %6d" $name [llength $pins] $each [tcl::mathop::+ {*}$pins]]
  }
}

proc find_duplicate_icgs {} {
  set groups [icg_groups]
  set count 0
  foreach gates [dict values $groups] {
    foreach pins [dict values $gates] { incr count [llength $pins] }
  }
  puts "ICG instances found: $count"
  puts "Unique enable/clock groups: [dict size $groups]"
  if {!$count} { puts "WARNING: No matching ICG instances found." }
  dict for {key gates} $groups { report_group $key $gates }
}

find_duplicate_icgs
