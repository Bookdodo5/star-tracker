# PL optimisation: camera path, I2C, resources

## Answers in short

* **Gray code: already in use, and right.** Both FIFO pointers cross as registered Gray code through two flip-flops.
* **FIFO size: stays 2048 x 9.** That is exactly one RAMB18 and no logic. Smaller versions were tried and rejected, see below.
* **I2C: was sound on a good bus, but slow and trusting.** It ran at 100 kHz without looking at the clock line. It now
  runs at up to 385 kHz (the sensor allows 400), waits for slow edges, ignores spikes and reports a dead bus.
* **The PL is not the bottleneck, the camera is** (60 frames/s at most, 16.7 ms per frame). So logic was traded for
  time where time is plentiful, and the freed margin went into 100 MHz timing.

## Before and after (post-route, xc7z010)

| | Before | After | Change |
|---|---|---|---|
| Setup slack at 100 MHz (WNS) | 0.187 ns | 1.004 ns | 5 times the margin |
| Hold slack (WHS) | 0.035 ns | 0.022 ns | met; normal variation |
| Slice LUTs | 5,904 (33.6 %) | 4,478 (25.4 %) | -24 % |
| Flip-flops | 5,293 | 4,221 | -20 % |
| LUTs used as memory | 637 | 427 | -33 % |
| Block RAM tiles | 8 | 8.5 of 60 | +1 RAMB18 |
| DSPs | 5 | 5 | |
| Total power (estimate) | 1.710 W | 1.707 W | the PS alone is 1.529 W |
| Last pixel to packet, stars | 0.41 ms | 0.50 ms | +0.10 ms, 0.6 % of a frame |
| Register write + read back | 860 µs | 244 µs | 3.5 times faster |
| Results | | identical | every Verilator check passes |

LUTs per block: labelling 2,329 to 1,282, star graph 2,136 to 1,740, I2C 77 to 91, FIFO about 38 both times.

# Timing diagrams

All diagrams are drawn by `sim_vivado/waves.py` from waveforms recorded in simulation. The VCD files are in
`build/waves/` and open in GTKWave.

## Camera side of the FIFO

![Verilator, build/waves/fifo.vcd. Blue: camera clock. Orange: 100 MHz clock.](docs/fig_fifo.png)

Each step of `wgray` changes one bit, so `wgray_r1` can only catch the old or the new pointer. A written pixel is
readable 34 ns later here. The reader empties the FIFO faster than the camera fills it: 10 ns against 37.5 ns per pixel.

![Verilator, one frame period, highest fill in each microsecond.](docs/fig_fill.png)

## I2C

![Icarus Verilog, rtl/st_i2c.v against the sensor model. The old block at 385 kHz ends early: not acknowledged.](docs/fig_i2c.png)

![Verilator, build/waves/i2c_slow.vcd.](docs/fig_i2c_bit.png)

## Labelling

![Verilator, build/waves/label.vcd. The sums are written once, when the run of star pixels ends.](docs/fig_label.png)

## End of a frame

![Verilator, build/waves/frame.csv. The next image starts about 1.4 ms after the last pixel, so 0.5 ms is not close.](docs/fig_frame.png)

# Experiments

## Gray or binary pointers

One million pixels per run; every pointer bit that changes within 1 ns of the sampling edge is caught old or new at random.

| Pointers | Depth | Pointer values that never existed | Pixels lost |
|---|---|---|---|
| binary | 64 | 33,332 | 0 |
| Gray | 64 | 0 | 0 |
| Gray | 2048 | 0 | 0 |
| Gray | 16 | 0 | 2,005 (too small: the reader pauses up to 0.6 µs) |

The binary FIFO lost nothing in this run, because its flags only test for equality. It still acted on wrong pointers
33,332 times. Gray code costs a few XOR gates, so there is no reason to give it up.

## FIFO depth

Highest fill at the real 26.67 MHz camera clock. The comb patterns are not sky; they are chosen to make the labelling
block merge regions as often as possible.

| Picture | Old labelling | New labelling |
|---|---|---|
| Stars | 2 | 2 |
| White noise | 3 | 6 |
| Worst of 72 comb patterns | 102 | 284 |

* **64 or 128 words in LUT RAM:** work for stars, but combs fill them. Lost pixels ruin the frame. Rejected.
* **512 or 1024 words:** save nothing, the smallest block RAM is a RAMB18 either way.
* **2048 words:** 7 times the worst case found. All five pictures of `make -C sim perf` still pass at 40 MHz.

## I2C against a difficult bus

60 random writes with read back in each run. The sensor's datasheet expects 165 ns rise time with 1.5 kΩ pull-ups.

| Block | 165 ns rise | 900 ns rise | 1500 ns rise | 30 ns spikes |
|---|---|---|---|---|
| old, 100 kHz | 60 | 60 | not run | **50** |
| old, only made faster (385 kHz) | 60 | **0** | **0** | **51** |
| new, 385 kHz | 60 | 60 | 60 | 60 |

With 900 ns edges the clock is high for only 38 % of the time, below the 40 % the datasheet asks for. Slow edges like that mean
the pull-ups should be fixed; the new block tolerates them, it does not make them good.

I2C carries only settings, about a dozen registers at start. Pixels use the parallel port. A faster I2C saves
milliseconds once and nothing per frame; the gain that matters is integrity.

# What changed in the RTL

| File | Change | Why |
|---|---|---|
| `st_ccl.v` | sorts 27-bit {label, brightness} instead of the full 64-bit sums | 740 flip-flops and their multiplexers |
| `st_ccl.v` | loads the write data always, decides only the write enable late | removes the old critical path |
| `st_ccl.v` | table of joined labels in block RAM, one wait clock per lookup | frees LUT RAM, shortens the next worst path; costs FIFO fill, see above |
| `st_embed.v` | one barrel shifter for both CORDIC halves, one comparator for the edge sort, neighbour lists in LUT RAM | about 400 LUTs for 0.1 ms |
| `st_dog.v` | image position decoded one clock early | shortens the FIFO read path |
| `st_i2c.v` | reads SCL back, 50 ns filter, 41 µs dead-bus limit, 385 kHz | integrity and speed |
| `star_tracker_top.v`, `st_core.v` | connect the SCL input | for the above |
| `st_async_fifo.v` | declaration order only | Icarus Verilog needs it |

Not changed: the AXI3 to AXI4-Lite converter from Xilinx (384 LUTs). Removing it means an AXI3 slave of our own; with
75 % of the LUTs free that is not worth the risk.

# Repeat it

```
make sim                          # all checks, 1 minute
make -C sim perf                  # FIFO fill and latency
sim/build/perf comb 6 1 21 2 10   # one comb pattern
make -C experiments -j4           # Gray/binary and I2C tables
make -C sim wave; make -C experiments vcd; python3 sim_vivado/waves.py    # diagrams
```
