.DEFAULT_GOAL := help
PYTHON ?= $(if $(wildcard .venv/bin/python),.venv/bin/python,python3)

PD ?= $(abspath ../pd)
ORFS_HOME ?= $(HOME)/eda/orfs/OpenROAD-flow-scripts
ORFS_FLOW ?= $(ORFS_HOME)/flow
# yosys from ORFS's build: pd exec runs a command with ORFS's env.sh sourced
ORFS_ENV := $(PD)/pd exec
# make gl: array_top's pd run, and its tile from the release (config/array_top/config.mk's default)
VARIANT ?= base
export TILE_VARIANT ?= pe_tile_98_final
NETLIST ?= build/pd/results/asap7/array_top/$(VARIANT)/6_final.v

RTL := $(shell sed 's/#.*//' rtl/files.f)
SIM_MODELS := dv/sim/openroad_clkgate.sv ip/fakeram/sram_sp_128x64.v ip/fakeram/sram_sp_128x64_b4.v

FREEZE_DIRS = rtl dv/sim dv/formal ip config/pe_tile config/asap7
include mk/freeze.mk

.PHONY: help test test-qn lint formal gl prune-sim clean distclean

help:
	@echo 'verify    make test [RUN="pe array_top"] [WAVES=1]   cocotb benches (dv/sim/run.py)'
	@echo '          make lint | test-qn | formal'
	@echo '          make freeze | check-freeze   hash $(FREEZE_DIRS) | compare with the hashes'
	@echo '          make gl [VARIANT=base] [NETLIST=...] [TILE_VARIANT=$(TILE_VARIANT)] gate-level simulation of the hardened array'
	@echo 'cleanup   make prune-sim   free Verilator build space, keep logs, waveforms and test results'
	@echo 'harden    pd -d pe_tile finish | pd -d array_top finish   (pd help)'

# verification
test:
	@$(PYTHON) dv/sim/run.py $(RUN) $(if $(WAVES),--waves)

test-qn:
	@mkdir -p build/sim/qn
	verilator --binary -j 3 --Mdir build/sim/qn --top-module test_qn \
		rtl/array_pkg.sv rtl/requant/requant_pkg.sv rtl/requant/delay_ring.sv rtl/requant/requant.sv rtl/array/delay_line.sv \
		dv/sim/openroad_clkgate.sv dv/sim/tb/test_qn.sv
	build/sim/qn/Vtest_qn

lint:
	verilator --lint-only -Wall --timing rtl/lint.vlt --top-module array_top $(RTL) $(SIM_MODELS)

formal:
	@mkdir -p build
	@$(ORFS_ENV) yosys -q -l build/formal.log dv/formal/arith_equiv.ys > /dev/null \
		|| { grep -E "proof|FAIL|ERROR" build/formal.log; echo 'FORMAL: FAIL'; exit 1; }
	@grep -E "Final proof equation|SUCCESS" build/formal.log | sed 's/^/  /'
	@echo 'FORMAL: PASS'

gl:
	$(PYTHON) dv/sim/run.py --gl $(ORFS_FLOW)/platforms/asap7/verilog/stdcell \
		$(NETLIST) build/pd/release/pe_tile/$(TILE_VARIANT)/6_final.v

prune-sim:
	@rm -rf build/sim/qn
	@if test -d build/sim; then \
		find build/sim -mindepth 2 -maxdepth 2 -type f \
		  \( -name 'Vtop*.cpp' -o -name 'Vtop*.h' -o -name 'Vtop*.gch' -o -name 'Vtop*.mk' \
		     -o -name 'Vtop*.dat' -o -name 'Vtop*.a' -o -name 'Vtop*.o' -o -name 'Vtop*.d' \
		     -o -name 'verilat*.o' -o -name 'verilat*.d' \
		     -o -name pe -o -name systolic_array -o -name array_top \) -delete; \
	fi

# sim and proof outputs, pd runs stay (pd -d <design> clean_all)
clean:
	rm -rf build/sim build/formal.log
	find dv config -name __pycache__ -type d -prune -exec rm -rf {} +

# Includes pd runs and released tiles. Keep historical archives.
distclean: clean
	@if test -d build; then find build -mindepth 1 -maxdepth 1 ! -name archive -exec rm -rf -- {} +; fi
