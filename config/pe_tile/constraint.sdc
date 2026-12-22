
# clocks
set PERIOD $::env(CLOCK_PERIOD_PS)

create_clock -name clk_adv -period $PERIOD [get_ports i_clk_adv]
create_clock -name clk_w0 -period $PERIOD [get_ports i_clk_w0]
create_clock -name clk_w1 -period $PERIOD [get_ports i_clk_w1]

# uncertainty
set U [expr {0.05 * $PERIOD}]

set_clock_uncertainty -setup $U [all_clocks]
set_clock_uncertainty -hold 20 [all_clocks]

# io budgets
foreach {clocks in out x min} {
  clk_adv i_psum_top* o_psum_bottom* 0.295 30
  clk_adv i_a_left* o_a_right* 0.224 30
  clk_adv i_a_sel_left* o_a_sel_right* 0.582 50
  {clk_w0 clk_w1} i_w_top* o_w_bottom* 0.70 45
  {clk_w0 clk_w1} i_w_sel {} 0.30 30
} {
  foreach clk $clocks {
    set ref [lindex [all_registers -clock $clk -clock_pins] 0]

    set_input_delay -clock $clk -reference_pin $ref -max [expr {$x * $PERIOD}] -add_delay [get_ports $in]
    set_input_delay -clock $clk -reference_pin $ref -min $min -add_delay [get_ports $in]

    if {$out eq ""} continue

    set_output_delay -clock $clk -reference_pin $ref -max [expr {(1.0 - $x) * $PERIOD - $U}] -add_delay [get_ports $out]
    set_output_delay -clock $clk -reference_pin $ref -min 0 -add_delay [get_ports $out]
  }
}

# multicycle paths
set_multicycle_path 2 -setup -from [get_clocks {clk_w0 clk_w1}] -to [get_clocks clk_adv]
set_multicycle_path 1 -hold -from [get_clocks {clk_w0 clk_w1}] -to [get_clocks clk_adv]

set_multicycle_path 2 -setup -from [get_ports i_w_sel]
set_multicycle_path 1 -hold -from [get_ports i_w_sel]

# external interfaces
set_input_transition 30 [all_inputs -no_clocks]
set_load 2 [all_outputs]
