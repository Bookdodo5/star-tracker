# Star tracker on the ALINX AX7010

The pipeline of this repository on a Zynq xc7z010 with an MT9V034 camera (752 x 480).

```
MT9V034 ─► capture ─► FIFO ─► DoG 3x3/11x11 ─► (opening) ─► labelling, 20 brightest ─► star graph ─► 64-word packet
                      └──────────────────────────── PL, 100 MHz, no frame buffer ────────────────────────────┘
PS (Linux, C++):  read 64 words over AXI4-Lite ─► tetrad lookup ─► verify ─► refine ─► RA / DEC / ROLL
```

| Folder | Contents |
|---|---|
| `rtl/` | Verilog. `star_tracker_top.v` is the board top, `st_core.v` everything except the PS |
| `ps/` | C++ program for the board. Uses the solver in `../identifier` |
| `sim/` | Verilator test bench: the real PS code drives the RTL, a sensor model and an AXI master |
| `constraints/`, `vivado/`, `boot/` | pins, timing, project and JTAG scripts, BOOT.BIN |

New here? Read [HANDOFF.md](HANDOFF.md) first.

**Status:** simulated, not yet run on hardware. Vivado was not available where this was written, so the Vivado, xsct,
xsdb and bootgen scripts were only dry-run with stubs. Yosys estimates about 7,200 LUTs, 600 LUTs of distributed RAM,
4,900 flip-flops, 8 DSPs and 7.5 BRAM36, so it should fit. Timing at 100 MHz is unproven until `make bit` passes.

## Before you start: lens and exposure

* The star database is for a **12 degree** wide field. On this sensor (752 x 6 um) that is a lens of about **21.5 mm**;
  25 mm gives 10.3 degrees, 16 mm gives 16. Short M12 lenses (2 to 4 mm) see far too wide a field and will not solve.
* Magnitude 6.5 is faint. By a rough estimate, 100 ms at f/1.4 and gain 4 gives only a few gray levels, below the
  default threshold of 20. Expect to need a longer `--exposure`, a lower `--threshold`, or both.

## Board bring-up

Do the steps in order; each one checks something the next one relies on. Needs Vivado/Vitis 2023.2 in `PATH`,
`cmake`, `g++-arm-linux-gnueabihf`, and `verilator` for step 1.

**1. Simulate** (under a minute after the build): `make sim` must end with `ALL PASSED`.

**2. Build:** `make app`, then `make project bit`. `make bit` fails if timing is not met. Results are
`build/star_tracker.bit` and `build/star_tracker.xsa`.

If you have an XSA that is known to work on this board, compare the PS settings. Only clock (0xF80001xx) lines should
differ; DDR and MIO lines must not:

```sh
diff <(unzip -p OLD.xsa ps7_init.tcl) <(unzip -p build/star_tracker.xsa ps7_init.tcl)
```

**3. Wire the camera with the power off.** J10:

| Pin | 1 | 3 to 10 | 11 | 12 | 13 | 14 | 15 | 16 | 17 | 18 | 39 |
|---|---|---|---|---|---|---|---|---|---|---|---|
| Signal | GND | D0 to D7 | VSYNC | HREF | SCL | SDA | RESET | PCLK | EXP | STB | 3.3 V |

**4. Load the PL.** Either way:

* *Quick, over JTAG into a running Linux.* First stop every program that uses the PL. The SD image of the
  ax7010_camera project starts `padbridge`, which writes to the same address: `sudo killall padbridge`. Then
  `make program-linux`, and add `--set-fclk` to the first `star_tracker_ps` command after each load.
* *Permanent, SD card.* `make fsbl`, then `make boot IMAGES=<petalinux project>/images/linux`. **Keep a copy of the
  old BOOT.BIN**, then copy `build/BOOT.BIN` to the card. The kernel arguments must contain `clk_ignore_unused`,
  otherwise Linux may stop the PL clock. Disable `padbridge` in that image.

Without Linux: `xsdb vivado/program.tcl bare`, then `xsdb -interactive vivado/regs.tcl` and `st_check`, `st_run`.

**5. Copy the program and test the PL without the camera:**

```sh
make push BOARD=petalinux@<ip>
sudo /tmp/star_tracker_ps --selftest        # 5 rendered star fields; must print PASS
```

**6. Test the camera wiring:** `sudo /tmp/star_tracker_ps --camtest`. It names every data line that is stuck or swapped.

**7. Focus** by day on something far away: `--focus --exposure 1` prints a sharpness number to maximise, and
`--snapshot /tmp/a.pgm --exposure 1` saves a picture (keep the scene still, it is collected over 120 frames).

**8. Night sky:**

```sh
sudo ./star_tracker_ps --fov 12 --stars --exposure 300 --threshold 8     # adjust until 8 to 20 stars are listed
sudo ./star_tracker_ps --fov 12 --fov-search --exposure 300 --threshold 8 # measures the real field of view
sudo ./star_tracker_ps --fov <measured> --exposure 300 --threshold 8
```

At least 8 stars are needed for a solution. `--mirror` is for optics that mirror the image.

| LED | On means |
|---|---|
| 1 | blinks with the frames |
| 2 | the last frame had at least 8 stars |
| 3 | the camera pixel clock is present |
| 4 | the last frame was too busy (label memory or pixel FIFO overflow) |

| Problem | Look at |
|---|---|
| `FCLK_CLK0 is ... MHz` | the board booted from another design: `--set-fclk` or the new BOOT.BIN |
| Board freezes on the first access | the PL is not loaded or its clock is stopped; power-cycle |
| `PL id is ...` | another bitstream is loaded |
| `no MT9V034` | pins 13, 14, 15, power and ground |
| Pixel clock 0 kHz | pin 16 |
| Wrong frame size | pins 11, 12 and 16; short wires, and a ground next to PCLK |
| `LABEL OVERFLOW` | too much light or noise: higher threshold, shorter exposure |

## Packet

Always 64 words (256 bytes), whatever the number of stars; unused slots are zero.

| Word | Contents |
|---|---|
| 0 | `0xA57A` in 31:16, frame number |
| 1 | time of the first pixel, us |
| 2 | stars 4:0, tetrads 11:8, label overflow 12, FIFO overflow 13, components 31:16 |
| 3 | sum of the other 63 words |
| 4 to 33 | 20 stars, brightest first, two per 3 words: `{y0,x0} {y1,x1} {b1,b0}`; x, y in 1/64 pixel, b = brightness / 2 |
| 34 to 63 | 10 tetrads of 3 words: `{f0, d,c,b,a} {f2,f1} {f4,f3}`; a to d are star numbers, f the five edge ratios x 65535 |

The graph links each of the 16 brightest stars to its first four fainter neighbours within 6.6443 degrees, the gather
radius of the database. The tetrads take three of those four, first one per star, then the next combination.

The register map is at the top of `rtl/st_axil.v` (base 0x43C00000).

## What the simulation covers

* Centroids are identical to `centroid_extract.cpp`, including the order; the packet adds the sub-pixel part.
* Tetrad features are within 3/65535 of a double-precision reference.
* Rendered skies down to magnitude 6.5: the same number of fields solve as with the software pipeline, usually to within
  0.002 degrees. The renderer is ideal (no distortion, hot pixels or clouds); expect less on a real sky.
* Camera path with the sensor's timing, I2C, short frames, restarts, a locked packet, overflow and wrong wiring.

Known limits:

* A frame can use 1023 provisional labels. Beyond that the packet is flagged and its star list is incomplete.
* With a close star pair in view the solver can keep its unrefined attitude (0.02 degrees off in one of 80 fields). The
  score rule in `identify_tetra.c` causes this, on the PC as well.
* `--fallback` adds the full software search for frames where the 10 tetrads fail. It gains a few fields but can block
  for seconds on the ARM.
