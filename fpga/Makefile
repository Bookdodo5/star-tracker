# Star tracker on the ALINX AX7010. Vivado, xsct, xsdb and bootgen must be in PATH (source Vivado/Vitis settings64.sh).
BOARD ?= petalinux@192.168.1.10
JOBS  ?= 3
.PHONY: help sim app project bit fsbl boot program-linux push clean
help:
	@echo "make sim             simulate the RTL together with the PS code (Verilator)"
	@echo "make app             cross-compile build/app/star_tracker_ps (arm-linux-gnueabihf-g++)"
	@echo "make project bit     Vivado project, then bitstream and XSA (JOBS=$(JOBS))"
	@echo "make fsbl            first stage boot loader from the XSA (xsct)"
	@echo "make boot IMAGES=dir build/BOOT.BIN with U-Boot and device tree from PetaLinux images/linux"
	@echo "make program-linux   load only the PL over JTAG into a board that runs Linux"
	@echo "make push BOARD=user@ip   copy the program to the board's /tmp"
sim: ; $(MAKE) -C sim test
app:
	cmake -S ps -B build/app -DCMAKE_TOOLCHAIN_FILE=$(CURDIR)/ps/arm-linux-gnueabihf.cmake
	cmake --build build/app -j$(JOBS)
project: ; mkdir -p build && cd build && vivado -mode batch -nojournal -log project.log -source ../vivado/create_project.tcl
bit: ; cd build && vivado -mode batch -nojournal -log build.log -source ../vivado/build.tcl -tclargs $(JOBS)
fsbl: ; xsct boot/make_fsbl.tcl
boot: ; boot/make_boot.sh $(IMAGES)
program-linux: ; xsdb vivado/program.tcl linux
push: ; scp build/app/star_tracker_ps $(BOARD):/tmp/
clean: ; rm -rf build sim/build
