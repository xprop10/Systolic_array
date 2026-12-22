# setup
HERE := $(abspath $(dir $(lastword $(MAKEFILE_LIST))))
include $(HERE)/../common.mk

# design
export DESIGN_NAME = pe_tile
export VERILOG_FILES := $(addprefix $(ROOT)/,$(shell sed 's/#.*//' $(ROOT)/rtl/pe_tile.f))
export SDC_FILE = $(HERE)/constraint.sdc

# timing
export CLOCK_PERIOD_PS = 800
export ASAP7_USE_VT = RVT LVT

# compact_mac_inv98_nobuf_h8: synthesize the optimized tile in this variant.
export NUM_CORES = 6
export ABC_AREA = 1
export VERILOG_DEFINES += -DPE_COMPACT_MAC -DPE_INV_OPT
export SYNTH_BLACKBOXES += pe_mux_n
override export SYNTH_NETLIST_FILES :=
export POST_SYNTH_TCL = $(HERE)/synth.tcl

# 758 sites per row, 98 rows.
export DIE_W ?= 42.012
export DIE_H ?= 27.540

export CORE_L  ?= 0.54
export CORE_B  ?= 0.54
export CORE_R  ?= 0.54
export CORE_T  ?= 0.54

export DIE_AREA  = 0 0 $(DIE_W) $(DIE_H)
export CORE_AREA = $(CORE_L) $(CORE_B) $(shell awk 'BEGIN{printf "%.3f", $(DIE_W)-$(CORE_R)}') $(shell awk 'BEGIN{printf "%.3f", $(DIE_H)-$(CORE_T)}')


# placement
export DONT_BUFFER_PORTS = 1
# The winning run used zero hold margin through CTS and 8 ps at global route.
do-5_1_grt: export HOLD_SLACK_MARGIN = 8
PLACE_SEED = 4

seed_of = $(if $(findstring _$(1)_seed_,$(FLOW_VARIANT)),$(lastword $(subst _$(1)_seed_, ,$(FLOW_VARIANT))))

export GPL_RANDOM_SEED = $(or $(call seed_of,gpl),$(PLACE_SEED))
export GRT_SEED = $(call seed_of,grt)

# pins
export PE_LANE_IO = 1
export IO_CONSTRAINTS = $(HERE)/io.tcl
export PIN_SPACING_TRACKS = 3
export PIN_LAYERS = $(IO_PLACER_H) $(IO_PLACER_V)
export PD_DESIGN_TCL = $(HERE)/pd.tcl

# power
export PDN_TCL = $(HERE)/pdn.tcl
export POST_PDN_TCL = $(ASAP7_FIX)/pdn_vias.tcl
export MAX_ROUTING_LAYER = M5
