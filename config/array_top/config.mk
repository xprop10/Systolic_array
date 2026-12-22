# array_top: the tpu_die run, start to finish. README.md explains the choices
#   synth/      clock gate map, sram clock insertion, shared netlist cache
#   floorplan/  macros, pins, power grid, flop vts
#   place/      cell start, placement regions, partition
#   timing/     tile link report, repair after global route
HERE := $(abspath $(dir $(lastword $(MAKEFILE_LIST))))

# design
export DESIGN_NAME := array_top
export SDC_FILE ?= $(HERE)/constraint.sdc
export CLOCK_PERIOD_PS ?= 800
# host io budget in core clocks
export IO_CLOCK_DIV ?= 4
export NUM_CORES ?= 12

# 1 adds the falling/rising capture pair and one cycle of latency
ARRAY_CAPTURE ?= 0
ifeq ($(ARRAY_CAPTURE),0)
export VERILOG_DEFINES += -DARRAY_NO_CAPTURE
else ifneq ($(ARRAY_CAPTURE),1)
$(error ARRAY_CAPTURE must be 0 or 1)
endif

# platform, corners, drc fixes, adder and clock gate mapping
include $(HERE)/../common.mk
# the netlist was mapped without abc's clock period
undefine ABC_CLOCK_PERIOD_IN_PS
export ASAP7_USE_VT := RVT LVT
# the only design with clock gates: their v0 marker is inside the library cell
export PD_DRC_WAIVED_CELLS += ICGx*_ASAP7_75t_*
# m8 and m9 wires: the router draws the lef's 40 nm width and spacing, the deck wants more for long wires
export PD_DRC_WAIVED_RULES = M8.W.2 M8.W.3 M8.W.4 M8.S.3 M8.S.4 M8.S.5 M8.S.6 M8.S.7 M8.S.8 V8.M8.EN.1 \
  M9.W.2 M9.W.3 M9.W.4 M9.S.3 M9.S.5 M9.S.6 M9.S.7 M9.S.8

# hardened macros
# pe tile
TILE_VARIANT ?= pe_tile_98_final
TILE := $(WORK_HOME)/release/pe_tile/$(TILE_VARIANT)
export PE_RELEASE_SDC := $(TILE)/6_final.sdc
export VERILOG_DEFINES += -DPE_TILE_BLACKBOX

# srams: b4 is the weight and result banks, the plain one the activation banks
export SRAM_NAMES := sram_sp_128x64_b4 sram_sp_128x64
SRAM := $(ROOT)/ip/fakeram/sram_sp_128x64
SRAM_LEFS := $(ROOT)/ip/lef/sram_sp_128x64_b4.lef $(ROOT)/ip/lef/sram_sp_128x64__clk_n_rd_e.lef
# clock the b4 banks this many ps early, for their 50 ps hold time
SRAM_CLK_EARLY_PS ?= 30
SRAM_B4_LIB := $(SRAM)_b4.lib
ifneq ($(SRAM_CLK_EARLY_PS),0)
SRAM_B4_LIB := $(WORK_HOME)/sram_early/$(SRAM_CLK_EARLY_PS)/$(notdir $(SRAM))_b4.lib
$(shell [ $(SRAM_B4_LIB) -nt $(SRAM)_b4.lib ] || { mkdir -p $(dir $(SRAM_B4_LIB)) && \
  awk -v ps=$(SRAM_CLK_EARLY_PS) -f $(HERE)/synth/sram_early.awk $(SRAM)_b4.lib > $(SRAM_B4_LIB); })
endif

export ADDITIONAL_LEFS := $(SRAM_LEFS) $(TILE)/pe_tile.lef
export ADDITIONAL_LIBS := $(SRAM_B4_LIB) $(SRAM).lib $(TILE)/pe_tile_$(CORNER).lib
export ADDITIONAL_GDS := $(TILE)/6_final.gds
# the srams have no gds. def2stream reads this as one regex
export GDS_ALLOW_EMPTY := $(subst $() ,|,$(SRAM_NAMES))

# synthesis
export VERILOG_FILES := $(addprefix $(ROOT)/,$(shell sed 's/#.*//' $(ROOT)/rtl/files.f)) \
  $(SRAM)_b4.bb.v $(SRAM).bb.v
export SYNTH_HIERARCHICAL := 1
export SYNTH_MINIMUM_KEEP_SIZE ?= 0
export CLKGATE_MAP_FILE := $(HERE)/synth/clkgate.v

# floorplan
# um. changing the die needs new macros.tcl, seed_cells.txt and regions
export DIE_AREA := 0.000 0.000 214.866 180.360
export CORE_AREA := 2.052 2.160 212.814 178.200
export CORE_UTILIZATION :=
export MACRO_PLACEMENT_TCL := $(HERE)/floorplan/macros.tcl
export MACRO_PLACE_HALO := 0.540 0.540
export MACRO_ROWS_HALO_X ?= 0.54
export MACRO_ROWS_HALO_Y ?= 0.54
export FOOTPRINT_TCL := $(HERE)/floorplan/pins.tcl
# width of the three data buses at the die edge, 1 is the original
export IO_SPREAD ?= 1.15
export PDN_TCL := $(HERE)/floorplan/power_grid.tcl
export PD_DEFER_POWER_PINS := 1
# flop vts, then the partition
export POST_FLOORPLAN_TCL := $(HERE)/floorplan/post_floorplan.tcl

# placement
# density outside the regions
export PLACE_DENSITY ?= 0.80
ifeq ($(PD_FLOORPLAN),)
export PD_SEED_CELLS := $(HERE)/place/seed_cells.txt
export PRE_GLOBAL_PLACE_TCL := $(PD)/tcl/seed_place.tcl
# x0 y0 x1 y1 in um, empty for none
export REQUANT_REGION ?= 2.052 12.69 180 41.4
export SCHED_REGION ?= 44 163.62 122 167.4
ifneq ($(strip $(REQUANT_REGION)$(SCHED_REGION)),)
export PRE_GLOBAL_PLACE_TCL := $(HERE)/place/place_regions.tcl
export POST_GLOBAL_PLACE_TCL := $(HERE)/place/release_regions.tcl
endif
else
# another floorplan: the cell start does not fit, cluster by partition
export PRE_GLOBAL_PLACE_TCL := $(HERE)/place/cluster_cells.tcl
endif
# timing-driven partition over the 500 worst paths
export PAR_TIMING ?= true
export PAR_TOP_N ?= 500

# timing repair, ps
export ENABLE_PLACE_REPAIR_TIMING ?= 1
# setup: spare at place, then only what routing costs. ORFS skips hold buffers on paths under this
export SETUP_SLACK_MARGIN ?= 120
POST_CTS_SETUP_SLACK_MARGIN ?= 30
do-4_1_cts do-5_1_grt: override SETUP_SLACK_MARGIN = $(POST_CTS_SETUP_SLACK_MARGIN)
# hold: none at place (ideal clocks), zero margin at cts, routing drift covered at grt
export HOLD_SLACK_MARGIN ?= 6
PLACE_HOLD_SLACK_MARGIN ?= -100
do-3_4_place_resized: override HOLD_SLACK_MARGIN = $(PLACE_HOLD_SLACK_MARGIN)
CTS_HOLD_SLACK_MARGIN ?= 0
do-4_1_cts: override HOLD_SLACK_MARGIN = $(CTS_HOLD_SLACK_MARGIN)

# clock tree
# large buffers only: a BUFx2 on a long clock net slows down once routed
export CTS_ARGS ?= -sink_clustering_enable -repair_clock_nets \
  -buf_list {BUFx8_ASAP7_75t_R BUFx10_ASAP7_75t_R BUFx12f_ASAP7_75t_R BUFx16f_ASAP7_75t_R BUFx24_ASAP7_75t_R} \
  -sink_buffer_max_cap_derate 0.1
export CTS_USEFUL_SKEW ?= 0
# lets cts split and resize the clock gates DONT_USE_CELLS bans
export PRE_CTS_TCL := $(PD)/tcl/icg_cluster.tcl
export POST_CTS_TCL := $(HERE)/timing/tile_timing.tcl

# routing
export MIN_ROUTING_LAYER ?= M1
export MIN_CLK_ROUTING_LAYER ?= M1
export MAX_ROUTING_LAYER ?= M9
export POST_GLOBAL_ROUTE_TCL := $(HERE)/timing/grt_repair.tcl

# signoff
# pd verify sim: cocotb benches on the run's gates, with the tile it was built with
export PD_VERIFY_SIM = make -C $(ROOT) gl VARIANT=$$PD_VARIANT NETLIST=$$PD_NETLIST TILE_VARIANT=$(TILE_VARIANT)

# rebuild rules
include $(HERE)/place/partition.mk
$(PAR_RUN)/2_1_floorplan.odb: $(HERE)/floorplan/flop_vt.tcl $(HERE)/place/partition.tcl
include $(HERE)/synth/netlist_cache.mk
