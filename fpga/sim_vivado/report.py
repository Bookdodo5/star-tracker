#!/usr/bin/env python3
"""Collects the simulation logs into build/sim_report/simulation_report.odt (LibreOffice Writer).

   python3 sim_vivado/report.py [--notes NOTES.md]

Reads, when present:
  build/sim_report/verilator.log      output of `make sim` (save it there: make sim | tee build/sim_report/verilator.log)
  build/sim_vivado/                   make -C sim_vivado: make_check.log, xsim_simulate.log, frame.pgm, packet_*.txt
  build/sim_tools/                    sim_vivado/tools_sim.sh: tools.log and the per-step logs
The Markdown next to the .odt is the same report as plain text. Needs pandoc; ImageMagick for the sky picture.
"""
import argparse
import datetime
import pathlib
import re
import subprocess

FPGA = pathlib.Path(__file__).resolve().parent.parent
BUILD = FPGA / "build"
OUT = BUILD / "sim_report"


def read(p):
    p = pathlib.Path(p)
    return p.read_text(errors="replace") if p.exists() else ""


def block(text):
    return "```\n" + text.rstrip() + "\n```\n" if text.strip() else "_(no output)_\n"


def cmd(*args):
    try:
        return subprocess.run(args, capture_output=True, text=True, timeout=60).stdout.strip()
    except Exception:
        return ""


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--notes", default=str(FPGA / "sim_vivado" / "notes.md"), help="Markdown inserted after the summary (findings, next steps)")
    a = ap.parse_args()
    OUT.mkdir(parents=True, exist_ok=True)

    ver = read(OUT / "verilator.log")
    xs_make = read(BUILD / "sim_vivado" / "make_check.log")
    xs_sim = read(BUILD / "sim_vivado" / "xsim_simulate.log")
    tools = read(BUILD / "sim_tools" / "tools.log")

    # ---- results
    ver_ok = ver.rstrip().endswith("ALL PASSED") or "\nALL PASSED" in ver
    ver_checks = sum(int(m) for m in re.findall(r"PASS: (\d+) checks", ver))
    m = re.search(r"XSIM: (\d+) checks, (\d+) failures", xs_sim)
    xs_checks, xs_fail = (int(m[1]), int(m[2])) if m else (0, None)
    m = re.search(r"frame_tool check: (\d+) checks, (\d+) failures", xs_make)
    pk_checks, pk_fail = (int(m[1]), int(m[2])) if m else (0, None)
    m = re.search(r"tools simulation: (\d+) passed, (\d+) failed \((.*)\)", tools)
    tl_pass, tl_fail, tl_kind = (int(m[1]), int(m[2]), m[3]) if m else (0, None, "")

    def verdict(ok, ran):
        return "not run" if not ran else ("**PASS**" if ok else "**FAIL**")

    rows = [
        ("Verilator: RTL core + PS code (`make sim`)", verdict(ver_ok, bool(ver)), f"{ver_checks} checks"),
        ("Vivado xsim: whole board design (`make -C sim_vivado`)", verdict(xs_fail == 0, xs_fail is not None), f"{xs_checks} checks"),
        ("xsim packets against software and truth (`frame_tool check`)", verdict(pk_fail == 0, pk_fail is not None), f"{pk_checks} checks"),
        ("xsct, bootgen, xsdb without a board (`tools_sim.sh`)", verdict(tl_fail == 0, tl_fail is not None), f"{tl_pass} passed, {tl_fail} failed (see Findings)"),
    ]

    md = []
    md.append("---\ntitle: FPGA star tracker, simulation report\n"
              f"date: {datetime.datetime.now():%Y-%m-%d %H:%M}\n---\n")
    commit = cmd("git", "-C", str(FPGA), "rev-parse", "--short", "HEAD")
    branch = cmd("git", "-C", str(FPGA), "rev-parse", "--abbrev-ref", "HEAD")
    md.append(f"Repository branch `{branch}`, commit `{commit}`. Board target ALINX AX7010 (xc7z010clg400-1) "
              "with an MT9V034 camera.\n")
    md.append("# Summary\n")
    md.append("| Simulation | Result | Size |\n|---|---|---|")
    for r in rows:
        md.append(f"| {r[0]} | {r[1]} | {r[2]} |")
    md.append("")
    if tl_kind:
        md.append(f"Tools run used: {tl_kind}.\n")
    md.append(re.sub(r"\]\(docs/(.*?)\)", rf"]({FPGA}/docs/\1){{width=15cm}}", read(FPGA / "OPTIMISATION.md")) + "\n")
    if a.notes:
        md.append(read(a.notes) + "\n")

    md.append("# Tools\n")
    tv = [("Verilator", cmd("verilator", "--version")), ("Vivado", cmd("vivado", "-version").splitlines()[0] if cmd("vivado", "-version") else ""),
          ("pandoc", cmd("pandoc", "--version").splitlines()[0] if cmd("pandoc", "--version") else "")]
    md.append("| Tool | Version |\n|---|---|")
    for n, v in tv:
        md.append(f"| {n} | {v or 'not found'} |")
    md.append("")

    # ---- Verilator
    md.append("# 1. Verilator: `make sim`\n")
    md.append("Covers `st_core` and everything below it, driven by the real PS code (`ps/star_tracker.cpp`). The "
              "`camera test: FAIL` lines are expected: that test wires the camera wrongly on purpose and checks that "
              "`--camtest` names the bad lines.\n")
    keep = [l for l in ver.splitlines() if not re.match(r"(make|verilator|gcc|g\+\+)\b|^\s*$", l)]
    md.append(block("\n".join(keep)))

    # ---- xsim
    md.append("# 2. Vivado xsim: the whole board design\n")
    md.append("`star_tracker_top` with the real block design from `vivado/create_project.tcl` (Xilinx's "
              "processing_system7 VIP, axi_protocol_converter, proc_sys_reset), the top's IBUF/BUFG/IOBUF cells and an "
              "MT9V034 model on the J10 pins (a port of the model in `sim/sim_core.h`). The PS side replays "
              "`vivado/regs.tcl` (`st_check`, `st_run`) over GP0, then reads packets like `StarTracker::poll_packet()`.\n")
    pgm = BUILD / "sim_vivado" / "frame.pgm"
    if pgm.exists():
        png = OUT / "frame.png"
        subprocess.run(["convert", str(pgm), "-auto-level", str(png)], capture_output=True)
        if png.exists():
            line = re.search(r"^frame: .*$", xs_make, re.M)
            md.append(f"![Test picture: render_sky() at a 12 degree field, contrast stretched. {line[0] if line else ''}]({png}){{width=15cm}}\n")
    xs_lines = [l for l in xs_sim.splitlines()
                if re.search(r"FAIL|PL out|FCLK|^id |I2C |pixel clock|packet \d|^frame|XSIM", l) and "ZYNQ_VIP" not in l]
    md.append(block("\n".join(xs_lines)))
    md.append("## Packets against the software pipeline and the truth\n")
    md.append("`frame_tool check` decodes each packet with `StarTracker::decode_packet()`, compares the stars with "
              "`extract_centroids()` exactly as `sim/tb.cpp` does, and solves the packet with `StarTracker::solve()`.\n")
    pk = [l for l in xs_make.splitlines() if re.match(r"(frame: |packet \d|FAIL|frame_tool check)", l)]
    md.append(block("\n".join(pk)))

    # ---- tools
    md.append("# 3. xsct, bootgen and xsdb without a board\n")
    md.append("The repository's scripts run unchanged from a copy of the folder layout (`build/sim_tools/root`). "
              "xsdb's JTAG commands are replaced by `sim_vivado/xsdb_board.tcl`, a model of the PS registers that "
              "ps7_init writes and polls and of the PL registers, answering with the xsim packet.\n")
    md.append(block(tools))

    # ---- build
    rpt = BUILD / "reports"
    tim, util, cdc = read(rpt / "timing.rpt"), read(rpt / "utilization.rpt"), read(rpt / "cdc.rpt")
    if tim:
        md.append("# 4. Build: `make bit`\n")
        m = re.search(r"TIMING: WNS=(-?[\d.]+) WHS=(-?[\d.]+)", read(BUILD / "make_bit.log"))
        if m:
            md.append(f"Timing at 100 MHz is **met**: worst setup slack {m[1]} ns, worst hold slack {m[2]} ns.\n"
                      if float(m[1]) >= 0 and float(m[2]) >= 0 else f"Timing is **not met**: WNS {m[1]} ns, WHS {m[2]} ns.\n")
        md.append("| Resource | Used | Available | % |\n|---|---|---|---|")
        for name in ["Slice LUTs", "LUT as Memory", "Slice Registers", "Block RAM Tile", "DSPs", "Bonded IOB"]:
            m = re.search(r"^\|\s*" + re.escape(name) + r"\s*\|\s*([\d.]+)\s*\|.*?\|\s*([\d.]+)\s*\|\s*([\d.]+)\s*\|$", util, re.M)
            if m:
                md.append(f"| {name} | {m[1]} | {m[2]} | {m[3]} |")
        md.append("")
        sec = tim[tim.find("From Clock:  clk_fpga_0"):]
        path = [l.strip() for l in sec.splitlines()[:40] if re.match(r"\s*(Slack|Source:|Destination:|Data Path Delay|Logic Levels)", l)][:5]
        md.append("Worst path at 100 MHz:\n")
        md.append(block("\n".join(path)))
        rows = [l for l in cdc.splitlines() if re.match(r"(Warning|Info|Critical)\s+\S", l)]
        md.append("Clock domain crossings (`report_cdc`):\n")
        md.append(block("\n".join(rows)))

    # ---- not covered
    md.append("# Not covered\n")
    if not tim:
        md.append("* Synthesis, implementation and 100 MHz timing (`make bit`).")
    md.append("* The pins and I/O standards on the real board, the camera wiring, the lens, exposure and real sky.\n"
              "* A JTAG load and the boot from the SD card (README, Board bring-up, steps 4 to 8).\n")

    text = "\n".join(md)
    mdp = OUT / "simulation_report.md"
    mdp.write_text(text)
    odt = OUT / "simulation_report.odt"
    subprocess.run(["pandoc", str(mdp), "-o", str(odt), "--resource-path", str(OUT)], check=True)
    print(odt)


if __name__ == "__main__":
    main()
