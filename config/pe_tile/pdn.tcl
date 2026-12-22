# m1/m2 rails, 6 m5 strap pairs as supply pins, no ring

set pairs 6
# VDD, gap, VSS
set width 0.12
set gap 0.072
set pair [expr {2 * $width + $gap}]

# a pair centred in each column
set core [ord::dbu_to_microns [[[ord::get_db_block] getCoreArea] dx]]
set pitch [expr {floor($core / $pairs / 0.048) * 0.048}]
set offset [expr {($core - ($pairs - 1) * $pitch - $pair) / 2}]
puts [format "pdn.tcl: %d M5 strap pairs every %.3f um, %.3f um from each core edge" $pairs $pitch $offset]

add_global_connection -net VDD -pin_pattern {^VDD$} -power
add_global_connection -net VSS -pin_pattern {^VSS$} -ground
set_voltage_domain -name CORE -power VDD -ground VSS

define_pdn_grid -name tile -voltage_domains CORE -pins M5

add_pdn_stripe -grid tile -layer M1 -width 0.018 -pitch 0.54 -offset 0 -followpins
add_pdn_stripe -grid tile -layer M2 -width 0.018 -pitch 0.54 -offset 0 -followpins
add_pdn_stripe -grid tile -layer M5 -width $width -spacing $gap -pitch $pitch -offset $offset

add_pdn_connect -grid tile -layers {M1 M2}
add_pdn_connect -grid tile -layers {M2 M5}
