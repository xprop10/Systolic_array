# tiles take m6 onto their m5 straps, srams m5 onto m4

add_global_connection -net VDD -pin_pattern {^VDD$} -power
add_global_connection -net VSS -pin_pattern {^VSS$} -ground
set_voltage_domain -name CORE -power VDD -ground VSS

define_pdn_grid -name top -voltage_domains CORE -pins M6
add_pdn_stripe -grid top -layer M1 -width 0.018 -pitch 0.54 -offset 0 -followpins
add_pdn_stripe -grid top -layer M2 -width 0.018 -pitch 0.54 -offset 0 -followpins
add_pdn_ring -grid top -layers {M5 M6} -widths {0.504 0.544} -spacings 0.096 -core_offset 0.504
add_pdn_stripe -grid top -layer M5 -width 0.12 -spacing 0.072 -pitch 2.16 -offset 1.50 -extend_to_core_ring
add_pdn_stripe -grid top -layer M6 -width 0.288 -spacing 0.096 -pitch 4.32 -offset 1.504 -extend_to_core_ring
add_pdn_connect -grid top -layers {M1 M2}
add_pdn_connect -grid top -layers {M2 M5}
add_pdn_connect -grid top -layers {M5 M6}

set halo [lrepeat 2 $::env(MACRO_ROWS_HALO_X) $::env(MACRO_ROWS_HALO_Y)]
define_pdn_grid -macro -cells pe_tile -halo $halo -voltage_domains CORE -name tiles
add_pdn_connect -grid tiles -layers {M5 M6}
define_pdn_grid -macro -cells sram_sp_64x64 -halo $halo -voltage_domains CORE -name srams
add_pdn_connect -grid srams -layers {M4 M5}
