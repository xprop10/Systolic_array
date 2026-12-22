# declare a clock insertion delay of ps on an sram's clk pin (library time unit: ns)
function path(kind) {
    printf "        timing() {\n            timing_sense : positive_unate;\n            timing_type : %s_clock_tree_path;\n", kind
    printf "            cell_rise(scalar) { values(\"%.4f\"); }\n            cell_fall(scalar) { values(\"%.4f\"); }\n        }\n", ps/1000, ps/1000
}
{ print }
/interface_timing/ { print "    is_macro_cell : true;" }
/pin\(clk\)/ { clk = 1 }
clk && /clock *: *true/ { path("min"); path("max"); clk = 0 }
