# Simulations with the Xilinx tools

`../sim` (Verilator) covers `st_core` and below. This folder covers what lies around it, with Vivado 2023.2.
Nothing here needs a board. Run `make project` in `fpga/` first.

| Command (from `fpga/`) | What runs | Time |
|---|---|---|
| `make -C sim_vivado` | xsim of `star_tracker_top` with the real block design, then the packets against the software | about 11 min |
| `bash sim_vivado/tools_sim.sh` | xsct, bootgen and xsdb steps with the real tools, board modelled | about 1 min |
| `python3 sim_vivado/waves.py` | timing diagrams into `docs/`, from recorded waveforms (see its header) | seconds |
| `python3 sim_vivado/report.py` | all logs, `OPTIMISATION.md` and `notes.md` into `build/sim_report/simulation_report.odt` | seconds |

## From a fresh clone to the full report

```sh
sudo apt install -y verilator g++ make iverilog python3-matplotlib pandoc imagemagick   # Verilator 5, Icarus 12 or later
source <Vivado>/2023.2/settings64.sh        # not needed for the first two lines below
mkdir -p build/sim_report && make sim | tee build/sim_report/verilator.log
make -C experiments -j4 && make -C experiments vcd && make -C sim wave && python3 sim_vivado/waves.py
make project && make bit                    # about 4 min, writes build/star_tracker.bit and .xsa
make -C sim_vivado > build/xsim.log.tmp; mv build/xsim.log.tmp build/sim_vivado/make_check.log   # not during make bit: same project
bash sim_vivado/tools_sim.sh > build/tools.log.tmp; mv build/tools.log.tmp build/sim_tools/tools.log
python3 sim_vivado/report.py
```

## Files

| File | Contents |
|---|---|
| `tb_top.sv` | Test bench: Zynq-7000 VIP as the PS (GP0 master, IRQ_F2P), replays `vivado/regs.tcl`, reads packets like `StarTracker::poll_packet()` |
| `mt9v034_model.sv` | The camera on the J10 pins: a port of the model in `../sim/sim_core.h`, on real open-drain I2C wires |
| `frame_tool.cpp` | Picture from `render_sky()`, expected stars from `extract_centroids()`; checks packets with `decode_packet()` and `solve()` |
| `run.tcl` | Adds simulation set `sim_top` to the project, has Vivado write the compile scripts, runs xsim to `$finish` |
| `tools_sim.sh` | `boot/make_fsbl.tcl`, `boot/make_boot.sh`, `vivado/program.tcl`, `vivado/regs.tcl`, unchanged, from a copy of the layout |
| `xsdb_board.tcl` | Replaces xsdb's JTAG commands with a model of the PS registers (ps7_init) and the PL registers |
| `waves.py`, `vcd.py` | Draw the timing diagrams of `../OPTIMISATION.md` |
| `notes.md` | Findings, inserted into the report |
| `report.py` | Collects the logs of `make sim`, xsim and `tools_sim.sh` into an .odt |

## What the xsim run checks

FCLK_CLK0 = 100 MHz; the ID at 0x43C00000 through the PS7, the AXI3 to AXI4-Lite converter and the reset block; writes
read back; camera reset and EXPOSURE / STANDBY pins; I2C through the IOBUFs (0x58 answers with 0x1324, the other three
addresses of `regs.tcl` do not; a write and its read-back); PIXCLK; interrupt on IRQ_F2P[0] and its clearing; packets by
single reads and by one 64-byte burst; header, checksum; LEDs; CAMDIM, FRAMES, DROPPED; the frame period measured by
the PL's microsecond timer. Then each packet's stars must equal `extract_centroids()` and the solved attitude must be
within 0.05 degrees of the rendered one.

## Machine-specific notes

* `/usr/bin/xsct` on Ubuntu is an X11 colour tool, not Xilinx xsct. `tools_sim.sh` uses the xsct of the PetaLinux
  install (`XSCT_DIR`). That xsct cannot compile the FSBL; Vitis 2023.2 can. Until then the script uses the PetaLinux
  image's FSBL as a stand-in for the bootgen step only.
* Before `make bit` the XSA has no bitstream and `tools_sim.sh` uses the PetaLinux image's `system.bit` as a stand-in;
  after `make bit` it uses `build/star_tracker.{xsa,bit}`.
