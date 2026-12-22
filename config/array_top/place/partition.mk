# TritonPart settings, overridable as pd ... NAME=value.
export PAR_PLACE_PARTS ?= 8
export PAR_PLACE_SEED ?= 1
export PAR_BALANCE ?= 1.05
export PAR_INITIAL ?= 4
export PAR_BEST ?= 2
export PAR_REFINE_ITERS ?= 2
export PAR_COARSEN_ITERS ?= 8
export PAR_COARSEN_SOLUTIONS ?= 1
export PAR_VCYCLE ?= false
export PAR_TIMING ?= false
export PAR_TOP_N ?= 100
export PAR_GLOBAL_NET_THRESHOLD ?= 1000
export PAR_WRITE_VERILOG ?= 1
export PAR_PLACE_CLUSTER_SIZE ?= 24
export PAR_PLACE_MAX_CLUSTERS ?= 128
export PAR_PLACE_MAX_FANOUT ?= 64

# Rebuild from the affected physical stage when reusing a variant name.
PAR_RUN := $(WORK_HOME)/results/$(PLATFORM)/$(DESIGN_NAME)/$(FLOW_VARIANT)
PAR_KEY := $(DIE_AREA) $(CORE_AREA) $(PAR_PLACE_PARTS) $(PAR_PLACE_SEED) $(PAR_BALANCE) $(PAR_INITIAL) $(PAR_BEST) $(PAR_REFINE_ITERS) $(PAR_COARSEN_ITERS) $(PAR_COARSEN_SOLUTIONS) $(PAR_VCYCLE) $(PAR_TIMING) $(PAR_TOP_N) $(PAR_GLOBAL_NET_THRESHOLD) $(PAR_WRITE_VERILOG)
GPL_KEY := $(PAR_PLACE_CLUSTER_SIZE) $(PAR_PLACE_MAX_CLUSTERS) $(PAR_PLACE_MAX_FANOUT)
.PHONY: array_partition_changed
ifneq ($(file <$(PAR_RUN)/partition.key),$(PAR_KEY))
$(PAR_RUN)/partition.key: array_partition_changed
endif
ifneq ($(file <$(PAR_RUN)/clusters.key),$(GPL_KEY))
$(PAR_RUN)/clusters.key: array_partition_changed
endif
$(PAR_RUN)/partition.key $(PAR_RUN)/clusters.key:
	@mkdir -p $(@D)
	@echo '$(if $(filter partition.key,$(@F)),$(PAR_KEY),$(GPL_KEY))' > $@
$(PAR_RUN)/2_1_floorplan.odb: $(PAR_RUN)/partition.key $(POST_FLOORPLAN_TCL)
$(PAR_RUN)/3_3_place_gp.odb: $(PAR_RUN)/clusters.key $(PRE_GLOBAL_PLACE_TCL)
