# Share mapped RTL across physical variants, including "base". Bump for a
# tool/library change, or a synthesis experiment outside the knobs below.
SYNTH_REV ?= 1
ARRAY_RESULTS := $(WORK_HOME)/results/$(PLATFORM)/$(DESIGN_NAME)
RUN_DIR := $(ARRAY_RESULTS)/$(FLOW_VARIANT)
SYNTH_INPUTS := $(VERILOG_FILES) $(ADDER_MAP_FILE) $(CLKGATE_MAP_FILE)
MISSING_INPUTS := $(filter-out $(wildcard $(SYNTH_INPUTS)),$(SYNTH_INPUTS))
ifneq ($(MISSING_INPUTS),)
$(error Missing RTL inputs: $(MISSING_INPUTS))
endif
# contents only: comments, blank lines and file locations do not change the netlist
SYNTH_KEY := $(shell { sed 's://.*::; s/[[:space:]]*$$//; /^$$/d' $(SYNTH_INPUTS) && \
  printf '%s\n' '$(VERILOG_DEFINES)' '$(SYNTH_HIERARCHICAL)' '$(SYNTH_MINIMUM_KEEP_SIZE)' '$(INFER_CLKGATES)' '$(SYNTH_REV)'; } | sha256sum | cut -c1-20)
CACHE_HOME := $(WORK_HOME)/.netlists/$(DESIGN_NAME)
MAPPED := $(CACHE_HOME)/results/$(PLATFORM)/$(DESIGN_NAME)/$(SYNTH_KEY)/1_2_yosys.v

ifeq ($(ARRAY_CACHE_BUILD),1)
# Immutable build. The key already accounts for source changes.
override YOSYS_DEPENDENCIES :=
else ifeq ($(strip $(SYNTH_NETLIST_FILES)),)
# Use the ORFS sub-make so command-line defines survive. Recheck the target
# inside the lock when two physical variants request the same key.
$(MAPPED):
	@echo "array_top: mapping changed synthesis inputs"
	@mkdir -p $(CACHE_HOME)
	@bash -c '$(UNSET_VARS); exec "$$@"' -- flock $(CACHE_HOME)/$(SYNTH_KEY).lock \
	  $(SUB_MAKE) ARRAY_CACHE_BUILD=1 TILE=$(TILE) WORK_HOME=$(CACHE_HOME) FLOW_VARIANT=$(SYNTH_KEY) $@

# A local copy gives even a switch back to an older key a fresh timestamp.
# ORFS copies this timestamp to 1_2_yosys.v and skips writing RTLIL on import.
export SYNTH_NETLIST_FILES := $(RUN_DIR)/1_cached.v
override YOSYS_DEPENDENCIES := $(SYNTH_NETLIST_FILES)
.INTERMEDIATE: $(RUN_DIR)/1_1_yosys_canonicalize.rtlil
ifneq ($(file <$(RUN_DIR)/1_cached.key),$(SYNTH_KEY))
.PHONY: array_change_rtl
$(SYNTH_NETLIST_FILES): array_change_rtl
endif
$(SYNTH_NETLIST_FILES): $(MAPPED)
	@echo "array_top: importing shared netlist into $(FLOW_VARIANT)"
	@mkdir -p $(@D)
	@cp $(MAPPED) $@.tmp && mv $@.tmp $@
	@echo $(SYNTH_KEY) > $(RUN_DIR)/1_cached.key
endif
