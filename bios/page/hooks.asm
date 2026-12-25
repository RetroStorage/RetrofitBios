; hooks.asm - where MR BIOS 1.60 called its own disk code, which is cut:
; the new routines it calls instead, and the patches to its callers.
;
; Every patch is its own section, at the address it replaces (vstart).
; The ";VERIFY addr bytes" line before each one is what MR BIOS has there
; now: the overlay build checks it before it writes the patch.
;
; What each old routine was, and what takes its place:
;	741Eh	drive status from CMOS 12h (types), sets [75h] and [10Ah]
;			-> Hook_DriveStatus: no BIOS drive types, nothing to report
;	73D7h	controller check at POST code 1Fh -> skipped
;	78EAh	82C611 detection (POST 16h) -> skipped: vlbide does it in Hook_Post
;	74D5h	INT 13h vector and drive init (POST 26h) -> Hook_Post
;	79AAh	82C611 timing (POST 26h) -> skipped, done in Hook_Post
;	749Fh	INT 41h/46h tables (POST 28h) -> skipped
;	6653h	clamps and copies the old user types in CMOS 1Eh-2Dh (now the
;			new drive table) -> Hook_CmosDefaults instead
;	672Bh	treats CMOS 3Dh bits 0-3 as the old drives' modes, clearing them
;			when CMOS 12h has no type: they're the PIO setting now -> skipped
;			(12h holds only I13's F0h for Windows 95, or 0)
;	6821h	setup's top line -> the VLB Edition's own; the ID string at
;			FFA2h stays as it is
;	76B3h	copies the old user types to 40:ACh -> skipped (6653h, A09Fh)
;	748Ah	a drive's type, for the Summary page and a CMOS check
;			-> Hook_NoDriveType (AL = 0: none)
;	76F9h	a type's parameters; only reached when 748Ah found one
;			-> Hook_NoDriveType, for safety
;	7A53h, 7A56h	82C611 re-timing when the CPU clock changes -> skipped
;	9C98h	early POST sets INT 13h to the cut hard-disk handler (CC68h)
;			-> the floppy handler (EC59h), until I13 takes over
;	026Ah	menu slot 5, the Floppy page -> Hook_HiddenPage
;	026Ch	menu slot 6, the Fixed-Disk page -> Hook_HiddenPage
;	615Fh	Summary page, Floppy 2 and 3 rows -> Summ_IdeLines (3 rows)
;	5DE1h, 5DE6h	Summary page: Fixed 80, 81 rows, one down
;	5DEBh-5DFAh	Summary page: Keyboard, NumLock, Typematic one down (blank row above Keyboard)
;	6764h	CMOS 3Dh's default after a bad checksum: Memory Priming Full Test
;			-> Quick Scan
;	A306h	POST 2Ah's screen clear (a mode set) -> Boot_Summary: the same
;			clear, then the controller and drives
;	BF7Bh	INT 19h, all boot devices failed: chose "No Boot Device Configured"
;			from CMOS 10h | 12h -> 10h and I13's drive count (12h may hold
;			the F0h for Windows 95 even with no drive now)
;
; Copyright (C) 2026 Douglar. Part of the OPTi 495 VLB BIOS.
;
; This program is free software; you can redistribute it and/or modify
; it under the terms of the GNU General Public License as published by
; the Free Software Foundation; either version 2 of the License, or
; (at your option) any later version. It comes WITHOUT ANY WARRANTY;
; see the GNU General Public License (COPYING) for details.

FLOPPY_INT13	equ	0EC59h		; MR BIOS's floppy INT 13h (also INT 40h)
MR_SETUP		equ	0280h		; setup, as POST 22h runs it; it returns, and leaves L1 off
MR_CmosSave		equ	0EA16h		; CMOS 0Eh-3Fh from the copy, with both checksums (setup's F10)
MR_CacheSet		equ	0A950h		; the caches from the CMOS copy, as POST 25h sets them: L1 on with 1Ch bit 6

; CMOS copy (DS = 40h), as in idepage.asm
HK_CMOS			equ	12Ch

; From Hook_Post to Boot_Summary, in POST only: the BDA's intra-application
; area, which no program has yet (Boot_Summary clears it)
BS_LEVEL		equ	0F0h		; VLB_SetPio's BL
BS_FLAGS		equ	0F1h		; bit 0 32-bit
BS_MSG			equ	0F2h		; 0 or BS_Failed (not found: Hook_Post runs setup)
BS_CACHE		equ	0F4h		; MR BIOS's 40:12Ah, the cache size in KB: POST 29h zeroes it
BS_CHIP			equ	0F6h		; Card_Sense: the chip found, id + 1; 0 none (setup reads it too)
BS_INFO			equ	0F7h		; and its info (vlbide's AH)
BS_SET			equ	0F8h		; dword: VlbGlue_SetAndTestInAX's EBX, both channels' level and flags

SECTION .hooks

;--------------------------------------------------------------------
; Hook_DriveStatus (for 741Eh)
;	MR BIOS's drive types are gone. Nothing to report: AL = 0 (no drive,
;	no mismatch). [10Ah] bit 0 set: MR BIOS's POST check (64ABh) keeps CMOS
;	12h as it is; clear: it clears it (64D5h). Kept only when it is F0h,
;	as I13_Post sets it for Windows 95: anything else (a cleared CMOS
;	leaves FFh) is cleared, as before.
;	DS = 40h
;--------------------------------------------------------------------
Hook_DriveStatus:
	cmp		BYTE [HK_CMOS+12h], 0F0h
	sete	BYTE [10Ah]
	; Fall to Hook_NoDriveType

;--------------------------------------------------------------------
; Hook_NoDriveType (for 748Ah and 76F9h): AL = 0, no type
;--------------------------------------------------------------------
Hook_NoDriveType:
	xor		ax, ax
	ret

;--------------------------------------------------------------------
; Hook_CmosDefaults (at 6653h, in the CMOS check MR BIOS runs at POST)
;	MR BIOS has no table of defaults: each field gets its default in code
;	when [15h] says a CMOS checksum failed (10h: the 10h-2Dh sum, 20h:
;	the 5-bit sum in 3Fh). The new fields' default is all zero, Auto,
;	except the card: ISA compatible.
;	DS = 40h
;--------------------------------------------------------------------
Hook_CmosDefaults:
	test	BYTE [15h], 30h
	jz		.Return
	push	cx
	push	di
	push	es
	push	ds
	pop		es
	mov		di, HK_CMOS+1Eh
	mov		cx, 4*4
	xor		al, al
	rep stosb							; the drive table: Auto
	mov		BYTE [HK_CMOS+3Eh], CARD_NONE	; ISA compatible, 16-bit, prefetch on
	and		BYTE [HK_CMOS+3Dh], 0F8h	; PIO Auto
	pop		es
	pop		di
	pop		cx
.Return:
	ret

;--------------------------------------------------------------------
; The VLB Edition's name in setup's top line. MR BIOS lays the line out
; with 8C5Dh into an 82-byte buffer on the stack: a byte 01h-0Fh is that
; many spaces, 00h n is word n of its dictionary. It must come out at 80
; columns at most, or the buffer overflows (tested: setup resets).
; 46 + 15 + 3 + 16 = 80.
;--------------------------------------------------------------------
Hook_SetupTitle:
	PSTR	{" Copyright (c) 1994 Microid Research Inc., USA", 15, 3, "VLB Edition 1.0 "}

;--------------------------------------------------------------------
; Menu slots 5 and 6 (the Floppy and Fixed-Disk pages): a page whose show
; function says no
;--------------------------------------------------------------------
Hook_HiddenPage:
	dw	Hook_NoDriveType				; +0: show: AL = 0, left out of the menu
	dw	IdePage_Title					; the rest is never used
	dw	0
	dw	Hook_NoDriveType, Hook_NoDriveType, Hook_NoDriveType

;--------------------------------------------------------------------
; Hook_Post (for 74D5h, at POST code 26h)
;	Points INT 13h at the floppy handler, sets the VLB card up (with the
;	safety test), then calls I13_Post, which detects the drives (from the
;	setup's drive settings) and hooks INT 13h in front of the floppy handler.
;	Controller Disabled, or none found: none of that; INT 13h stays the
;	floppy handler's. VLB Autodetect finding a different chip than last
;	time: says so and runs setup, as MR BIOS does when its own settings
;	don't match the hardware. Leaving setup reboots (it sets the
;	warm-boot flag, 40:72h = 1234h).
;	DS = 40h
;	Corrupts registers:
;		Nothing
;--------------------------------------------------------------------
SECTION .drvline					; .hooks is full
Hook_Post:
	pushad
	push	es
	push	BYTE 0
	pop		es
	cli
	mov		WORD [es:13h*4], FLOPPY_INT13
	mov		[es:13h*4+2], cs
	sti
	mov		BYTE [75h], 0				; I13_Post counts its drives in from 0
	mov		ax, [12Ah]					; the cache size, for the boot summary
	mov		[BS_CACHE], ax

	; The card. On a failed test it's at its slowest: then no 32-bit either,
	; nor on the ADD2. I13 gets what was set, to set it again after each
	; drive reset; Boot_Summary gets the level and how it went.
	; VLB Autodetect (0-16): the chip found is kept in the card bits; a
	; different chip than last time runs setup (with the new one in), a
	; first one is saved; none found where a chip was: legacy this boot.
	; No controller at all (no chip, the status ports float): CMOS 3Eh
	; bit 7 (the Storage page locks the IDE rows) and no drives.
.Card:
	mov		al, POST_WAIT
	out		80h, al
	xor		eax, eax					; BS_LEVEL, BS_FLAGS, BS_MSG: 0
	mov		[BS_LEVEL], eax
	and		BYTE [HK_CMOS+3Eh], 7Fh
	mov		al, [HK_CMOS+3Eh]
	and		al, 1Fh
	cmp		al, CARD_OFF
	je		.Done
	call	VlbGlue_PostWait			; a drive spinning up: until it's ready
	mov		ah, al						; AH = the card as stored
	call	Card_Sense					; AL = the card to set up
	jnc		.Seen
	or		BYTE [HK_CMOS+3Eh], 80h
	mov		WORD [BS_MSG], BS_NoneFound
	jmp		.Done
.Seen:
	cmp		ah, CARD_AUTO
	ja		.Test						; Legacy
	cmp		al, ah
	je		.Test
	test	al, al
	jz		.Lost
	and		BYTE [HK_CMOS+3Eh], ~1Fh	; the chip found, into the card bits
	or		[HK_CMOS+3Eh], al
	test	ah, ah
	jz		.First
	call	Hook_Changed				; setup, with the new chip in
	jmp		.Card
.First:
	call	MR_CmosSave					; checksums, CMOS 0Eh-3Fh from the copy
	jmp		.Test
.Lost:
	mov		WORD [BS_MSG], BS_NotFound
	mov		al, CARD_NONE				; this boot only
.Test:
	mov		ah, [HK_CMOS+3Eh]			; 32-bit, prefetch
	and		ah, 60h
	or		al, ah
	push	ax
	mov		al, POST_SET
	out		80h, al
	pop		ax
	mov		ah, [HK_CMOS+3Dh]
	call	VlbGlue_SetAndTestInAX		; AX chip, DX port, BX level and flags,
										; CL the card byte as set
	jnc		.Passed
	mov		WORD [BS_MSG], BS_Failed
.Passed:
	shr		cl, 5						; bit 5: 32-bit, clear if the test turned
	and		cl, 1						; it off
	mov		[BS_SET], ebx
	mov		[BS_FLAGS], cl
	call	I13_Post					; the drives, from the CMOS copy
.Done:
	mov		al, POST_DONE				; also when Disabled or no controller
	out		80h, al
	pop		es
	popad
	ret

SECTION .hooks

; A different VLB chip than last time: a line on the POST screen, a key, setup.
; DS = 40h. Leaving setup sets 40:16h bit 6 (0436h: keys are POST's and
; setup's, so INT 09h ignores Ctrl-Alt-Del and Ctrl-Alt-Esc). MR BIOS runs
; setup at POST 22h and clears the bit at POST 25h (A209h); this runs after
; that, so it clears the bit itself. Setup's entry (0290h) times the CPU
; (AD6Eh), and that leaves the L1 cache off (AE5Dh: call B2D2h). After POST
; 22h's setup, POST 25h turns it on again (A1D5h: call A950h); that has run
; already when this runs, so A950h is called again here, or the boot runs
; with L1 off.
Hook_Changed:
	pushad
	push	ds
	push	es
	mov		si, Hook_ChangedStr
	call	MR_PrintTTY
	mov		ah, 10h
	int		16h
	call	MR_SETUP
	pop		es
	pop		ds
	call	MR_CacheSet				; DS = 40h: the caches again, as POST 25h sets them
	and		BYTE [16h], 0BFh			; the reset hotkeys back on
	popad
	ret
Hook_ChangedStr:	PSTR	{13, 10, "IDE controller changed. Press a key for setup", 13, 10}

;--------------------------------------------------------------------
; The patches
;--------------------------------------------------------------------
%macro PATCH 1
SECTION .patch_%1 vstart=%1
%endmacro

;VERIFY 026A 8232
PATCH 026Ah
	dw	Hook_HiddenPage					; menu slot 5, the Floppy page: A: and B: are on Storage

;VERIFY 026C 1C23
PATCH 026Ch
	dw	Hook_HiddenPage					; menu slot 6

;VERIFY 0411 E80A70
PATCH 0411h
	call	Hook_DriveStatus			; setup entry

;VERIFY 615F BED65DB002E82C01BEDB5DB003E82401
PATCH 615Fh
	call	Summ_IdeLines				; Summary page: Floppy 2, 3 rows
	jmp		SHORT 616Fh

;VERIFY 5DE1 0D
PATCH 5DE1h
	db	0Eh							; Summary: Fixed 80 a row down, for Summ_IdeLines

;VERIFY 5DE6 0E
PATCH 5DE6h
	db	0Fh							; Fixed 81, into the empty row above Keyboard

;VERIFY 5DEB 10
PATCH 5DEBh
	db	11h							; Keyboard a row down: the empty row goes above it
;VERIFY 5DF0 11
PATCH 5DF0h
	db	12h							; NumLock
;VERIFY 5DF5 12
PATCH 5DF5h
	db	13h							; Typematic (rate)
;VERIFY 5DFA 12
PATCH 5DFAh
	db	13h							; Typematic (the other record, same row)

;VERIFY 6242 E8451284C0B9CC43
PATCH 6242h
	call	Summ_FixedType				; Summary page: CX = Auto, User or None, ZF set
	times 5 nop						; (was: call 748Ah, test al,al, mov cx,43CCh)

;VERIFY 544E E8A822
PATCH 544Eh
	call	Hook_NoDriveType			; type parameters, unreachable now

;VERIFY 6519 E8020F
PATCH 6519h
	call	Hook_DriveStatus			; CMOS check

;VERIFY 6653 BE1E00E80800
PATCH 6653h
	call	Hook_CmosDefaults			; old user types: no clamping, no copy
	jmp		SHORT 6699h

;VERIFY 672B 7515
PATCH 672Bh
	jmp		SHORT 6753h					; CMOS 3Dh bits 0-3 are the PIO setting now

;VERIFY 6821 A2FF
PATCH 6821h
	dw	Hook_SetupTitle					; setup's top line

;VERIFY 66AF E8D80D
PATCH 66AFh
	call	Hook_NoDriveType

;VERIFY 66BB E83B10
PATCH 66BBh
	call	Hook_NoDriveType			; unreachable now

;VERIFY 6764 0C00
PATCH 6764h							; CMOS 3Dh's default, when the 5-bit sum is bad:
	or		al, 10h					; Memory Priming Quick Scan (bits 4-5: 00 Full
									; Test, 10h Quick Scan, 20h Skip Test), PIO Auto

;VERIFY 6774 E8DC127303
PATCH 6774h
	jmp		SHORT 677Ch					; 7A53h returned CF clear: always taken

;VERIFY 6779 E8DA12
PATCH 6779h							; the same 82C611 re-timing, reached from 6772h
	times 3 nop							; when the 5-bit sum is bad: 7A56h is now inside
									; Ide_WaitNotBusy (a cleared CMOS rebooted forever)

;VERIFY 67C0 E89312
PATCH 67C0h
	times 3 nop							; 82C611 re-timing

;VERIFY 73D0 E80400
PATCH 73D0h
	times 3 nop							; controller check (POST 1Fh); STI, JMP AB17h stay

;VERIFY 9C9D 68CC
PATCH 9C9Dh
	dw	FLOPPY_INT13					; INT 13h, early POST

;VERIFY 9E82 E865DA
PATCH 9E82h
	times 3 nop							; 82C611 detection

;VERIFY 9F97 E884D4
PATCH 9F97h
	call	Hook_DriveStatus			; POST 1Fh

;VERIFY A09F E811D6
PATCH 0A09Fh
	times 3 nop							; old user types to 40:ACh

;VERIFY A197 E805D3
PATCH 0A197h
	times 3 nop							; INT 41h/46h tables

;VERIFY BF7B B012E85A2B0AC4FBC0E804
PATCH 0BF7Bh						; INT 19h, every device failed: which message.
	shr		ah, 4					; MR BIOS tested CMOS 10h | 12h (drive A:'s and
	or		ah, [ss:475h]			; C:'s types); now floppy A: (10h)
	sti								; or I13's drive count (SS = 0 here)
	times 2 nop

;VERIFY FFF5 30312F32362F3934
PATCH 0FFF5h						; the BIOS date (was 01/26/94), which the
	db	"12/04/26"					; Summary page and programs read: the VLB Edition's

;VERIFY A306 A04900B400CD10
PATCH 0A306h						; POST 2Ah: the screen cleared for the boot
	call	Boot_Summary				; then the controller and drives on it
	times 4 nop

;VERIFY A27C E856D2E828D7
PATCH 0A27Ch
	call	Hook_Post
	times 3 nop							; 82C611 timing

%ifdef RESET_DEBUG
;--------------------------------------------------------------------
; Ctrl-Alt-Esc diagnostics (DEFS=-DRESET_DEBUG). POST 22h's call of setup
; goes through Diag_Setup, which notes it at 40:FCh ('S') with 40:10Fh
; then at 40:FDh (40:F8h-FBh is BS_SET). RESETDBG.COM (tools\resetdbg.asm)
; shows them from DOS, with 40:72h and port 8Ch, and clears them. The
; boot-summary line it replaces no longer fits.
;--------------------------------------------------------------------
;VERIFY A159 E82461
PATCH 0A159h
	call	Diag_Setup

SECTION .glue						; the only gap left that holds it
Diag_Setup:
	mov		BYTE [0FCh], 'S'
	mov		al, [10Fh]
	mov		[0FDh], al
	jmp		MR_SETUP
%endif
