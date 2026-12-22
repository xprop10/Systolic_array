# place runs over partition count, seed and cluster size
#   tclsh orfs-macros/partition_sweep.tcl [NAME=VALUE ...]     passed on to pd
# edit the three lists. RUN_PREFIX=part_sweep names the runs
# only matters for another floorplan: tpu_die's seeded placement does not read the partition
set parts {4 8}
set seeds {1 2}
set cluster_sizes {16 24}

# the pd command, from PD: its folder or itself
proc pd_command {} {
  if {![info exists ::env(PD)]} { return pd }
  return [expr {[file isdirectory $::env(PD)] ? [file join $::env(PD) pd] : $::env(PD)}]
}

# returns 1 if it failed
proc place_run {run parts seed size extra} {
  puts "Running $run"
  set cmd [list [pd_command] -d [array_config] -v $run place \
    "PAR_PLACE_PARTS=$parts" "PAR_PLACE_SEED=$seed" "PAR_PLACE_CLUSTER_SIZE=$size" {*}$extra]
  if {![catch {exec {*}$cmd >@stdout 2>@stderr} message]} { return 0 }
  puts stderr "FAILED $run: $message"
  return 1
}

proc array_config {} { return [file normalize [file join $::here .. config array_top config.mk]] }

proc partition_sweep {parts seeds sizes extra} {
  set prefix [expr {[info exists ::env(RUN_PREFIX)] ? $::env(RUN_PREFIX) : "part_sweep"}]
  set failed 0
  foreach k $parts {
    foreach seed $seeds {
      foreach size $sizes {
        if {[place_run "${prefix}_k${k}_s${seed}_c${size}" $k $seed $size $extra]} { set failed 1 }
      }
    }
  }
  return $failed
}

set here [file dirname [info script]]
exit [partition_sweep $parts $seeds $cluster_sizes $argv]
