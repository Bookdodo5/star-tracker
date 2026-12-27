# Vivado simulation of the whole board design (star_tracker_top + block design + camera model).
#   make            picture, xsim run, packet check; ends with ALL PASSED     (needs make project in ../ first)
#   make SEED=7 FRAMES=3
ROOT   := $(abspath ../..)
ID     := $(ROOT)/identifier
OUT    ?= $(abspath ../build/sim_vivado)
SEED   ?= 1
FRAMES ?= 2
CSRC   := $(ID)/src/attitude.c $(ID)/src/camera_model.c $(ID)/src/catalog_db.c $(ID)/src/identify_tetra.c \
          $(ID)/src/star_math.c $(ID)/src/verify.c $(ID)/generated/catalog_db_generated.c $(ID)/generated/tetra_db_generated.c
COBJ   := $(patsubst %.c,$(OUT)/obj/%.o,$(notdir $(CSRC)))
CPP    := frame_tool.cpp ../ps/star_tracker.cpp ../ps/sky.cpp $(ROOT)/centroid/centroid_extract.cpp

.PHONY: all test frame xsim check clean
all: test
test: check
	@echo "ALL PASSED"

$(OUT)/obj/%.o: $(ID)/src/%.c       ; @mkdir -p $(@D); gcc -O2 -I$(ID)/include -c $< -o $@
$(OUT)/obj/%.o: $(ID)/generated/%.c ; @mkdir -p $(@D); gcc -O1 -I$(ID)/include -c $< -o $@
$(OUT)/frame_tool: $(CPP) $(COBJ) ../ps/*.h
	g++ -O2 -std=c++17 -I$(ID)/include -o $@ $(CPP) $(COBJ) -lm

frame: $(OUT)/frame_tool
	$(OUT)/frame_tool gen $(SEED) $(OUT)

xsim: frame
	rm -f $(OUT)/packet_*.txt
	cd $(OUT) && vivado -mode batch -nojournal -log $(OUT)/xsim.log -source $(CURDIR)/run.tcl -tclargs $(OUT) $(FRAMES)

check: xsim
	$(OUT)/frame_tool check $(OUT)

clean: ; rm -rf $(OUT)
