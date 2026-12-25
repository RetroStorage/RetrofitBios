; vlbglue.asm - between the IDE setup page (and POST) and vlbide.asm:
; the chip names, and setting the card up with the safety test.
;
; VlbGlue_SetAndTestInAX is what both use: the page when it's left with
; changed card settings, POST before I13 detects the drives. It times
; both channels, each from its own drives: the secondary on the chips
; vlbide times it on (QD6580, CMD 640, UM8672F, 2015PL, SiS VL-IDE, a
; QD6500 strapped to 170h); on the others it's left as it is.
;
;	1. Finds the chip (Auto: VLB_Detect; a chosen one: VLB_Probe, which
;	   fails the test if that chip isn't there) and sets it to its slowest
;	   timing (level 0), both channels.
;	2. Reads IDENTIFY from the four drives, 16-bit, hashing the 512 bytes.
;	   It notes which drives answer and, per channel, the best PIO mode
;	   all its drives can do (words 51, 53, 64) and whether all have
;	   IORDY (word 49).
;	3. Sets the new timing: the PIO setting, or for Auto each channel's
;	   best mode. A channel with no drive stays at level 0.
;	4. Reads IDENTIFY again from the drives that answered, the primary's
;	   32-bit if that's on (I13 checks the secondary's for 32-bit). A
;	   drive that stops answering, or a different hash, fails the test:
;	   the chip goes back to level 0. If that was 32-bit, it reads again
;	   16-bit first: if that passes, the timing stays and 32-bit goes off
;	   (CL says so).
; IDENTIFY only reads, so nothing on the disks is written. Drive interrupts
; are off (nIEN) during the test.
;
; Copyright (C) 2026 Douglar. Part of the OPTi 495 VLB BIOS.
;
; This program is free software; you can redistribute it and/or modify
; it under the terms of the GNU General Public License as published by
; the Free Software Foundation; either version 2 of the License, or
; (at your option) any later version. It comes WITHOUT ANY WARRANTY;
; see the GNU General Public License (COPYING) for details.

; vlbide.asm entry points (assembled in the same overlay):
;	VLB_Detect, VLB_Probe, VLB_SetPio

MR_PrintTTY		equ	8E09h	; CS:SI = Pascal string, out through INT 10h
MR_CpuMhz10		equ	0AECAh	; MR BIOS (DS = 40h): AX = its measured CPU clock
							; (40:226h-229h) / (CL + 1), in tenths of MHz
; vlbide's chip ids, its ChipTable order without the chips overlay.asm
; leaves out (VLB_NO_VIA496, VLB_NO_VIC, VLB_NO_SIS407)
ID_ADD2			equ	4		; vlbide's Dataworld ADD2: 16-bit only
ID_QDI			equ	0		; vlbide's QDI: info = config, bits 7-6 11 = QD6500
ID_HOLTEK		equ	6		; vlbide's Holtek HT-6560: info bit 1 = 6560B
ID_PROMISE		equ	10		; vlbide's Promise: info bit 0 = PDC20630
ID_LION3		equ	7		; vlbide's Lion3+: its second port is off until set
ID_WINBOND		equ	11		; vlbide's Winbond W83759A: its secondary runs 16-bit
%ifdef PL2_DEBUG
ID_2015PL		equ	12		; vlbide's ATronics 2015PL (the debug build's turn-on)
%endif
IDE_STATUS		equ	1F7h
IDE_CTRL		equ	3F6h
TIMEOUT			equ	400000h	; status reads: the most a wait makes

; Frame, BP = SP in VlbGlue_SetAndTestInAX
struc VG
	.bCard		resb	1		; CMOS 3Eh
	.bPio		resb	1		; CMOS 3Dh
	.bChip		resb	1		; vlbide chip id, FFh none
	.bInfo		resb	1		; vlbide's AH
	.wPort		resw	1		; vlbide's DX
	.bPresent	resb	1		; bits 0-3: primary master, slave, secondary
								; master, slave answered
	.bMhz		resb	1		; the VL-bus clock (VlbGlue_BusMhzToCL)
	.dChan		resd	1		; per channel, as VLB_SetPio's BL, BH: the best
								; PIO mode all its drives can do, their flags
								; (the secondary's: bit 4; none if it has no
								; drive, and level FFh)
	.dSet		resd	1		; the last set: BX the primary's, the high word
								; the secondary's (BH bit 4 set: it was set)
	.rgdHash	resd	4
	.rgwId		resw	16		; IDENTIFY words 49-64 of the last drive read
endstruc

; The overlay places .glue in a freed gap of its own
SECTION .glue

;--------------------------------------------------------------------
; VlbGlue_ChipNameToCSSI
;	Parameters:
;		AL:		vlbide chip id
;	Returns:
;		CS:SI:	the chip's name, a Pascal string of 17 characters at most:
;				the QDI, Holtek and Promise variants when Card_Sense found
;				this chip (BS_CHIP, BS_INFO), else the family name
;	Corrupts registers:
;		AX
;--------------------------------------------------------------------
VlbGlue_ChipNameToCSSI:
	mov		si, VlbGlue_Names
	mov		ah, al
	inc		ah
	cmp		ah, [BS_CHIP]			; DS = 40h
	jne		.Next					; not the chip sensed: the family name
	mov		ah, [BS_INFO]
	cmp		al, ID_QDI
	jne		.Holtek
	and		ah, 0C0h				; config bits 7-6 = 11: QD6500
	cmp		ah, 0C0h
	sete	ah
	jmp		SHORT .Variant			; AL = 0
.Holtek:
	cmp		al, ID_HOLTEK
	jne		.Promise
	shr		ah, 1					; bit 1: 6560B
	mov		al, 2
	jmp		SHORT .Variant
.Promise:
	cmp		al, ID_PROMISE
	jne		.Next
	mov		al, 4
.Variant:
	mov		si, VlbGlue_Variants
	and		ah, 1
	add		al, ah
.Next:
	sub		al, 1
	jb		.Return
	push	ax
	cs lodsb
	cbw
	add		si, ax
	pop		ax
	jmp		.Next
.Return:
	ret

; In vlbide's ChipTable order, in the spare bytes at 0160h
SECTION .names
VlbGlue_Names:
	PSTR	"QDI QD6500/6580"
	PSTR	"Appian ADI/2"
	PSTR	"VIA VT83C461"
	PSTR	"CMD 640"
	PSTR	"Dataworld ADD2"
	PSTR	"UMC UM8672F"
	PSTR	"Holtek HT-6560"
	PSTR	"Lion3+"
	PSTR	"SiS VL-IDE"
	PSTR	"OPTi 82C611"
	PSTR	"Promise PDC20x30"
	PSTR	"Winbond W83759A"
	PSTR	"ATronics 2015PL"
VlbGlue_SpinUp:
	PSTR	{"Waiting for disk...", 13, 10}

SECTION .glue

; The variants Card_Sense told apart (BS_INFO), in pairs; the part number
; alone (the family names in .names carry the vendor)
VlbGlue_Variants:
	PSTR	"QD6580"
	PSTR	"QD6500"
	PSTR	"HT-6560A"
	PSTR	"HT-6560B"
	PSTR	"PDC20230C"
	PSTR	"PDC20630"

;--------------------------------------------------------------------
; VlbGlue_SetAndTestInAX
;	Parameters:
;		AL:		CMOS 3Eh: bits 0-4 card (0 Auto, 1-13 chip id + 1,
;				31 ISA compatible), bit 5 32-bit, bit 6 prefetch off
;		AH:		CMOS 3Dh: bits 0-2 PIO (0 Auto, 1-6 level 0-5)
;	Returns:
;		CF:		Clear: set up and tested (no drives to test with: 16-bit)
;				Set: failed, the chip is at its slowest timing
;		AX:		vlbide chip id and info (AL = FFh: ISA compatible, or
;				with CF set, the chosen chip wasn't found)
;		DX:		the chip's port
;		EBX:	the level and drive flags it's at (VLB_SetPio's BL, BH): BX
;				the primary's, the high word the secondary's (BH bit 4 set
;				only if vlbide set it)
;		CL:		the card byte as set: bit 5 cleared if it runs 16-bit
;				(32-bit failed, a failed test, or the ADD2)
;	Corrupts registers:
;		Nothing else
;--------------------------------------------------------------------
VlbGlue_SetAndTestInAX:
	pushad
	sub		sp, VG_size
	mov		bp, sp
	mov		[bp+VG.bCard], ax
	mov		BYTE [bp+VG.bChip], 0FFh
	call	VlbGlue_BusMhzToCL
	mov		[bp+VG.bMhz], cl
	and		DWORD [bp+VG.dSet], 0	; no chip: nothing set

	; 1. The chip, at level 0
	and		al, 1Fh
	dec		al						; chip id
	cmp		al, CARD_LAST			; 0 (the old Auto), 14-31: ISA
	jae		.ChipSet				; compatible, no chip set up
	call	VLB_Probe
	jc		.Fail
	cmp		al, ID_ADD2				; no 32-bit path through its data port
	jne		.Not16
	and		BYTE [bp+VG.bCard], ~20h
.Not16:
	mov		[bp+VG.bChip], ax
	mov		[bp+VG.wPort], dx
	call	.SetLevel0
.ChipSet:
	mov		dx, IDE_CTRL
	mov		al, 2					; nIEN
	out		dx, al

	; 2. IDENTIFY at level 0, 16-bit
	mov		BYTE [bp+VG.bPresent], 0
	mov		DWORD [bp+VG.dChan], 14040404h	; PIO 4, IORDY until a drive
	xor		bx, bx					; without; BL = drive, BH = 0: 16-bit
.FirstPass:
	mov		al, POST_ID0
	or		al, bl
	out		80h, al
	call	VlbGlue_IdentifyHashToESI
	jc		.NextFirst
	mov		cl, bl
	and		cl, 1					; the slave's flag: bit 1
	bts		[bp+VG.bPresent], bx	; BH = 0 here
	movzx	di, bl
	shl		di, 2
	mov		[bp+VG.rgdHash+di], esi
	mov		di, bx
	and		di, 2					; the channel's bytes in dChan
	test	BYTE [bp+VG.rgwId+1], 08h	; word 49 bit 11: IORDY
	jnz		.Iordy
	and		BYTE [bp+VG.dChan+1+di], ~4
.Iordy:
	mov		al, [bp+VG.rgwId+2*(51-49)+1]	; word 51: PIO 0-2
	cmp		al, 2
	jbe		.Pio012
	mov		al, 2
.Pio012:
	test	BYTE [bp+VG.rgwId+2*(53-49)], 2	; word 64 valid?
	jz		.LowerLevel
	mov		ah, [bp+VG.rgwId+2*(64-49)]
	shr		ah, 1
	jnc		.NotPio3
	mov		al, 3
.NotPio3:
	shr		ah, 1
	jnc		.NotPio4
	mov		al, 4
.NotPio4:
	cmp		al, 3
	jb		.LowerLevel
	mov		ah, 1
	shl		ah, cl
	or		[bp+VG.dChan+1+di], ah	; this drive lists PIO 3 or 4
.LowerLevel:
	cmp		al, [bp+VG.dChan+di]
	jae		.NextFirst
	mov		[bp+VG.dChan+di], al
.NextFirst:
	inc		bx
	cmp		bl, 4
	jb		.FirstPass
	test	BYTE [bp+VG.bPresent], 0Ch
	jnz		.SecDrives
	mov		WORD [bp+VG.dChan+2], 00FFh	; no secondary drive: not set
.SecDrives:
	test	BYTE [bp+VG.bPresent], 3
	jnz		.SetNew
	mov		BYTE [bp+VG.dChan], 0
	and		BYTE [bp+VG.bCard], ~20h	; and no 32-bit: nothing to test it with

	; 3. The new timing
.SetNew:
	mov		al, [bp+VG.bPio]
	and		al, 7
	jz		.AutoLevel
	dec		ax
	cmp		al, 5
	jbe		.Level
	mov		al, 5
.Level:
	mov		[bp+VG.dChan], al
	cmp		BYTE [bp+VG.dChan+3], 0
	je		.AutoLevel				; no secondary drive
	mov		[bp+VG.dChan+2], al
.AutoLevel:
	mov		ebx, [bp+VG.dChan]
	test	BYTE [bp+VG.bCard], 40h
	jz		.Prefetch
	or		ebx, 08000800h			; prefetch off (not in vlbide yet)
.Prefetch:
	mov		al, POST_TIMING
	out		80h, al
	call	.SetPio

	; 4. IDENTIFY again
.Again:
	xor		bx, bx
.SecondPass:
	mov		bh, [bp+VG.bCard]		; bit 5: 32-bit
	cmp		bl, 2
	jb		.Width
	mov		bh, 0					; the secondary's: 16-bit
.Width:
	movzx	cx, bl
	bt		[bp+VG.bPresent], cx
	jnc		.NextSecond
	mov		al, POST_ID1
	or		al, bl
	out		80h, al
	call	VlbGlue_IdentifyHashToESI
	jc		.Retry
	movzx	di, bl
	shl		di, 2
	cmp		esi, [bp+VG.rgdHash+di]
	jne		.Retry
.NextSecond:
	inc		bx
	cmp		bl, 4
	jb		.SecondPass
	clc
	jmp		.Return
.Retry:								; failed 32-bit: again, 16-bit at the
	btr		WORD [bp+VG.bCard], 5	; same timing (the CMD 640 reads IDENTIFY
	jc		.Again					; wrong with 32-bit IN on Douglar's card)
.Fail:
	and		BYTE [bp+VG.bCard], ~20h	; at level 0, 16-bit
	call	.SetLevel0
	stc
.Return:
	mov		dx, IDE_CTRL
	mov		al, 0
	out		dx, al
	mov		al, [bp+VG.bCard]		; into pushad's ECX
	mov		[bp+VG_size+24], al
	mov		ax, [bp+VG.bChip]		; into pushad's EAX, EDX, EBX
	mov		[bp+VG_size+28], ax
	mov		ax, [bp+VG.wPort]
	mov		[bp+VG_size+20], ax
	mov		eax, [bp+VG.dSet]
	mov		[bp+VG_size+16], eax
	lea		sp, [bp+VG_size]
	popad
	ret

; Both channels at level 0
.SetLevel0:
	mov		ebx, 10000000h		; the secondary: BH bit 4
; EBX: both channels, as VlbGlue_SetChipAndDrives takes them; nothing
; without a chip
.SetPio:
	mov		ax, [bp+VG.bChip]
	cmp		al, 0FFh
	je		.NoChip
	mov		dx, [bp+VG.wPort]
	mov		[bp+VG.dSet], ebx
	mov		cl, [bp+VG.bMhz]
	call	VlbGlue_SetChipAndDrives
	jnc		.NoChip
	and		BYTE [bp+VG.dSet+3], ~10h	; vlbide doesn't time the secondary
.NoChip:
	ret

; After vlbide's first part (.tail1), in the POST gap
SECTION .tail1

;--------------------------------------------------------------------
; VlbGlue_BusMhzToCL
;	The VL-bus clock for VLB_SetPio. On the OPTi 495 it is the CPU's bus
;	clock: MR BIOS's measured CPU clock (POST 12h) divided by the CPU's
;	multiplier, which comes from the family and model MR BIOS keeps in
;	ports 86h and 85h (DX at reset), as VLBPIO works it out: family 4
;	models 3, 5, 7 x2 (DX2), 8, 9 x3 (DX4), 14, 15 x4 (Am5x86), the rest
;	x1. Under 23.5 MHz that way (a UMC, say): the smallest multiplier
;	that brings it to 52 MHz or under. Then up to 25, 33, 40 or 50 MHz
;	(6% over each still counts as it): a wrong guess errs slow, never
;	fast. (MR BIOS's own figure, AEA1h, takes an Am5x86 as x1.)
;	Parameters:
;		DS:		40h, at POST or in setup (DOS owns 40:226h later)
;	Returns:
;		CL:		25, 33, 40 or 50
;	Corrupts registers:
;		Nothing else
;--------------------------------------------------------------------
VlbGlue_BusMhzToCL:
	push	ax
	push	ebx
	in		ax, 85h					; AL model, stepping; AH family (a 486
	cmp		ah, 4					; OverDrive's 14h: x1, then the guess)
	mov		cl, 0					; x1
	jne		.Mult
	shr		al, 3
	and		al, 1Eh
	mov		cl, al					; 2 x model
	mov		ebx, 0F00A4440h		; 2 bits a model: multiplier - 1
	shr		ebx, cl
	and		bl, 3
	mov		cl, bl
.Mult:
	jmp		VlbGlue_BusDivide

SECTION .idecode					; .tail1 is full
; VlbGlue_BusMhzToCL's second part: CL = multiplier - 1
VlbGlue_BusDivide:
	call	MR_CpuMhz10
	cmp		ax, 235
	jae		VlbGlue_BusRound
	mov		cl, 0
.Guess:
	call	MR_CpuMhz10
	inc		cx
	cmp		ax, 520
	ja		.Guess
	jmp		VlbGlue_BusRound

SECTION .page7						; .idecode is full
; Its third: AX = the bus clock in tenths of MHz
VlbGlue_BusRound:
	mov		cl, 25
	cmp		ax, 265
	jbe		.Ret
	mov		cl, 33
	cmp		ax, 353
	jbe		.Ret
	mov		cl, 40
	cmp		ax, 424
	jbe		.Ret
	mov		cl, 50
.Ret:
	pop		ebx
	pop		ax
	ret

SECTION .tail1

;--------------------------------------------------------------------
; VlbGlue_SetChipAndDrives
;	For the primary channel, then the secondary if asked for: VLB_SetPio,
;	then SET FEATURES 03h (set transfer mode) to the channel's master and
;	slave: PIO mode min(level, 4), as VLBPIO does, at level 1 and up.
;	Without it a drive stays in its power-on mode, slower on some CF cards.
;	A drive that doesn't take the mode just aborts the command. A channel vlbide
;	doesn't time is left alone, its drives too.
;	Leaves drive interrupts off (nIEN), as I13 runs them; the safety test
;	turns them back on when it ends.
;	Also I13's, after a drive reset (AH=00h).
;	Parameters:
;		AX, DX:	the chip, as for VLB_SetPio
;		EBX:	BX the primary's BL (level) and BH (drive flags) for
;				VLB_SetPio; the high word the secondary's, set only with
;				its BH bit 4
;		CL:		the VL-bus clock in MHz (VlbGlue_BusMhzToCL)
;	Returns:
;		CF:		Set if the secondary was asked for and vlbide doesn't time it
;	Corrupts registers:
;		Nothing
;--------------------------------------------------------------------
VlbGlue_SetChipAndDrives:
	pushad
	call	.Channel				; the primary
	ror		ebx, 16					; the secondary, if BH bit 4 asks
	test	bh, 10h					; CF clear
	jz		.Done
	call	.Channel
.Done:
	popad
	ret
; BX: one channel, the other's in EBX's high word (DI: for the SiS)
.Channel:
	pushad
	mov		edi, ebx
	shr		edi, 16
	call	VLB_SetPio
	popad
	jc		.Return					; vlbide doesn't time this channel
	test	bl, bl					; new: none at level 0 (CF clear). PIO 0 is
	jz		.Return					; the mode a drive starts in, and a drive from
									; before ATA may sit busy on the command
	pushad
	mov		al, bh					; 4n: 0 the primary master, 8 the secondary's
	and		al, 10h
	shr		al, 1
	mov		bh, bl					; mode: 08h + PIO mode
	cmp		bh, 4
	jbe		.Mode
	mov		bh, 4
.Mode:
	or		bh, 08h
	mov		bl, al					; master, then slave
.Drive:
	mov		al, bl
	call	Ide_Select				; with nIEN: no IRQ 14 from the commands (MR
	jc		.Next					; BIOS's default IRQ handler then left a later
	sub		dl, 6					; POST step waiting, in 86Box)
	mov		al, 3					; features (1F1h or 171h): 03h, set transfer mode
	out		dx, al
	inc		dx						; sector count: the mode
	mov		al, bh
	out		dx, al
	add		dl, 5					; status
	mov		al, 0EFh				; SET FEATURES
	call	Ide_Command				; the status read also clears its interrupt
.Next:
	add		bl, 4
	test	bl, 4					; CF clear
	jnz		.Drive
	popad
.Return:
	ret

SECTION .tail1						; .glue is full: after vlbide in the POST gap

;--------------------------------------------------------------------
; VlbGlue_PostWait
;	POST, before the card is looked for and set up. After power-on a drive that
;	is spinning up keeps BSY set, and every task-file register then reads
;	as the status register: the chips set up through the task file
;	(Promise, OPTi, Lion3+, SiS) aren't found, and the chip was left at
;	its slowest. So this first waits for the primary master to leave BSY
;	(up to 30 tries of about a second; none when the bus floats at FFh).
;	When the master is busy at the start it says so, as MR BIOS did; the
;	line goes when MR BIOS clears the screen at POST 2Ah, after this.
;	Corrupts registers:
;		Nothing
;--------------------------------------------------------------------
VlbGlue_PostWait:
	pushad
	mov		dx, IDE_STATUS - 1
	mov		al, 0A0h				; master
	out		dx, al
	inc		dx
	in		al, dx
	cmp		al, 0FFh
	je		.Ready					; FFh: nothing on the bus
	test	al, 80h
	jz		.Reset					; not busy: no wait
	mov		si, VlbGlue_SpinUp
	call	BS_PrintSI
	mov		bl, 30
.Wait:
	call	Ide_WaitNotBusy
	jnc		.Reset
	dec		bl
	jnz		.Wait
	jmp		SHORT .Ready			; still busy: no reset either
.Reset:
	; Then a drive reset, so every drive starts the probes and IDENTIFY in
	; a known state, and DRDY from the master (about a second at most:
	; there may be only a slave)
	mov		dx, IDE_CTRL
	call	I13_Srst				; SRST, nIEN; waits for BSY to clear
	mov		dx, IDE_STATUS
	mov		ecx, TIMEOUT
.Drdy:
	in		al, dx
	test	al, 40h
	loopz	.Drdy, ecx
.Ready:
	popad
	ret

;--------------------------------------------------------------------
; Ide_WaitNotBusy (new: it counted TIMEOUT status reads, which took about
;	6 s on a slow port: 1.5 us a read on the VIA at level 0. A drive from
;	before ATA can answer for an absent slave with BSY set, and POST then
;	waited that long at each look at the slave)
;	Waits for BSY to clear: about a second by the timer tick, and at most
;	TIMEOUT status reads, should interrupts be off.
;	Parameters:
;		DX:		the status port
;	Returns:
;		AL:		the status
;		CF:		Set on timeout
;	Corrupts registers:
;		ECX
;--------------------------------------------------------------------
Ide_WaitNotBusy:
	push	ds
	push	esi
	push	BYTE 0
	pop		ds
	mov		esi, 18
	add		esi, [46Ch]				; a second from now
	mov		ecx, TIMEOUT
.Poll:
	in		al, dx
	test	al, 80h
	jz		.NotBusy				; CF clear
	cmp		esi, [46Ch]
	jb		.NotBusy				; past it: CF set
	dec		ecx
	jnz		.Poll
	stc
.NotBusy:
	pop		esi
	pop		ds
	ret

SECTION .glue

;--------------------------------------------------------------------
; VlbGlue_IdentifyHashToESI
;	Parameters:
;		BL:		0 master, 1 slave (primary channel)
;		BH:		bit 5 set: read 32-bit
;		SS:BP:	VG frame
;	Returns:
;		ESI:	hash of the 512 bytes
;		[bp+VG.rgwId]:	words 49-64
;		CF:		Set if the drive didn't answer
;	Corrupts registers:
;		EAX, ECX, DX, DI
;--------------------------------------------------------------------
VlbGlue_IdentifyHashToESI:
	mov		al, bl					; 4n: the primary master or slave
	shl		al, 2
	call	Ide_IdentifyStart.Pos	; DX = status, CX = 0: the word number
	jc		.Return					; no answer, ERR (no ATA drive), or no DRQ
	sub		dl, 7					; data: 1F0h or 170h
	xor		esi, esi
.Read:
	test	bh, 20h
	jz		.Read16
	in		eax, dx
	call	.Word
	shr		eax, 16
	jmp		.Read2
.Read16:
	in		ax, dx
.Read2:
	call	.Word
	cmp		cx, 256
	jb		.Read
	clc
.Return:
	ret

; AX = word number CX: into the hash, and words 49-64 kept. New: the words
; SET FEATURES can rewrite stay out of the hash, as VLBPIO leaves them out:
; 62, 63 and 88 (the DMA mode selected), 163 (CF's advanced timing mode
; and its setting) and 255 (the checksum, which follows them). A CF card
; comes up from power-on in its own mode and changes them on the PIO mode
; set between the passes: on the Lion3+ two cards failed the test on every
; boot without SET FEATURES at level 0, and on cold boots only with 63
; and 88 masked, since a warm boot finds the mode the last one set.
; (CX < 256, so CL is the word number.)
.Word:
	cmp		cl, 62
	je		.NotHashed
	cmp		cl, 63
	je		.NotHashed
	cmp		cl, 88
	je		.NotHashed
	cmp		cl, 163
	je		.NotHashed
	cmp		cl, 255
	je		.NotHashed
	rol		esi, 5
	add		si, ax					; add, not xor: a rotate-xor hash is linear, and a
.NotHashed:							; regular error pattern can cancel out of it
	mov		di, cx
	sub		di, 49
	cmp		di, 16
	jae		.NotKept
	add		di, di
	mov		[bp+VG.rgwId+di], ax
.NotKept:
	inc		cx
	ret

SECTION .tail1						; .drvline is full

;--------------------------------------------------------------------
; Card_Sense
;	Looks for the IDE controller the card setting stands for, as POST
;	and the Storage page do. VLB Autodetect: vlbide's detection; Legacy:
;	none. Either way a controller is there if a chip was found or the
;	primary or secondary status port doesn't float (FFh: no card; an ISA
;	card with no drives looks the same).
;	Parameters:
;		AL:		the card, bits 0-4 (0-16 VLB Autodetect, 30 Disabled, the
;				rest Legacy)
;	Returns:
;		AL:		the card: Autodetect becomes the chip found (id + 1) or 0;
;				the rest as they were
;		CF:		Set if no controller is there (never for Disabled, which
;				looks for nothing)
;		BS_CHIP, BS_INFO: the chip found (id + 1) and vlbide's info for it;
;				BS_CHIP 0 when none
;	Corrupts registers:
;		Nothing else (AH kept)
;--------------------------------------------------------------------
Card_Sense:
	pusha
	mov		bx, ax					; BL: the card to return, BH: AH kept
	mov		al, POST_PROBE
	out		80h, al
	mov		al, bl
	mov		BYTE [BS_CHIP], 0		; no chip sensed yet
	cmp		al, CARD_OFF
	je		.Return					; CF clear
	; New: a reset (SRST) for the secondary's drives, unless 177h floats.
	; POST reset only the primary's, and on the board a drive on the
	; PDC20630's second connector answered only after INT 13h's reset
	; (which does both channels) had run, at POST 29h, from the Promise ROM
	mov		al, POST_SEC
	out		80h, al
	mov		dx, 376h
	call	I13_Srst
	mov		al, POST_PROBE
	out		80h, al
	mov		al, bl
	cmp		al, CARD_AUTO
	ja		.Ports					; Legacy
	push	bx
	call	VLB_Detect				; CF clear: AL = chip id
	pop		bx
	mov		bl, 0					; none found: 0
	jc		.Ports
	; New: the Lion3+'s second port on (vlbide's secondary at level 0), so
	; that ? and the safety test see its drives; POST sets the level later.
	; Left off if something else answers at 170h. Not the CMD 640's (51h
	; bit 3) nor the 2015PL's (04h bit 5): with either set here, and the
	; 2015PL's with a drive on its second connector, POST stopped at E1h.
	cmp		al, ID_LION3
%ifdef PL2_DEBUG
	; Debug build only (DEFS=-DPL2_DEBUG): the 2015PL's turn-on as in
	; 76805f59, with POST codes: E5h before the write to 04h, E6h after
	; it (vlbide), E7h once the secondary's timing is written and its
	; drives' interrupt is off (nIEN), all with interrupts off; E8h once
	; they are back on
	je		.SecOn
	cmp		al, ID_2015PL
%endif
	jne		.NoSecOn
.SecOn:
	pusha
%ifdef PL2_DEBUG
	pushf
	cli
%endif
	mov		bx, 1000h
	call	VlbGlue_BusMhzToCL
	call	VLB_SetPio
%ifdef PL2_DEBUG
	mov		dx, 376h
	mov		al, 2					; nIEN
	out		dx, al
	mov		al, 0E7h
	out		80h, al
	popf
	mov		al, 0E8h
	out		80h, al
%endif
	popa
.NoSecOn:
	clc							; the CMP and VLB_SetPio set it
	inc		ax						; AL = id + 1, AH = the probe's info
	mov		[BS_CHIP], ax			; and BS_INFO
	mov		bl, al					; CF still clear
	jmp		.Return
.Ports:
	mov		dx, 1F6h
	call	.Floats
	jnc		.Return
	mov		al, POST_SEC
	out		80h, al
	mov		dx, 176h
	call	.Floats
.Return:
	mov		bp, sp
	mov		[bp+14], bx				; into pusha's AX (CF kept)
	popa
	ret
; DX = drive and head port: CF set if the status reads FFh, master selected
.Floats:
	mov		al, 0A0h
	out		dx, al
	inc		dx
	in		al, dx
	cmp		al, 0FFh				; CF clear only for FFh
	cmc
	ret

SECTION .drvline					; .i13 is full

;--------------------------------------------------------------------
; I13_Check32Port: I13_Check32's start. DX = the drive's base port; ZF set
; on the primary channel. A drive on the W83759A's secondary returns
; straight from I13_Check32, 16-bit: on Douglar's WBAF card its 32-bit
; transfers there lost data bit 4 of each dword's upper word, while
; reads, MR BIOS's check and a whole 32-bit IDENTIFY all passed.
;	Parameters:
;		DS:DI:	the DRV; BP: I13's table (POST)
;	Corrupts registers:
;		AX (when it returns from I13_Check32)
;--------------------------------------------------------------------
I13_Check32Port:
	mov		dx, [di+DRV.wBase]
	cmp		dl, 0F0h				; 1F0h: the safety test checked it
	je		.Ret
	cmp		BYTE [bp+I13T.rgVlb], ID_WINBOND
	jne		.Ret					; ZF clear
	pop		ax						; I13_Check32's return: none of its
.Ret:								; own, DF_32 left clear
	ret
