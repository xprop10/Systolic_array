# flops that drive another flop's d directly (delay lines, pipeline copies) go from lvt to rvt.
# fast corner, lvt: 26 ps clk to qn against 8.8 ps hold plus 20 ps uncertainty, fails.
# rvt launches at 32 ps and passes without hold buffers. place setup repair may swap one back

proc drives_flop {inst} {
  foreach pin [$inst getITerms] {
    set net [$pin getNet]
    if {![$pin isOutputSignal] || $net eq "NULL"} continue
    foreach sink [$net getITerms] {
      set cell [[[$sink getInst] getMaster] getName]
      if {[[$sink getMTerm] getName] eq "D" && [string match DFF* $cell]} { return 1 }
    }
  }
  return 0
}

proc flop_vt_hold_safe {} {
  set swapped 0
  foreach inst [[ord::get_db_block] getInsts] {
    set name [[$inst getMaster] getName]
    if {![string match DFF*_ASAP7_75t_L $name] || ![drives_flop $inst]} continue
    set rvt [[ord::get_db] findMaster [string map {_75t_L _75t_R} $name]]
    if {$rvt eq "NULL"} { error "flop_vt: no RVT master for $name" }
    $inst swapMaster $rvt
    incr swapped
  }
  puts "flop_vt: $swapped flops that drive a flop directly moved to RVT"
}

flop_vt_hold_safe
