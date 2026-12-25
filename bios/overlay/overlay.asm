; overlay.asm - everything new in the BIOS, one NASM file. Each section
; says where it goes in F000h (vstart); overlay.pl reads overlay.map and
; lays each section over MR BIOS 1.60 at that address, after checking it
; fits inside a cut range (or, for a patch, the bytes its ;VERIFY line names).
;
;	.i13		2320h	INT 13h for the hard disks (../i13)
;	.idedata		the IDE page's text and lists, right after .i13
;	.page7		071Ah	the IDE setup page
;	.glue		E401h	chip names, card setup and the safety test
;	.hooks		3FA0h	POST and setup hooks
;	.vlb1		73D8h	vlbide: entry points, shared code, chips up to Lion3+
;	.tail1			after .vlb1: SET FEATURES, the boot summary's character out
;	.vlb3			vlbide: the SiS VL-IDE, after .hooks
;	.vlb2		CBEDh	vlbide: OPTi 82C611 to the ATronics 2015PL
;	.idecode		after .vlb2: the IDE page's IDENTIFY, locks and Leave
;	.entry			IDE helpers, after .idedata, then the free space for new code
;	.drvline	451Ah	boot.asm: the boot summary's drive lines
;	.names		0160h	the chip names (vlbglue.asm)
;	.patch_*			MR BIOS's callers (hooks.asm)
; The checksum byte at FFFFh is fixed by overlay.pl.
;
; Build with build.sh.
;
; Copyright (C) 2026 Douglar. Part of the OPTi 495 VLB BIOS.
;
; This program is free software; you can redistribute it and/or modify
; it under the terms of the GNU General Public License as published by
; the Free Software Foundation; either version 2 of the License, or
; (at your option) any later version. It comes WITHOUT ANY WARRANTY;
; see the GNU General Public License (COPYING) for details.

BITS 16
CPU 386

[map sections overlay.map]

I13_ORG			equ	2320h		; a paragraph: I13's table is found from CS
%if I13_ORG & 0Fh
%error "I13_ORG must be on a paragraph"
%endif

; POST codes to port 80h, for a POST card, while MR BIOS's POST 26h runs
; the new code (Hook_Post). The last one shown is where it stopped. In run
; order; where a step is per drive, the low digit is the drive (0 primary
; master, 1 primary slave, 2 secondary master, 3 secondary slave). MR BIOS's
; own codes are 00h-2Fh. Card_Sense and the safety test also run from the
; Storage page, and write theirs then too.
POST_WAIT		equ	0E0h		; waiting for the primary master (spin-up), the drive reset
POST_PROBE		equ	0E1h		; the chip probes (Card_Sense)
POST_SET		equ	0E2h		; the chip to its slowest
POST_SEC		equ	0E5h		; Card_Sense: the primary's status floats, so the secondary's
POST_ID0		equ	0A0h		; + drive: the safety test's IDENTIFY at the slowest, 16-bit
POST_TIMING		equ	0E3h		; the new timing, SET FEATURES to the drives
POST_ID1		equ	0B0h		; + drive: the safety test's IDENTIFY at the new timing
POST_DRIVE		equ	0C0h		; + drive: I13's IDENTIFY
POST_SETUP		equ	0D0h		; + drive: I13 sets it up (block size, 32-bit, CHS)
POST_TABLE		equ	0E4h		; I13's table into shadow RAM, CMOS, INT 13h
POST_DONE		equ	0EFh		; Hook_Post is done: next comes MR BIOS's 27h

; Sections that follow another are packed (align=1): no padding between them.
; The small gaps are filled close to full, so what's free is mostly after
; .entry, where new code goes (README, "The build").
SECTION .i13		vstart=I13_ORG	; in the old Fixed-Disk page's range
SECTION .idedata	follows=.i13 vfollows=.i13 align=1 valign=1
SECTION .page7		vstart=071Ah
SECTION .glue		vstart=0E401h
SECTION .hooks		vstart=3FA0h
SECTION .vlb3		follows=.hooks vfollows=.hooks align=1 valign=1	; vlbide: the SiS VL-IDE, after .hooks
SECTION .vlb1		vstart=73D8h
SECTION .tail1		follows=.vlb1 vfollows=.vlb1 align=1 valign=1	; new code after .vlb1, in the same gap
SECTION .vlb2		vstart=0CBEDh
SECTION .idecode	follows=.vlb2 vfollows=.vlb2 align=1 valign=1	; after .vlb2, in the same gap
SECTION .entry		follows=.idedata vfollows=.idedata align=1 valign=1	; the free space for new code
SECTION .drvline	vstart=451Ah	; boot summary drive lines, in the old floppy/fixed-disk text
SECTION .names		vstart=0160h	; chip names, in the spare zeros

%include "../i13/i13.asm"
%include "idepage.asm"
%include "boot.asm"
%include "vlbglue.asm"
%include "hooks.asm"

; Chips vlbide leaves out of this BIOS (2026-12-11, for room): the VIA
; VT82C496G, the Opus VIC-X and the SiS 85C407. The chip ids that follow
; each one move down (vlbglue.asm's ID_ and CARD_LAST, the names, the
; locks in idepage.asm).
%define VLB_NO_VIA496
%define VLB_NO_VIC
%define VLB_NO_SIS407
%include "gen/vlbide.asm"			; selects CPU 8086 in the original: back to 386
CPU 386
