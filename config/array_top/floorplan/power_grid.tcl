# power grid: tiles take m6 onto their m5 straps, the upright srams connect m4 pins to m5

proc core_supplies {} {
  add_global_connection -net VDD -pin_pattern {^VDD$} -power
  add_global_connection -net VSS -pin_pattern {^VSS$} -ground
  set_voltage_domain -name CORE -power VDD -ground VSS
}

proc stdcell_grid {} {
  define_pdn_grid -name top -voltage_domains CORE -pins M6
  foreach layer {M1 M2} {
    add_pdn_stripe -grid top -layer $layer -width 0.018 -pitch 0.54 -offset 0 -followpins
  }
  add_pdn_ring -grid top -layers {M5 M6} -widths {0.504 0.544} -spacings 0.096 -core_offset 0.504
  add_pdn_stripe -grid top -layer M5 -width 0.12 -spacing 0.072 -pitch 2.16 -offset 1.50 -extend_to_core_ring
  # two m6 tracks off, clear of the top row's vss pin ends
  add_pdn_stripe -grid top -layer M6 -width 0.288 -spacing 0.096 -pitch 4.32 -offset 1.376 -extend_to_core_ring
  foreach pair {{M1 M2} {M2 M5} {M5 M6}} {
    add_pdn_connect -grid top -layers $pair
  }
}

# one grid for a set of macro cells in the given orientations
proc macro_grid {name cells orients layers} {
  set halo [lrepeat 2 $::env(MACRO_ROWS_HALO_X) $::env(MACRO_ROWS_HALO_Y)]
  define_pdn_grid -macro -name $name -cells $cells -orient $orients -halo $halo -voltage_domains CORE
  add_pdn_connect -grid $name -layers $layers
}

proc array_power_grid {} {
  set upright {R0 R180 MX MY}
  set rotated {R90 R270 MXR90 MYR90}
  core_supplies
  stdcell_grid
  macro_grid tiles pe_tile [concat $upright $rotated] {M5 M6}
  macro_grid srams $::env(SRAM_NAMES) $upright {M4 M5}
}

array_power_grid
