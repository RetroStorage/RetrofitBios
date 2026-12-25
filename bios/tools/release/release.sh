#!/bin/bash
# release.sh - builds the image and deploy/VLBPATCH.COM, the DOS program
# that makes it from the user's own MR BIOS 1.60. VLBPATCH.COM carries only
# the bytes this project changes.
#   bash bios/tools/release/release.sh
#
# Copyright (C) 2026 Douglar. Part of the OPTi 495 VLB BIOS.
#
# This program is free software; you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation; either version 2 of the License, or
# (at your option) any later version. It comes WITHOUT ANY WARRANTY;
# see the GNU General Public License (COPYING) for details.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
bios="$here/../.."
nasm="${NASM:-/c/Program Files/NASM/nasm.exe}"
orig="$bios/../sources/mrbios-opti4bh-1.60/origional/opti4bh.BIN"
new="$bios/overlay/OPTI4BH-VLB.BIN"
deploy="$bios/../deploy"
gen="$here/gen"

bash "$bios/overlay/build.sh" | tail -1
mkdir -p "$gen" "$deploy"
perl "$here/mkpatch.pl" "$orig" "$new" "$gen/patch.dat"
(cd "$gen" && "$nasm" -f bin -o VLBPATCH.COM "$here/vlbpatch.asm")
perl "$here/mkpatch.pl" --apply "$orig" "$gen/patch.dat" "$gen/check.bin" > /dev/null
cmp "$gen/check.bin" "$new"
rm "$gen/check.bin"
cp "$gen/VLBPATCH.COM" "$deploy/"
ls -l "$deploy/VLBPATCH.COM"
