#!/usr/bin/env bash
# build/BOOT.BIN = this project's FSBL + bitstream + the U-Boot and device tree of an existing PetaLinux build.
#   boot/make_boot.sh PETALINUX_PROJECT/images/linux
set -euo pipefail
cd "$(dirname "$0")/.."
images=${1:?usage: boot/make_boot.sh PETALINUX_PROJECT/images/linux}
for f in build/fsbl.elf build/star_tracker.bit "$images/u-boot.elf" "$images/system.dtb"; do
    [ -f "$f" ] || { echo "missing: $f" >&2; exit 1; }
done
images=$(realpath "$images")
cat > build/boot.bif <<BIF
the_ROM_image:
{
    [bootloader] $PWD/build/fsbl.elf
    $PWD/build/star_tracker.bit
    $images/u-boot.elf
    [load=0x00100000] $images/system.dtb
}
BIF
bootgen -arch zynq -image build/boot.bif -o build/BOOT.BIN -w on
ls -l build/BOOT.BIN
