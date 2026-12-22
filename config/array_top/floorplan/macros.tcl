# every macro at a fixed place, um, all mirrored (MY) so tile inputs and sram ports face their logic
# from pd explore (candidate 3dc9fe04) on the tpu_die die
# x moves in m5 strap pitches (2.16 um), the weight banks stay clear of the m6 straps

proc place_bank {bank path x y} {
  place_macro -macro_name "g_buf\\\[$bank\\\].$path.g_col\\\[0\\\].u_mem" -location [list $x $y] -orientation MY
}

proc place_tile {row col x y} {
  place_macro -macro_name "u_array/g_tr\\\[$row\\\].g_tc\\\[$col\\\].u_tile" -location [list $x $y] -orientation MY
}

proc place_banks {} {
  # activations, east of the tiles
  foreach {bank y} {0 126.090 1 103.950 2 81.810 3 59.670} {
    place_bank $bank g_activation.u_activation_sram/g_128x64 189.324 $y
  }
  # weights above the tiles, results below
  place_bank 4 g_weight.u_weight_sram/g_edge 100.818 167.940
  place_bank 5 g_weight.u_weight_sram/g_edge 28.188 167.940
  place_bank 6 g_result.u_result_sram/g_edge 119.448 6.750
  place_bank 7 g_result.u_result_sram/g_edge 42.822 6.750
}

# row 0 on top, column 0 east
proc place_tiles {} {
  foreach {row y} {0 133.920 1 104.220 2 74.520 3 44.820} {
    foreach {col x} {0 140.454 1 95.742 2 51.030 3 6.318} { place_tile $row $col $x $y }
  }
}

place_banks
place_tiles
source [file join [file dirname [info script]] channels.tcl]
