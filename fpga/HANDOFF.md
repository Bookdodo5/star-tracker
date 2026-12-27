# Handoff: FPGA star tracker

For the next person or coding agent. Work on branch `verilogconversion/auto`; nothing is merged and there is no PR.
[README.md](README.md) has the design, packet format, wiring, board bring-up and troubleshooting.

## Goal

Run this repository's star tracker on an ALINX AX7010 (xc7z010clg400-1) with an MT9V034: Verilog finds the stars and
builds a star graph, a small packet of constant size goes to the PS over AXI4-Lite, and C++ there runs the existing
TETRA star identification. Design target: stars down to magnitude 6.5.

## Status

| Item | State |
|---|---|
| RTL + PS code in simulation | all tests pass (Verilator 5.020, GCC 13, Ubuntu 24.04) |
| ARM program | cross-compiles; started under qemu only |
| Resources | 4,478 LUTs (25 %), 5 DSPs, 8.5 BRAM36 after routing |
| Vivado build, 100 MHz timing | met, WNS +1.0 ns; see OPTIMISATION.md |
| JTAG, FSBL and BOOT.BIN scripts | **not run on a board**; see sim_vivado/README.md |
| Board, camera, real sky | **never tried** |

## Simulate first

Needs Verilator 5, g++ and make. No Vivado, board or camera. On Windows use WSL2 (Ubuntu 24.04).

```sh
sudo apt install -y verilator g++ make
git clone -b verilogconversion/auto https://github.com/Bookdodo5/star-tracker
cd star-tracker/fpga
make sim            # must end with ALL PASSED
```

This takes one to two minutes on 4 cores. The `camera test: FAIL` lines are expected: that test feeds in bad wiring on
purpose. Only `ALL PASSED` at the end counts. If a build fails, read
`sim/build/build_752.log` and `sim/build/build_64.log`. To run one test, from `fpga/sim`:

```sh
build/tb_752x480 sky 1 10               # seed, number of rendered skies
VERBOSE=1 build/tb_752x480 sky 1 10     # error of each field
build/tb_752x480 sky 1 1 sky.pgm        # also saves the picture
build/tb_752x480 bringup                # the board commands --selftest and --camtest against the RTL
```

`sim/tb.cpp` lists the other tests at the top. The simulation covers `st_core` and below. `star_tracker_top.v`, the
Zynq block design, the pins and the timing constraints are not simulated; only Vivado and the board can check them.

## Next steps

1. `make sim` on the new machine.
2. `make app`, then `make project bit` with Vivado 2023.2. `make bit` stops if timing fails.
   If it does, look at the critical path before changing the clock: 100 MHz is assumed by `CLK_MHZ`, the I2C divider
   and the clock check in `ps/board_check.cpp`.
3. README, "Board bring-up", steps 3 to 8, in order.

## Easy to get wrong

* **Lens:** the database is for a 12 degree field, about 21.5 mm on this sensor. The 2 to 4 mm M12 lenses will not solve.
* **Exposure:** magnitude 6.5 is probably too faint for the defaults (100 ms, threshold 20).
* **`padbridge`** on the existing SD image writes to the same PL address. Stop it first.
* **Clock:** the PL needs FCLK_CLK0 = 100 MHz; add `--set-fclk` after a JTAG load.
* **BOOT.BIN:** keep a copy of the old one.
* **Eight stars** are the minimum for a solution (`VERIFY_MIN_INLIERS`).

## Measured in simulation

One-off measurements; the scripts are not in the repository. Frame rates assume 100 MHz and were
measured before the changes in OPTIMISATION.md.

| Quantity | Result |
|---|---|
| PL speed on star fields | about 2 clocks per pixel, 134 frames/s |
| PL speed, slowest picture tried | 119 frames/s (camera maximum: 60) |
| Highest camera clock tried without overflow | 54 MHz on stars, 48 MHz on noise (camera: 26.67 MHz) |
| Last pixel to finished packet | 0.50 ms on stars, 0.60 ms on noise |
| Solve time on a PC | 0.07 to 1.1 ms for 29 solved fields, 1.7 ms for the one unsolved (7 stars) |
| Solve time on the ARM | not measured; the program prints it for each frame |
| Databases in memory | about 10 MB |

With the default 100 ms exposure the camera gives about 10 frames/s.

## Changes outside `fpga/`

* `identifier/src/identify_tetra.c` and `.h`: added `identify_tetra_seeded()`, which takes ready-made tetrads. The shared
  inner loop moved into helper functions; `identify_tetra()` gave identical results on 400 test fields.
* `README.md` and `.gitignore`: short additions.

## Known issues, left as they are

* `identifier/tests/test_core.c` fails at line 83, and did before this work: it expects 4 stars to pass a check that
  needs 8.
* A close star pair can make the solver keep its unrefined attitude (0.02 degrees off in one of 80 fields). The cause is
  the score rule in `identify_tetra.c`, not the RTL.
* More than 1023 provisional labels in a frame: the packet is flagged and its star list is incomplete.
* `--fallback` (full software search) is off by default because it could block for seconds on the ARM.
