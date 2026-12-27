# Design experiments behind the choices in ../rtl (see ../OPTIMISATION.md).   make -j8
OUT := ../build/experiments
SED_SKEW := s/wgray_r1 <= wgray;/wgray_r1 <= skew(wgray, wold, wt);/; s/rgray_w1 <= rgray;/rgray_w1 <= skew(rgray, rold, rt);/; \
  s/^    \/\/ ---- write side/reg [AW:0] wold=0, rold=0, wp=0, rp=0; time wt=0, rt=0; always @(wgray) begin wold=wp; wp=wgray; wt=$$time; end \
  always @(rgray) begin rold=rp; rp=rgray; rt=$$time; end \
  function [AW:0] skew(input [AW:0] now, input [AW:0] old, input time t); reg [AW:0] m; begin m = $$urandom; \
  skew = ($$time - t < 1000) ? (now \& m | old \& ~m) : now; end endfunction/; \
  s/^endmodule/integer odd=0; always @(posedge rclk) begin \#1 if (wgray_r1 != wp \&\& wgray_r1 != wold) odd = odd + 1; end\nendmodule/
SED_BIN := s/ ^ (wbin_n >> 1)//; s/ ^ (rbin_n >> 1)//; s/{~rgray_w2\[AW:AW-1\], rgray_w2\[AW-2:0\]}/{~rgray_w2[AW], rgray_w2[AW-1:0]}/
.PHONY: all fifo i2c
all: fifo i2c
$(OUT)/fifo_gray.sv: ../rtl/st_async_fifo.v Makefile ; @mkdir -p $(OUT); sed '$(SED_SKEW)' $< > $@
$(OUT)/fifo_bin.sv: $(OUT)/fifo_gray.sv ; @sed '$(SED_BIN)' $< > $@
fifo: fifo-gray-6 fifo-bin-6 fifo-gray-4 fifo-gray-11
fifo-%: fifo_cdc_tb.sv $(OUT)/fifo_gray.sv $(OUT)/fifo_bin.sv
	@set -- $(subst -, ,$*); iverilog -g2012 -DN=1000000 -DAW=$$2 -DNAME=\"$$1\" -o $(OUT)/$@.vvp fifo_cdc_tb.sv $(OUT)/fifo_$$1.sv && vvp -n $(OUT)/$@.vvp | grep -v finish
I2C := old100-165-0 old100-900-0 old100-165-30 old385-165-0 old385-900-0 old385-1500-0 old385-165-30 \
       new385-165-0 new385-900-0 new385-1500-0 new385-165-30 new385-165-40
i2c: $(I2C:%=i2c-%)
i2c-%: i2c_tb.sv ../rtl/st_i2c.v old/st_i2c_old.v ../sim_vivado/mt9v034_model.sv
	@mkdir -p $(OUT)/$@; : > $(OUT)/$@/frame.mem; set -- $(subst -, ,$*); case $$1 in old100) d="-DDUT=st_i2c_old -DQDIV=250";; old385) d="-DDUT=st_i2c_old -DQDIV=65";; *) d="-DDUT=st_i2c -DQDIV=65 -DNEW";; esac; \
	iverilog -g2012 $$d -DNAME=\"$$1\" -o $(OUT)/$@/t.vvp $^ && vvp -n $(OUT)/$@/t.vvp +rise=$$2 +spike=$$3 +dir=$(OUT)/$@ | grep correct
# traces for ../sim_vivado/waves.py
.PHONY: vcd
vcd: i2c-old100-165-0 i2c-old385-900-0 i2c-new385-900-0
	@mkdir -p ../build/waves; for c in old100-165 old385-900 new385-900; do d=$(OUT)/i2c-$$c-0; \
	  vvp -n $$d/t.vvp +rise=$${c#*-} +spike=0 +dir=$$d +vcd=../build/waves/i2c_$$c.vcd | grep correct; done
