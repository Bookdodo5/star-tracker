#!/usr/bin/env bash
# Board-free run of the xsct, bootgen and xsdb steps with the real tools. The repository's scripts run unchanged from a
# copy of the fpga folder layout in build/sim_tools/root, so build/ itself is left alone:
#   1. XSA and bitstream: build/star_tracker.{xsa,bit} from `make bit` if they exist; otherwise a hardware-only XSA
#      exported from the project of `make project`, and a STAND-IN bitstream (the PetaLinux image's system.bit) that
#      only lets bootgen and program.tcl run
#   2. PS configuration of that XSA: FCLK_CLK0, and the README's comparison with an XSA known to work on this board
#   3. xsct  boot/make_fsbl.tcl  -> build/fsbl.elf
#   4. bootgen  boot/make_boot.sh with the PetaLinux images -> build/BOOT.BIN, partitions read back
#   5. xsdb  vivado/program.tcl bare and linux, vivado/regs.tcl st_check / st_run, against xsdb_board.tcl
#      (fed with the packet and pixel clock of the Vivado simulation, if it ran)
# Machine paths can be changed with XILINX (their common folder), XSCT_DIR, EMBEDDEDSW, IMAGES, REF_XSA. Ends with ALL PASSED.
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
fpga=$(dirname "$here")
mnt=${XILINX:-/mnt/14ef0590-5b60-4f6a-ab10-4291baf2f607}       # holds petalinux/ and Vivado/
XSCT_DIR=${XSCT_DIR:-$mnt/petalinux/tools/2023.2/tools/xsct/bin}
IMAGES=${IMAGES:-$mnt/petalinux/proj/ink_room/images/linux}
REF_XSA=${REF_XSA:-$mnt/petalinux/hw/ax7010_camera.xsa}
EMBEDDEDSW=${EMBEDDEDSW:-$mnt/Vivado/2023.2/data/embeddedsw}
out=$fpga/build/sim_tools
root=$out/root
xsim=$fpga/build/sim_vivado
pass=0; fail=0
ok()  { echo "PASS: $*"; pass=$((pass + 1)); }
bad() { echo "FAIL: $*"; fail=$((fail + 1)); }
step() { echo; echo "==== $*"; }

rm -rf "$out"; mkdir -p "$root/boot" "$root/vivado" "$root/build"
cp "$fpga"/boot/make_fsbl.tcl "$fpga"/boot/make_boot.sh "$root/boot/"
cp "$fpga"/vivado/program.tcl "$fpga"/vivado/regs.tcl "$root/vivado/"

# ---------------------------------------------------------------- tools
step "tools"
for t in vivado xsdb bootgen; do command -v $t >/dev/null && echo "$t: $(command -v $t)" || bad "$t not in PATH"; done
if p=$(command -v xsct); then
    if ldd "$p" 2>/dev/null | grep -q libXrandr; then
        echo "NOTE: xsct in PATH is $p, the X11 colour-temperature tool, not Xilinx xsct: \`make fsbl\` would run it."
    fi
fi
[ -x "$XSCT_DIR/xsct" ] && echo "Xilinx xsct: $XSCT_DIR/xsct" || bad "Xilinx xsct not found in $XSCT_DIR"

# ---------------------------------------------------------------- 1. XSA and bitstream
step "1. XSA and bitstream"
if [ -f "$fpga/build/star_tracker.xsa" ] && [ -f "$fpga/build/star_tracker.bit" ]; then
    cp "$fpga/build/star_tracker.xsa" "$fpga/build/star_tracker.bit" "$root/build/"
    kind="from make bit"
else
    [ -f "$fpga/build/vivado/star_tracker.xpr" ] || { bad "no build/vivado/star_tracker.xpr: run make project"; exit 1; }
    cat > "$out/export_xsa.tcl" <<EOF
open_project $fpga/build/vivado/star_tracker.xpr
write_hw_platform -fixed -force -file $root/build/star_tracker.xsa
EOF
    (cd "$out" && vivado -mode batch -nojournal -log "$out/export_xsa.log" -source "$out/export_xsa.tcl" > /dev/null) \
        || bad "write_hw_platform failed, see $out/export_xsa.log"
    cp "$IMAGES/system.bit" "$root/build/star_tracker.bit"
    kind="hardware-only XSA (no make bit yet); bitstream is a STAND-IN: $IMAGES/system.bit"
fi
echo "using: $kind"
[ -f "$root/build/star_tracker.xsa" ] && ok "XSA $(stat -c %s "$root/build/star_tracker.xsa") bytes" || bad "no XSA"

# ---------------------------------------------------------------- 2. PS configuration
step "2. PS configuration of the XSA"
unzip -o -q "$root/build/star_tracker.xsa" ps7_init.tcl -d "$out/new" && unzip -o -q "$REF_XSA" ps7_init.tcl -d "$out/ref"
python3 -I - "$out/new/ps7_init.tcl" "$out/ref/ps7_init.tcl" <<'EOF' && ok "PS configuration" || bad "PS configuration"
import re, sys
def load(path):                         # silicon 3.0 section: address -> list of (mask, value), in order
    regs, on = {}, False
    for line in open(path):
        if line.startswith("proc "): on = line.split()[1].endswith("_3_0")
        m = re.match(r"\s*mask_write (0X[0-9A-F]+) (0x[0-9A-F]+) (0x[0-9A-F]+)", line)
        if on and m: regs.setdefault(int(m[1], 16), []).append((int(m[2], 16), int(m[3], 16)))
    return regs
def final(regs, a):
    v = 0
    for mask, val in regs.get(a, []): v = (v & ~mask) | (val & mask)
    return v
new, ref = load(sys.argv[1]), load(sys.argv[2])
def fclk(r):
    c = final(r, 0xF8000170); pll = {0: 0xF8000108, 1: 0xF8000108, 2: 0xF8000100, 3: 0xF8000104}[c >> 4 & 3]
    return 33.333333 * (final(r, pll) >> 12 & 0x7F) / ((c >> 8 & 0x3F) * (c >> 20 & 0x3F))
print(f"FCLK_CLK0: this XSA {fclk(new):.3f} MHz, ax7010_camera {fclk(ref):.3f} MHz")
groups = {"clocks 0xF80001xx": lambda a: 0xF8000100 <= a <= 0xF80001FF,
          "MIO 0xF8000700-07FF": lambda a: 0xF8000700 <= a <= 0xF80007FF,
          "DDR 0xF8006xxx, DDRIOB 0xF8000Bxx": lambda a: 0xF8006000 <= a <= 0xF8006FFF or 0xF8000B00 <= a <= 0xF8000BFF}
diff = sorted(a for a in set(new) | set(ref) if new.get(a) != ref.get(a))
ok = abs(fclk(new) - 100) < 0.5
for name, f in groups.items():
    d = [a for a in diff if f(a)]
    print(f"  {name}: {len(d)} registers differ" + (": " + " ".join(f"{a:08X}" for a in d) if d else ""))
    if d and not name.startswith("clocks"): ok = False
other = [a for a in diff if not any(f(a) for f in groups.values())]
print(f"  other: {len(other)} registers differ" + (": " + " ".join(f"{a:08X}" for a in other) if other else ""))
print("README: only clock (0xF80001xx) lines may differ; DDR and MIO lines must not")
sys.exit(0 if ok else 1)
EOF

# ---------------------------------------------------------------- 3. FSBL
step "3. xsct boot/make_fsbl.tcl"
# The PetaLinux copy of xsct has no zynq_fsbl application sources; Vivado's install has them. The wrapper only adds
# that repository and then sources the repository's make_fsbl.tcl unchanged.
printf 'hsi::set_repo_path %s\nsource %s\n' "$EMBEDDEDSW" "$root/boot/make_fsbl.tcl" > "$out/fsbl_wrapper.tcl"
if PATH="$XSCT_DIR:$XSCT_DIR/../gnu/aarch32/lin/gcc-arm-none-eabi/bin:$PATH" xsct "$out/fsbl_wrapper.tcl" > "$out/fsbl.log" 2>&1 && [ -f "$root/build/fsbl.elf" ]; then
    echo "$(file -b "$root/build/fsbl.elf" | cut -d, -f1-2), $(stat -c %s "$root/build/fsbl.elf") bytes"
    file -b "$root/build/fsbl.elf" | grep -q "ARM" && ok "fsbl.elf built" || bad "fsbl.elf is not an ARM executable"
    # the FSBL carries its own copy of ps7_init: it must set the same FCLK_CLK0 divisors as the XSA
    if grep -q "0xF8000170" "$root/build/fsbl/ps7_init.c" 2>/dev/null; then
        echo "FSBL ps7_init.c FPGA0_CLK_CTRL: $(grep -A1 -m1 'FPGA0_CLK_CTRL' "$root/build/fsbl/ps7_init.c" | tail -1 | tr -s ' ')"
        grep -q "EMIT_MASKWRITE(0XF8000170, 0x03F03F30U ,$(grep -m1 'mask_write 0XF8000170' "$out/new/ps7_init.tcl" | awk '{print $4}')U)" \
            "$root/build/fsbl/ps7_init.c" && ok "FSBL FCLK_CLK0 setting matches the XSA" || bad "FSBL FCLK_CLK0 setting differs from the XSA"
    fi
else
    bad "make_fsbl.tcl, see $out/fsbl.log"; grep -v "Common 17-673" "$out/fsbl.log" | grep -m4 -E "ERROR|No such"
    # bootgen still gets a run: the PetaLinux image's FSBL stands in. It was built for ax7010_camera (FCLK_CLK0 = 50 MHz),
    # so a BOOT.BIN made with it is for this check only.
    cp "$IMAGES/zynq_fsbl.elf" "$root/build/fsbl.elf" && echo "STAND-IN for the next step: $IMAGES/zynq_fsbl.elf"
fi

# ---------------------------------------------------------------- 4. BOOT.BIN
step "4. bootgen boot/make_boot.sh"
if bash "$root/boot/make_boot.sh" "$IMAGES" > "$out/boot.log" 2>&1 && [ -f "$root/build/BOOT.BIN" ]; then
    cat "$root/build/boot.bif"
    bootgen -arch zynq -read "$root/build/BOOT.BIN" > "$out/boot_read.log" 2>&1
    bootgen -arch zynq -read "$IMAGES/BOOT.BIN" > "$out/boot_read_ref.log" 2>&1
    n=$(grep -c "PARTITION HEADER TABLE (" "$out/boot_read.log"); r=$(grep -c "PARTITION HEADER TABLE (" "$out/boot_read_ref.log")
    echo "BOOT.BIN $(stat -c %s "$root/build/BOOT.BIN") bytes, $n partitions (the image's own BOOT.BIN: $r)"
    [ "$n" = 4 ] && [ "$n" = "$r" ] && ok "BOOT.BIN with FSBL, bitstream, U-Boot, device tree" || bad "BOOT.BIN partitions: $n, see $out/boot_read.log"
else
    bad "make_boot.sh, see $out/boot.log"; tail -20 "$out/boot.log"
fi

# ---------------------------------------------------------------- 5. xsdb
step "5. xsdb vivado/program.tcl and vivado/regs.tcl against the board model"
for mode in bare linux; do
    xsdb "$here/xsdb_board.tcl" "$root" program $mode 2>&1 | tee "$out/xsdb_program_$mode.log" | grep -v "^ps7_init\|^$" | tail -8
    [ "${PIPESTATUS[0]}" = 0 ] && ok "program.tcl $mode" || bad "program.tcl $mode"
done
packet=$xsim/packet_0.txt
pix=$(grep -o "pixel clock [0-9]* kHz" "$xsim/xsim_simulate.log" 2>/dev/null | head -1 | awk '{print $3}')
if [ ! -f "$packet" ]; then     # no Vivado simulation yet: an empty packet
    packet=$out/packet_none.txt; { echo a57a0001; for i in $(seq 63); do echo 00000000; done; } > "$packet"
fi
xsdb "$here/xsdb_board.tcl" "$root" regs "$packet" "${pix:-26664}" 2>&1 | tee "$out/xsdb_regs.log" | tail -12
[ "${PIPESTATUS[0]}" = 0 ] && ok "regs.tcl st_check / st_run" || bad "regs.tcl"

echo
echo "tools simulation: $pass passed, $fail failed ($kind)"
echo "$pass $fail $kind" > "$out/tools_result.txt"
[ $fail = 0 ] && echo "ALL PASSED"
exit $((fail != 0))
