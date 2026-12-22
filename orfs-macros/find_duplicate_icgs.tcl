# find_duplicate_icgs: find icg that can be merged

set grp [dict create]
set count 0

foreach inst [[ord::get_db_block] getInsts] {
    set master [[$inst getMaster] getName]

    if {![string match -nocase *ICG* $master]} {
        continue
    }

    incr count

    set en [[[$inst findITerm ENA] getNet] getName]
    set ck [[[$inst findITerm CLK] getNet] getName]
    set pins [expr {
        [llength [[[$inst findITerm GCLK] getNet] getITerms]] - 1
    }]

    set name [string map {\\ ""} [$inst getName]]

    regsub {/g_[lr]\.g_x\d+\.latch$} $name "" name
    regsub -all {\[\d+\]} $name {[*]} name

    dict update grp "[string map {\\ ""} $en] (clock $ck)" g {
        dict lappend g $name $pins
    }
}

puts "ICG instances found: $count"
puts "Unique enable/clock groups: [dict size $grp]"

if {$count == 0} {
    puts "WARNING: No matching ICG instances found."
}

dict for {en names} $grp {
    puts "\nEnable: $en"
    puts [format "  %-42s %6s %10s %6s" \
        "gate" "copies" "pins each" "total"]

    dict for {name pins} $names {
        set s [lsort -integer $pins]
        set lo [lindex $s 0]
        set hi [lindex $s end]
        set each [expr {$lo == $hi ? $lo : "$lo-$hi"}]

        puts [format "  %-42s %6d %10s %6d" \
            $name [llength $s] $each [tcl::mathop::+ {*}$s]]
    }
}