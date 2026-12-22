# every design: asap7, two corners, the drc fixes in asap7/
ROOT := $(abspath $(dir $(lastword $(MAKEFILE_LIST)))..)
ASAP7_FIX := $(ROOT)/config/asap7

# platform, wc for setup and bc for hold
export PLATFORM = asap7
export CORNER = WC
export CORNERS = WC BC
export WC_LIB_FILES = $(WC_NLDM_LIB_FILES) $(ADDITIONAL_LIBS:_$(CORNER).lib=_WC.lib)
export BC_LIB_FILES = $(BC_NLDM_LIB_FILES) $(ADDITIONAL_LIBS:_$(CORNER).lib=_BC.lib)

# synth
export SYNTH_HDL_FRONTEND = slang
export ABC_CLOCK_PERIOD_IN_PS = $(CLOCK_PERIOD_PS)
export VERILOG_DEFINES += -DOPENROAD_CLKGATE

# fa_n is a FAx1, half adders plain logic
export SYNTH_BLACKBOXES = fa_n
export ADDER_MAP_FILE = $(ASAP7_FIX)/adders.v

# 4+ flops on one clock and enable share an icg, wired like the rtl's own (se tied low)
export INFER_CLKGATES = 1
export POS_CLKGATE_AND_PORTS = ICGx1_ASAP7_75t_R ENA:CLK:GCLK -tie_lo SE -min_net_size 4

# drc fixes: flush pdn vias in the tech lef, cells the deck flags, even rows
override export TECH_LEF = $(ASAP7_FIX)/asap7_tech.lef
override export DONT_USE_CELLS = *x1p*_ASAP7* *xp*_ASAP7* SDF* ICG* \
  AND3x1_ASAP7* OR3x1_ASAP7* AOI21x1_ASAP7* OAI21x1_ASAP7* AOI211x1_ASAP7* DFFHQx4_ASAP7*
export PRE_FLOORPLAN_TCL = $(ASAP7_FIX)/rows.tcl
# OpenROAD 26Q4 segfaults on -reference_pin io delays read before any delay calculation:
# asap7/sta_fix.tcl calculates once first (and still loads the platform's own PLATFORM_TCL)
override export PLATFORM_TCL = $(ASAP7_FIX)/sta_fix.tcl
# klayout markers inside these library cells are waived at signoff: the cells fail LIG.S.4-5 and
# V1.S.4 on their own, every size and vt (docs/drc/cell_drc, rechecked on ORFS 81a1a5bf6)
export PD_DRC_WAIVED_CELLS = DFFHQN*_ASAP7_75t_*

# ARRAY_TILE x ARRAY_TILE pes a tile, pe_tile and array_top agree
export ARRAY_TILE = 4
export VERILOG_DEFINES += -DARRAY_TILE=$(ARRAY_TILE)

# OpenROAD 26Q4 crashes STA on supply pins (pdn.tcl's -pins) with -reference_pin io delays:
# pd keeps the pins off the flow and puts them back in the LEF at pd release. delete once fixed
export PD_DEFER_POWER_PINS = 1
