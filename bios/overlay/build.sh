#!/bin/bash
# build.sh - builds the new BIOS image: assembles the overlay, then lays it
# over MR BIOS 1.60 and fixes the checksum.
#   bash overlay/build.sh            (from bios/, or anywhere)
# Output: overlay/OPTI4BH-VLB.BIN (64 KB), overlay/overlay.lst
#
# Copyright (C) 2026 Douglar. Part of the OPTi 495 VLB BIOS.
#
# This program is free software; you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation; either version 2 of the License, or
# (at your option) any later version. It comes WITHOUT ANY WARRANTY;
# see the GNU General Public License (COPYING) for details.
set -e
cd "$(dirname "$0")"
nasm="${NASM:-/c/Program Files/NASM/nasm.exe}"
orig=../../sources/mrbios-opti4bh-1.60/origional/opti4bh.BIN
vlbide=../../vlbasm/vlbide.asm

# vlbide in three sections: the splits are between chips, before the
# Holtek (.vlb2), the SiS VL-IDE (.vlb3, after .hooks) and the OPTi (.vlb2
# again).
# 386 code (the BIOS only runs on a 386 or later), so jumps reach across.
mkdir -p gen
perl -e '
  local $/; my $t = <STDIN>; $t =~ s/\r\n/\n/g;
  my $n;
  $n = ($t =~ s/^(\s+)cpu\s+8086\n/${1}cpu     386\nSECTION .vlb1\n/m);
  die "vlbide: no cpu 8086 line\n" unless $n == 1;
  $n = ($t =~ s/^(; =+\n; Holtek HT-6560A)/SECTION .vlb2\n\n$1/m);
  die "vlbide: no Holtek block\n" unless $n == 1;
  $n = ($t =~ s/^(; =+\n; SiS VL-IDE:)/SECTION .vlb3\n\n$1/m);
  die "vlbide: no SiS VL-IDE block\n" unless $n == 1;
  $n = ($t =~ s/^(; =+\n; OPTi 82C611)/SECTION .vlb2\n\n$1/m);
  die "vlbide: no OPTi block\n" unless $n == 1;
  print $t;' < "$vlbide" > gen/vlbide.asm

out=OPTI4BH-VLB.BIN
def=(${DEFS:-})			# e.g. DEFS="-DI13_DEBUG -DPAGE_DEBUG"
"$nasm" -f bin -Ox "${def[@]}" -I../page/ -o overlay.bin -l overlay.lst overlay.asm
perl overlay.pl "$orig" overlay.bin overlay.map ../page/hooks.asm "$out"
