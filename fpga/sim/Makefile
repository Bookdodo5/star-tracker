# Simulation of the star tracker core with Verilator.   make        build and run everything
ROOT  := $(abspath ../..)
RTL   := $(filter-out ../rtl/star_tracker_top.v,$(wildcard ../rtl/*.v))
ID    := $(ROOT)/identifier
OUT   ?= build
JOBS  ?= $(shell nproc)
CSRC  := attitude camera_model catalog_db identify_tetra star_math verify
COBJ  := $(CSRC:%=$(OUT)/%.o) $(OUT)/catalog_db_generated.o $(OUT)/tetra_db_generated.o
CPP   := tb.cpp $(ROOT)/fpga/ps/star_tracker.cpp $(ROOT)/fpga/ps/bringup.cpp $(ROOT)/fpga/ps/sky.cpp $(ROOT)/centroid/centroid_extract.cpp $(ROOT)/live/live_identify.cpp
HDR   := sim_core.h reference.h $(wildcard ../ps/*.h)

.PHONY: all test build clean
all: test

$(OUT)/%.o: $(ID)/src/%.c ; @mkdir -p $(OUT); gcc -O2 -I$(ID)/include -c $< -o $@
$(OUT)/%.o: $(ID)/generated/%.c ; @mkdir -p $(OUT); gcc -O1 -I$(ID)/include -c $< -o $@

define TB
$(OUT)/tb_$(1)x$(2): $$(RTL) $$(CPP) $$(HDR) $$(COBJ)
	verilator --cc --exe --build -j $$(JOBS) -O3 --x-assign unique --x-initial unique --top-module st_core -GW=$(1) -GH=$(2) \
	  -GI2C_QDIV=25 -Wno-fatal -Wno-WIDTHEXPAND -Wno-BLKSEQ -Wno-SYNCASYNCNET --Mdir $(OUT)/obj_$(1) \
	  -CFLAGS "-O2 -std=c++17 -DSIM_W=$(1) -DSIM_H=$(2) -I$(ID)/include" -o ../tb_$(1)x$(2) \
	  $$(RTL) $$(abspath $$(CPP)) $$(abspath $$(COBJ)) > $(OUT)/build_$(1).log 2>&1 || (cat $(OUT)/build_$(1).log; exit 1)
endef
$(eval $(call TB,752,480))
$(eval $(call TB,64,48))

build: $(OUT)/tb_752x480 $(OUT)/tb_64x48

# independent runs, side by side
RUNS := small-pixels-1 small-pixels-2 small-software-1 small-camera-1 full-pixels-1 full-software-1 full-camera-1 full-stress-1 full-sky-1 full-sky-2 full-bringup-1
test: build
	@$(MAKE) --no-print-directory -k -j $(JOBS) $(RUNS:%=run-%) && echo "ALL PASSED"
run-small-pixels-%:   ; @$(OUT)/tb_64x48 pixels $* 400
run-small-software-%: ; @$(OUT)/tb_64x48 software $* 400
run-small-camera-%:   ; @$(OUT)/tb_64x48 camera
run-full-pixels-%:    ; @$(OUT)/tb_752x480 pixels $* 12
run-full-software-%:  ; @$(OUT)/tb_752x480 software $* 16
run-full-camera-%:    ; @$(OUT)/tb_752x480 camera
run-full-stress-%:    ; @$(OUT)/tb_752x480 stress
run-full-bringup-%:   ; @$(OUT)/tb_752x480 bringup
run-full-sky-%:       ; @$(OUT)/tb_752x480 sky $* 40
clean: ; rm -rf $(OUT)
