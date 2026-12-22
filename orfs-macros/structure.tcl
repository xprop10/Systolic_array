set block [ord::get_db_block]
set dbu [$block getDbUnitsPerMicron]
foreach v {area cells flops fan dup gate} { unset -nocomplain $v; set $v [dict create] }

proc clean {s} {
    regsub {\$_.*$} [string map {\\ ""} $s] "" s
    regsub -all {\[\d+\]} $s {[*]} s
    return $s
}
proc net {inst pin} {
    set t [$inst findITerm $pin]
    if {$t eq "NULL" || [$t getNet] eq "NULL"} { return "" }
    return [[$t getNet] getName]
}

# gated clock -> enable
foreach i [$block getInsts] {
    if {[string match ICG* [[$i getMaster] getName]]} { dict set gate [net $i GCLK] [net $i ENA] }
}

foreach i [$block getInsts] {
    set m [$i getMaster]
    set cell [$m getName]
    set top [lindex [split [string map {\\ ""} [$i getName]] "/."] 0]
    if {![string match u_* $top]} { set top other }
    set a [expr {double([$m getWidth]) * [$m getHeight] / ($dbu * $dbu)}]
    dict set area $top [expr {([dict exists $area $top] ? [dict get $area $top] : 0) + $a}]
    dict incr cells $cell
    if {[$m isSequential] && ![string match ICG* $cell]} {
        dict incr flops [clean [$i getName]]
        set d [net $i D]
        set ck [net $i CLK]
        if {[dict exists $gate $ck]} { set ck "EN:[dict get $gate $ck]" }
        if {$d ne ""} { dict lappend dup "$d $ck" [clean [$i getName]] }
    }
}

foreach n [$block getNets] {
    if {[$n getSigType] in {POWER GROUND}} continue
    dict set fan [$n getName] [expr {[llength [$n getITerms]] - 1}]
}

proc top {title d {n 15}} {
    puts "\n== $title"
    set i 0
    foreach {k v} [lsort -stride 2 -index 1 -real -decreasing $d] {
        puts [format "  %10.0f  %s" $v $k]
        if {[incr i] == $n} break
    }
}

set extra [dict create]
dict for {k names} $dup {
    if {[llength $names] > 1} { dict incr extra [lindex $names 0] [expr {[llength $names] - 1}] }
}

top "Area by block (um2)" $area
top "Cell types (count)" $cells
top "Registers (flop count)" $flops
top "High fanout nets (pins)" $fan
top "Redundant flops: same D, same clock or enable" $extra