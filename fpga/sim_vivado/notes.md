# Findings

1. **QSPI feedback clock (MIO 8) is off in this design, on in the board's known-good design.** `ax7010_camera.xsa`
   sets `PCW_QSPI_GRP_FBCLK_ENABLE = 1` on MIO 8 (MIO_PIN_08 = 0x602); `vivado/create_project.tcl` does not (0x600).
   The README says MIO lines must not differ. Booting from the SD card does not use QSPI, but Linux's QSPI flash driver
   may misread at high clock rates without the feedback clock. Fix (not applied): add
   `CONFIG.PCW_QSPI_GRP_FBCLK_ENABLE {1}` to the PS7 settings in `create_project.tcl`. All DDR registers match.
2. **`make fsbl` cannot run on this machine yet.** `xsct` in PATH is `/usr/bin/xsct`, an X11 colour-temperature tool.
   The PetaLinux copy of Xilinx xsct lacks the FSBL sources and the bare-metal compiler setup. Install Vitis 2023.2
   (it includes xsct) and source its `settings64.sh`, or build the FSBL with PetaLinux from the new XSA. The FSBL in the
   existing PetaLinux image sets FCLK_CLK0 to 50 MHz; with it the PL would run at half speed.
3. **`make project` works** with Vivado 2023.2: the block design validates and generates with no errors.
4. **The whole board design works in simulation**: two packets through camera pins, capture, PL pipeline, AXI4-Lite,
   protocol converter and PS7 model, each with the same 19 stars as `extract_centroids()`, solved by the real PS code
   to 0.0009 degrees of the truth. The PL timer measured the sensor frame period to within 1 us.
5. **`make bit` passes timing at 100 MHz** (WNS +1.004 ns, WHS +0.022 ns) with the optimised design: 4,478 LUTs (25 %).
   All clock domain crossings are reported safe.
6. Earlier one-off measurements in HANDOFF.md agree: PIXCLK reads 26664 kHz in both simulators.

# Still open

* With Vitis: `make fsbl` and a real BOOT.BIN; then the board steps of the README.
* The camera's own I2C pull-ups and edges can only be measured on the real board with an oscilloscope.
