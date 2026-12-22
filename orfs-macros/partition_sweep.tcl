# Edit the three lists or pass additional pd assignments on the command line.
set parts {4 8}
set seeds {1 2}
set cluster_sizes {16 24}
set design [file normalize [file join [file dirname [info script]] .. config array_top config.mk]]
set failed 0
set pd pd
if {[info exists ::env(PD)] && [file isdirectory $::env(PD)]} {
  set pd [file join $::env(PD) pd]
} elseif {[info exists ::env(PD)]} {
  set pd $::env(PD)
}
set run_prefix [expr {[info exists ::env(RUN_PREFIX)] ? $::env(RUN_PREFIX) : "part_sweep"}]
foreach k $parts {
  foreach seed $seeds {
    foreach chunk $cluster_sizes {
      set run "${run_prefix}_k${k}_s${seed}_c${chunk}"
      set cmd [list $pd -d $design -v $run place \
        "PAR_PLACE_PARTS=$k" "PAR_PLACE_SEED=$seed" \
        "PAR_PLACE_CLUSTER_SIZE=$chunk" {*}$argv]
      puts "Running $run"
      if {[catch {exec {*}$cmd >@stdout 2>@stderr} message]} {
        set failed 1
        puts stderr "FAILED $run: $message"
      }
    }
  }
}
exit $failed
