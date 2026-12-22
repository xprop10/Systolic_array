# pins on the edge their data crosses: weights and the clock north, activations east, results
# south, apb and reset west. buses contiguous, a gap between groups, corners clear
source [file join $::env(PD) tcl io_plan.tcl]

namespace eval array_io {
  # how much wider than drawn the data buses are, 1 is the original
  variable spread [expr {[info exists ::env(IO_SPREAD)] ? $::env(IO_SPREAD) : 1}]

  # name[0] .. name[width-1], down: highest bit first
  proc bus {name width {down 0}} {
    set out {}
    for {set i 0} {$i < $width} {incr i} { lappend out [format {%s[%d]} $name $i] }
    return [expr {$down ? [lreverse $out] : $out}]
  }

  # what spreading adds to each side of a span
  proc growth {width} {
    variable spread
    return [expr {$width * ($spread - 1) / 2.0}]
  }

  # a span spread about its centre
  proc wide {from to} {
    set grow [growth [expr {$to - $from}]]
    return [list [expr {$from - $grow}] [expr {$to + $grow}]]
  }

  # a span moved clear of a spread one beside it, that one's width given
  proc past {from to width} {
    set grow [growth $width]
    return [list [expr {$from + $grow}] [expr {$to + $grow}]]
  }

  # west to east, bit 0 east like column 0
  proc north {} {
    io_span w_ctrl top 0.40 0.42 {s_axis_w_tvalid s_axis_w_tready s_axis_w_tlast}
    io_span clk top 0.445 0.445 {i_clk}
    io_span w_data top {*}[wide 0.512 0.872] [bus s_axis_w_tdata 64 1]
  }

  # south to north, beside banks 3..0
  proc east {} {
    io_span a_data right {*}[wide 0.25 0.75] [bus s_axis_a_tdata 64]
    io_span a_ctrl right {*}[past 0.77 0.79 0.50] {s_axis_a_tvalid s_axis_a_tready s_axis_a_tlast}
  }

  # west to east, under the east result bank
  proc south {} {
    io_span r_data bottom {*}[wide 0.457 0.817] [bus m_axis_tdata 64 1]
    io_span r_ctrl bottom {*}[past 0.837 0.857 0.36] {m_axis_tvalid m_axis_tready m_axis_tlast}
  }

  # south to north, beside the csr
  proc west {} {
    io_span apb_addr left 0.12 0.33 [bus i_paddr 32]
    io_span apb_wdata left 0.35 0.56 [bus i_pwdata 32]
    io_span apb_strb left 0.575 0.595 [bus i_pstrb 4]
    io_span apb_rdata left 0.615 0.825 [bus o_prdata 32]
    io_span apb_ctrl left 0.85 0.93 {i_psel i_penable i_pwrite o_pready o_pslverr o_irq i_pclken i_rstn}
  }

  proc place_pins {} {
    io_plan_tracks 0.048 0.012 10
    north
    east
    south
    west
    io_plan_apply -complete
  }
}

array_io::place_pins
namespace delete array_io
