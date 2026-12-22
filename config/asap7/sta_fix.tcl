# PLATFORM_TCL (common.mk): the platform's own liberty_suppressions.tcl, then a workaround for an
# OpenROAD 26Q4 crash (OpenSTA 8c59679e): reading an sdc with -reference_pin io delays into a
# design whose delays were never calculated segfaults the next timing query
# (sta::Sta::delayCalcPreamble). array_top hit it at floorplan's check_setup on 1_synth.sdc.
# One delay calculation before the sdc is read avoids it: read_sdc does that first.
# Delete this file and its common.mk line once OpenROAD is fixed.
source [file join $::env(PLATFORM_DIR) liberty_suppressions.tcl]

# OpenROAD only (yosys sources PLATFORM_TCL too), and once
if {[info commands ::sta::find_delays] ne "" && [info commands ::pd_read_sdc] eq ""} {
  rename ::read_sdc ::pd_read_sdc
  proc ::read_sdc {args} {
    catch { sta::find_delays }
    uplevel 1 [list ::pd_read_sdc {*}$args]
  }
}
