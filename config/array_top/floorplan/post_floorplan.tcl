# floorplan hook: hold-safe flop vts first, so the timing-driven partition sees them
source [file join [file dirname [info script]] flop_vt.tcl]
source [file join [file dirname [info script]] .. place partition.tcl]
