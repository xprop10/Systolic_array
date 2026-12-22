# Time in ps, capacitance in fF.
# One clock. The CSRs and APB move once per IO_CLOCK_DIV cycles, when i_pclken is high.

set core_period $::env(CLOCK_PERIOD_PS)
set io_div $::env(IO_CLOCK_DIV)

if {![string is integer -strict $io_div] || $io_div < 1 || $core_period <= 0} {
    error "Expected positive CLOCK_PERIOD_PS and integer IO_CLOCK_DIV >= 1"
}

set io_period [expr {$core_period * $io_div}]

proc array_param {name default} {
    if {[info exists ::env($name)]} {
        return $::env($name)
    }
    return $default
}

proc array_require {objects count label} {
    if {[llength $objects] != $count} {
        foreach obj $objects {
            puts "  [get_full_name $obj]"
        }
        error "Expected $count $label, matched [llength $objects]"
    }

    puts "SDC: matched $count $label"
    return $objects
}

# Hierarchy-aware cell resolution.
# Match full instance names using Tcl regular expressions.
proc array_cells {pattern} {
    set result {}

    foreach cell [get_cells -hierarchical -quiet *] {
        if {[regexp -- $pattern [get_full_name $cell]]} {
            lappend result $cell
        }
    }

    return $result
}

# Hierarchy-aware pin resolution.
proc array_pins {pattern} {
    set result {}

    foreach pin [get_pins -hierarchical -quiet *] {
        if {[regexp -- $pattern [get_full_name $pin]]} {
            lappend result $pin
        }
    }

    return $result
}

create_clock -name clk \
    -period $core_period [get_ports i_clk]

# Preserve the released tile's clock uncertainty on every inter-tile
# transfer. The WC/BC Liberty models supply launch, setup and hold arcs.
# Standalone tile port delays are external budgets, not extra net delay.
set tile_sdc [open $::env(PE_RELEASE_SDC) r]
set tile_unc [dict create]
while {[gets $tile_sdc line] >= 0} {
    if {[regexp {^set_clock_uncertainty -(setup|hold) ([0-9.]+) (clk_adv|clk_w0|clk_w1)$} $line -> check ps clk]} {
        dict set tile_unc $check $clk $ps
    }
}
close $tile_sdc
set setup_unc [expr {0.05 * $core_period}]
set hold_unc 20.0
foreach clk {clk_adv clk_w0 clk_w1} {
    set setup_unc [expr {max($setup_unc, [dict get $tile_unc setup $clk])}]
    set hold_unc [expr {max($hold_unc, [dict get $tile_unc hold $clk])}]
}
set core_margin [array_param CORE_SETUP_MARGIN_PS 0.0]

set_clock_uncertainty -setup $setup_unc [all_clocks]
set_clock_uncertainty -hold $hold_unc [all_clocks]

# Optional compute-domain implementation margin.
set_clock_uncertainty -setup \
    -from [get_clocks clk] -to [get_clocks clk] \
    [expr {$setup_unc + $core_margin}]

# Activation stream (east), weight stream (north), result stream (south).
set host_inputs [array_require \
    [get_ports {
        s_axis_a_tdata*
        s_axis_a_tvalid
        s_axis_a_tlast
        s_axis_w_tdata*
        s_axis_w_tvalid
        s_axis_w_tlast
        m_axis_tready
    }] 133 "host inputs"]

set host_outputs [array_require \
    [get_ports {
        s_axis_a_tready
        s_axis_w_tready
        m_axis_tdata*
        m_axis_tvalid
        m_axis_tlast
    }] 68 "host outputs"]

set apb_inputs [array_require \
    [get_ports {
        i_psel
        i_penable
        i_pwrite
        i_paddr*
        i_pwdata*
        i_pstrb*
    }] 71 "APB inputs"]

set apb_outputs [array_require \
    [get_ports {
        o_pready
        o_prdata*
        o_pslverr
        o_irq
    }] 35 "APB outputs"]

# Interface budgets.
proc array_io {clock period prefix anchor inputs outputs} {
    set ref [array_require \
        [array_pins $anchor] \
        1 "$clock reference clock pin"]

    set in_max [array_param \
        ${prefix}_IN_MAX_PS [expr {0.40 * $period}]]

    set in_min [array_param \
        ${prefix}_IN_MIN_PS [expr {0.10 * $period}]]

    set out_max [array_param \
        ${prefix}_OUT_MAX_PS [expr {0.40 * $period}]]

    set out_min [array_param \
        ${prefix}_OUT_MIN_PS 0.0]

    set_input_delay -clock $clock \
        -reference_pin $ref -max $in_max $inputs

    set_input_delay -clock $clock \
        -reference_pin $ref -min $in_min $inputs

    set_output_delay -clock $clock \
        -reference_pin $ref -max $out_max $outputs

    set_output_delay -clock $clock \
        -reference_pin $ref -min $out_min $outputs
}

array_io clk $core_period HOST \
    {^status_busy_q[^/]*\/CLK$} \
    [concat $host_inputs [get_ports i_pclken]] $host_outputs

array_io clk $io_period APB \
    {^push_q[^/]*\/CLK$} \
    $apb_inputs $apb_outputs

# External driver and load assumptions.
set_driving_cell \
    -lib_cell BUFx4_ASAP7_75t_R \
    -pin Y [all_inputs -no_clocks]

set_load [array_param HOST_LOAD_FF 30.0] $host_outputs
set_load [array_param APB_LOAD_FF 30.0] $apb_outputs

# Only reset synchronizers receive asynchronous assertion.
# Supports both hierarchical "/" and flattened "." names.
set reset_flops [array_require \
    [array_cells {^u_reset_sync[/.]sync_ff[^/]*$}] \
    2 "reset synchronizer flops"]

set_false_path \
    -from [get_ports i_rstn] \
    -to $reset_flops

# The CSRs and APB move only on enabled edges, so their own paths have IO_CLOCK_DIV cycles, the
# smallest ratio allowed. Paths between the CSRs and the core stay single-cycle: io_bridge pushes
# a job in the first cycle, and the core's status and events may change in the last.
set csr_from {}
set csr_to {}
foreach cell [array_cells {^(u_csr[/.]|push_q)}] {
    set ref [get_property $cell ref_name]
    if {[string match DFF* $ref]} {
        lappend csr_from $cell
    }
    if {[string match DFF* $ref] || [string match ICG* $ref]} {
        lappend csr_to $cell
    }
}
if {[llength $csr_from] < 100} {
    error "Expected the CSR flops, matched [llength $csr_from]"
}
puts "SDC: matched [llength $csr_from] CSR flops, [llength $csr_to] with clock gates, $io_div cycles"

foreach {start end} [list \
    $csr_from [concat $csr_to $apb_outputs] \
    $apb_inputs $csr_to \
] {
    set_multicycle_path $io_div -setup -from $start -to $end
    set_multicycle_path [expr {$io_div - 1}] -hold -from $start -to $end
}

# Weight bank selection.
set bank_q [array_require \
    [array_cells {^u_scheduler[/.](ld_bank|o_w_sel)[^/]*$}] \
    1 "weight bank flop"]

set bank_d [array_require \
    [array_pins {^u_array[/.]g_tr.*[/.]u_tile/i_w_sel$}] \
    16 "tile bank selects"]

# Weight source selection.
set source_q [array_require \
    [array_cells {^u_scheduler[/.](ld_oh|o_ld_oh)[^/]*$}] \
    2 "weight source flops"]

set source_d [array_require \
    [array_pins {^u_array[/.]g_tr\[0\][/.]g_tc.*[/.]u_tile/i_w_top.*$}] \
    128 "top weight inputs"]

# All other datapath and control transfers remain single-cycle.
foreach {start end} [list \
    $bank_q $bank_d \
    $source_q $source_d \
] {
    set_multicycle_path 2 -setup -from $start -to $end
    set_multicycle_path 1 -hold  -from $start -to $end
}
