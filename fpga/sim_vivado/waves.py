#!/usr/bin/env python3
"""Draws the timing diagrams of the report from recorded simulation waveforms (nothing is drawn by hand).

   make -C sim wave; make -C experiments vcd; python3 sim_vivado/waves.py      -> docs/fig_*.png
"""
import csv, pathlib, sys
import matplotlib; matplotlib.use("Agg")
import matplotlib.pyplot as plt
sys.path.insert(0, str(pathlib.Path(__file__).parent)); import vcd

B = pathlib.Path(__file__).resolve().parent.parent / "build"; WV, OUT = B / "waves", B.parent / "docs"
INK, MUTE, GRID = "#191919", "#666666", "#e4e4e4"
BLUE, ORANGE, AQUA = "#257de0", "#f47230", "#00b894"          # camera clock, 100 MHz clock, third group
plt.rcParams.update({"font.family": "DejaVu Sans", "font.size": 9, "text.color": INK, "axes.edgecolor": GRID,
                     "xtick.color": MUTE, "ytick.color": INK, "axes.labelcolor": MUTE})

def waves(name, title, rows, t0, t1, unit=1e3, uname="ns", marks=(), spans=(), width=11, rowh=.36, origin=None):
    """rows: (label, colour, changes, kind, format); kind 'bit', 'bus' or None for a heading."""
    origin = t0 if origin is None else origin
    fig, ax = plt.subplots(figsize=(width, rowh * len(rows) + 1.15))
    X = lambda t: (t - origin) / unit
    for a, b, c in spans: ax.axvspan(X(a), X(b), color=c, alpha=.10, lw=0)
    for i, (label, col, ch, kind, fmt) in enumerate(rows):
        y = -i
        if kind is None:
            ax.text(-.005, y + .3, label, transform=ax.get_yaxis_transform(), ha="right", va="center", color=MUTE, fontsize=8, style="italic"); continue
        ax.text(-.005, y + .3, label, transform=ax.get_yaxis_transform(), ha="right", va="center", family="DejaVu Sans Mono", fontsize=8.5)
        seg, v, s = [], vcd.at(ch, t0), t0
        for t, n in ch:
            if t <= t0: continue
            if t >= t1: break
            if n != v: seg.append((s, t, v)); s, v = t, n
        seg.append((s, t1, v))
        if kind == "bit":
            xs, ys = [], []
            for a, b, v in seg: xs += [X(a), X(b)]; ys += [y + .6 * (v or 0)] * 2
            ax.plot(xs, ys, color=col, lw=1.4, solid_joinstyle="miter")
        else:
            sl = (X(t1) - X(t0)) * .0022
            for a, b, v in seg:
                l, r = X(a), X(b); s_ = min(sl, (r - l) / 2)
                ax.fill([l, l + s_, r - s_, r, r - s_, l + s_], [y + .3, y + .62, y + .62, y + .3, y - .02, y - .02], fc=col, alpha=.13, lw=0)
                ax.plot([l, l + s_, r - s_, r, r - s_, l + s_, l], [y + .3, y + .62, y + .62, y + .3, y - .02, y - .02, y + .3], color=col, lw=1)
                txt = "x" if v is None else fmt(v)
                if (r - l) / (X(t1) - X(t0)) * width * .84 * 72 > 5.4 * len(txt) + 3:
                    ax.text((l + r) / 2, y + .29, txt, ha="center", va="center", fontsize=8, family="DejaVu Sans Mono")
    for t, txt, row, side in marks:
        ax.axvline(X(t), color=INK, lw=.9, ls=(0, (3, 2)))
        ax.annotate(txt, (X(t), .95 + row * .55), xytext=(4 if side > 0 else -4, 0), textcoords="offset points", fontsize=8.5, ha="left" if side > 0 else "right", va="bottom")
    top = 1 + (max([m[2] for m in marks], default=-1) + 1) * .6
    ax.set_xlim(X(t0), X(t1)); ax.set_ylim(-len(rows) + .7, top)
    ax.set_yticks([]); ax.grid(axis="x", color=GRID, lw=.6); ax.set_axisbelow(True); ax.set_xlabel(uname)
    for s in ax.spines.values(): s.set_visible(False)
    ax.tick_params(length=0)
    ax.set_title(title, loc="left", fontsize=11, fontweight="bold", pad=8)
    fig.savefig(OUT / f"fig_{name}.png", dpi=170, bbox_inches="tight", facecolor="white"); plt.close(fig)

dec, hx = (lambda v: str(v)), (lambda w: (lambda v: f"{v:0{w}X}"))
def first(ch, val, after=0): return next(t for t, v in ch if t >= after and v == val)

def fifo():
    s = vcd.load(WV / "fifo.vcd"); f = lambda n: s["TOP.st_core." + n][1]; top = lambda n: s["TOP." + n][1]
    h = first(top("cam_href"), 1); gray = lambda v: format(v & 15, "04b")
    wr = f("u_fifo.wgray")[1][0]; rd = f("u_fifo.valid")[1][0]
    waves("fifo", "Camera pixels crossing into the 100 MHz domain (start of a frame)", [
        ("camera clock domain, 26.67 MHz", 0, 0, None, 0),
        ("cam_pclk", BLUE, top("cam_pclk"), "bit", 0), ("cam_href", BLUE, top("cam_href"), "bit", 0),
        ("cam_d", BLUE, f("u_cap.cam_d"), "bus", dec), ("wr", BLUE, f("u_fifo.wr"), "bit", 0),
        ("wdata[7:0]", BLUE, [(t, v & 255) for t, v in f("u_fifo.wdata")], "bus", dec),
        ("wbin", BLUE, f("u_fifo.wbin"), "bus", dec), ("wgray[3:0]", BLUE, f("u_fifo.wgray"), "bus", gray),
        ("pipeline clock domain, 100 MHz", 0, 0, None, 0),
        ("aclk", ORANGE, top("aclk"), "bit", 0), ("wgray_r1[3:0]", ORANGE, f("u_fifo.wgray_r1"), "bus", gray),
        ("wgray_r2[3:0]", ORANGE, f("u_fifo.wgray_r2"), "bus", gray), ("empty", ORANGE, f("u_fifo.empty"), "bit", 0),
        ("rbin", ORANGE, f("u_fifo.rbin"), "bus", dec),
        ("valid", ORANGE, f("u_fifo.valid"), "bit", 0), ("rdata[7:0]", ORANGE, [(t, v & 255) for t, v in f("u_fifo.rdata")], "bus", dec),
    ], h - 40000, h + 330000, marks=[(wr, "pixel 0 written", 0, -1), (rd, f"readable {(rd - wr) / 1000:.0f} ns later", 0, 1)], origin=h)
    return (rd - wr) / 1000, (rd - h) / 1000

def label():
    s = vcd.load(WV / "label.vcd"); f = lambda n: s["TOP.st_core.u_ccl." + n][1]
    st = {0: "IDLE", 1: "P1"}
    import re
    src = (B.parent / "rtl/st_ccl.v").read_text(); st = {int(v): k for k, v in re.findall(r"S_(\w+) = (\d+)", src)}
    t = first(f("in_fg"), 1); a, b = t - 60000, t + 250000
    waves("label", "Labelling block: a run of star pixels joins the memory of sums", [
        ("clk", ORANGE, f("clk"), "bit", 0), ("in_sx", ORANGE, f("in_sx"), "bus", dec), ("in_gray", ORANGE, f("in_gray"), "bus", dec),
        ("in_fg", ORANGE, f("in_fg"), "bit", 0), ("ready", ORANGE, f("ready"), "bit", 0), ("state", ORANGE, f("st"), "bus", lambda v: st.get(v, str(v))),
        ("run_act", ORANGE, f("run_act"), "bit", 0), ("run_l (label)", ORANGE, f("run_l"), "bus", dec),
        ("par_we", ORANGE, f("par_we"), "bit", 0), ("acc_we", ORANGE, f("acc_we"), "bit", 0)], a, b)

def i2c():
    rows = []; T0 = {}
    for lab, fn, p in (("before: 100 kHz, 165 ns rise", "i2c_old100-165", ""), ("same old block at 385 kHz, 900 ns rise", "i2c_old385-900", ""), ("after: 385 kHz, 900 ns rise", "i2c_new385-900", "")):
        s = vcd.load(WV / f"{fn}.vcd"); g = lambda n: s["i2c_tb." + n][1]
        st = first(g("start"), 1); sh = lambda ch: [(t - st, v) for t, v in ch]
        rows += [(lab, 0, 0, None, 0), ("SCL", BLUE, sh(g("scl")), "bit", 0), ("SDA", BLUE, sh(g("sda")), "bit", 0), ("busy", AQUA, sh(g("busy")), "bit", 0)]
    waves("i2c", "One register write on the sensor's I2C bus, then the start of the read back", rows, -5e6, 450e6, unit=1e6, uname="µs after start", origin=0)
    s = vcd.load(WV / "i2c_slow.vcd"); f = lambda n: s["TOP.st_core.u_i2c." + n][1]
    ups = [t for t, v in f("scl_low") if v == 0 and t > f("scl_low")[1][0]]; a = ups[2] - 1.6e6; b = a + 7.6e6
    waves("i2c_bit", "Two I2C bits with slow edges (900 ns rise): time stands still until SCL is really high", [
        ("scl_low (we pull)", BLUE, f("scl_low"), "bit", 0), ("SCL pin", BLUE, f("scl_i"), "bit", 0), ("scl_f (filtered)", ORANGE, f("scl_f"), "bit", 0),
        ("hold", ORANGE, f("hold"), "bit", 0), ("quarter", ORANGE, f("ph"), "bus", dec), ("SDA pin", BLUE, f("sda_i"), "bit", 0), ("bit number", ORANGE, f("bitn"), "bus", dec)],
        a, b, unit=1e6, uname="µs")

def frame():
    import re
    R = list(csv.DictReader(open(WV / "frame.csv"))); R = [{k: int(v) for k, v in r.items()} for r in R]
    ch = lambda f: [(r["us"], f(r)) for r in R]
    src = (B.parent / "rtl/st_embed.v").read_text(); idle = 0
    rows = [("frame valid", BLUE, ch(lambda r: r["fv"]), "bit", 0), ("line valid", BLUE, ch(lambda r: r["lv"]), "bit", 0),
            ("labelling", ORANGE, ch(lambda r: int(r["ccl"] != 0)), "bit", 0), ("star graph", ORANGE, ch(lambda r: int(r["embed"] != 0)), "bit", 0), ("irq", AQUA, ch(lambda r: r["irq"]), "bit", 0)]
    em = next(r["us"] for r in R if r["embed"]); irq = next(r["us"] for r in R if r["irq"])
    end = max(r["us"] for r in R if r["lv"] and r["us"] < em); em -= end; irq -= end          # last pixel = 0
    waves("frame", "After the last line: from the end of the image to the packet", rows, end - 120, end + 640, unit=1, origin=end, uname="µs after the last pixel",
          marks=[(end + em, f"stars ready {em} µs", 0, 1), (end + irq, f"packet ready {irq} µs", 0, 1)])
    fig, ax = plt.subplots(figsize=(11, 2.7))
    for fn, col, lab in (("frame_comb.csv", ORANGE, "hardest comb pattern"), ("frame.csv", BLUE, "stars")):
        r = [(int(x["us"]) / 1000, int(x["fill"])) for x in csv.DictReader(open(WV / fn))]
        ax.plot(*zip(*r), color=col, lw=1, label=f"{lab}, peak {max(v for _, v in r)}")
    ax.set_xlabel("ms, one frame period (sensor clock 26.67 MHz)"); ax.set_ylabel("words in the FIFO"); ax.grid(axis="y", color=GRID, lw=.6); ax.set_axisbelow(True)
    ax.legend(frameon=False, loc="upper right"); ax.set_ylim(0, None); ax.set_xlim(0, 17.26); ax.tick_params(length=0)
    for s in ("top", "right", "left"): ax.spines[s].set_visible(False)
    ax.set_title("FIFO fill over a frame (2048 words available)", loc="left", fontsize=11, fontweight="bold")
    fig.savefig(OUT / "fig_fill.png", dpi=170, bbox_inches="tight", facecolor="white"); plt.close(fig)
    return em, irq

OUT.mkdir(exist_ok=True, parents=True)
print("fifo: write to readable %.0f ns, pin to readable %.0f ns" % fifo()); label(); i2c(); print("frame: stars %d us, packet %d us" % frame())
