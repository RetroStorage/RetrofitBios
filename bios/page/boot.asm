; boot.asm - the boot summary (.entry, after the IDE page text, and .drvline):
;	Boot_Summary		the controller and drives, on the screen POST
;						cleared for the boot
;
; Copyright (C) 2026 Douglar. Part of the OPTi 495 VLB BIOS.
;
; This program is free software; you can redistribute it and/or modify
; it under the terms of the GNU General Public License as published by
; the Free Software Foundation; either version 2 of the License, or
; (at your option) any later version. It comes WITHOUT ANY WARRANTY;
; see the GNU General Public License (COPYING) for details.

SECTION .entry

;--------------------------------------------------------------------
; Boot_Summary (for A306h, POST 2Ah)
;	MR BIOS clears the screen here (a mode set) before the boot, so
;	nothing POST printed before stays. This does the same clear, then:
;		IDE controller: OPTi 82C611, PIO 4+/3, 32-bit
;		Primary master:   <model>  <size> MB
;	one line for each drive whose type isn't None and that answers
;	IDENTIFY. The card line comes from CMOS 3Eh and what Hook_Post left
;	in BS_SET and BS_FLAGS: the PIO level, then "/" and the secondary's
;	when the chip times it and it has a drive; 32-bit is the primary's.
;	CMOS is read from the RTC: POST 29h has
;	zeroed 0:500h-7BFFh, the CMOS copy at 40:12Ch with it.
;	DS = 40h
;	Corrupts registers:
;		AX (as the mode set did)
;--------------------------------------------------------------------
SECTION .drvline					; .entry is shared: its drive lines go here
Boot_Summary:
	mov		al, [49h]
	mov		ah, 0
	int		10h
	pushad
	push	es
	call	BS_System				; memory, cache, floppies, ROMs
	mov		si, BS_Card
	call	BS_PrintSI
	mov		si, [BS_MSG]			; no controller: just "none found"
	cmp		si, BS_NoneFound
	je		.Failed
	mov		al, 3Eh					; the card, from the RTC: POST 29h zeroed the
	call	BS_Cmos					; CMOS copy at 40:12Ch (with 0:500h-7BFFh)
	push	ax
	call	Card_NameToCSSI
	call	BS_PrintSI
	pop		ax
	and		al, 1Fh
	mov		si, BS_NewLineStr		; Disabled: the name, and no drives
	cmp		al, CARD_OFF
	je		.Failed
	mov		si, [BS_MSG]			; "not found ..." or "detection failed"
	test	si, si
	jnz		.Failed
	dec		ax
	cmp		al, CARD_LAST
	jae		.Width					; 0, 14-29, 31: Legacy
	mov		si, BS_Pio
	call	BS_PrintSI
	mov		al, [BS_SET]			; the primary's level
	call	BS_Level
	test	BYTE [BS_SET+3], 10h	; the secondary's, when set
	jz		.Width
	mov		al, '/' - '0'
	call	BS_Digit
	mov		al, [BS_SET+2]
	call	BS_Level
.Width:
	mov		si, BS_32bit
	test	BYTE [BS_FLAGS], 1
	jnz		.Wide
	mov		si, BS_16bit
.Wide:
.Failed:							; SI: the width, or what failed: no timing, no width
	call	BS_PrintSI
	xor		eax, eax				; the intra-application area back to 0
	mov		[BS_LEVEL], eax
	mov		[BS_SET], eax
	mov		[BS_CACHE], ax
	cmp		si, BS_NewLineStr		; None
	je		.Done

	mov		bx, CM_DRIVES
.Drive:
	mov		ax, bx					; the type byte, from the RTC
	sub		ax, CMOS_COPY
	call	BS_Cmos
	and		al, 3
	cmp		al, 2					; None
	je		.NextDrive
	call	BS_DriveLine
.NextDrive:
	add		bx, 4
	cmp		bx, CM_DRIVES + 16
	jb		.Drive
.Done:
	pop		es
	popad
	ret

SECTION .page7						; out of .drvline, for Hook_Post's POST codes

;--------------------------------------------------------------------
; Card_NameToCSSI
;	Parameters:
;		AL:		the card (CMOS 3Eh; bits 0-4 used)
;	Returns:
;		CS:SI:	its name, a Pascal string of 17 characters at most:
;				"Disabled", "Legacy" (0: Autodetect with no chip; 17-29, 31)
;				or the chip's
;	Corrupts registers:
;		AX
;--------------------------------------------------------------------
Card_NameToCSSI:
	and		al, 1Fh
	mov		si, Card_None
	cmp		al, CARD_OFF
	je		.Return
	mov		si, BS_Isa
	dec		ax
	cmp		al, CARD_LAST
	jb		VlbGlue_ChipNameToCSSI
.Return:
	ret
Card_None:	PSTR	"Disabled"

SECTION .entry						; out of .tail1, for vlbide's CMD 640 second port

; AL = 0-9 (or '+' - '0'): out as a digit
; AL = level 0-5: the digit, 5 as "4+"
BS_Level:
	cmp		al, 5
	jb		BS_Digit
	mov		al, 4
	call	BS_Digit
	mov		al, '+' - '0'
BS_Digit:
	add		al, '0'
	; Fall to BS_Char

; AL: out through INT 10h, teletype (keeps every register, all 32 bits)
BS_Char:
	pushad						; a video BIOS may change the upper halves
	mov		ah, 0Eh
	mov		bx, 7
	int		10h
	popad
	ret

SECTION .entry

; CS:SI = Pascal string, 1-255 characters: out through INT 10h, page 0
; (MR BIOS's teletype print; keeps every register, all 32 bits)
BS_PrintSI:
	pushad
	mov		bh, 0
	call	MR_PrintTTY
	popad
	ret

; The drive lines: in MR BIOS's old floppy and fixed-disk text
SECTION .drvline

;--------------------------------------------------------------------
; BS_DriveLine
;	The drive's line, if it answers IDENTIFY.
;	Parameters:
;		BX:		the drive's type byte in the CMOS copy (CM_DRIVES + 4n)
;		DS:		40h
;	Corrupts registers:
;		EAX, ECX, EDX, ESI, EDI, EBP, ES
;--------------------------------------------------------------------
BS_DriveLine:
	call	Ide_IdentifyStart		; DX = status, CX = 0
	push	dx
	jc		.NoAnswer
	sub		dx, 7					; data
	movzx	edx, dx					; bit 31: the LBA48 flag
	sub		sp, 40					; the model, words 27-46
	mov		di, sp
	push	ss
	pop		es
	xor		esi, esi				; words 60-61 (or 100-101): LBA sectors
	mov		ebp, 1					; words 1 x 3 x 6: CHS sectors
.Read:
	in		ax, dx
	cmp		cl, 1
	je		.Chs
	cmp		cl, 3
	je		.Chs
	cmp		cl, 6
	jne		.NotChs
.Chs:
	movzx	eax, ax
	imul	ebp, eax
.NotChs:
	cmp		cl, 60
	jne		.Not60
	mov		si, ax
.Not60:
	cmp		cl, 61
	je		.Hi
	cmp		cl, 83					; word 83 bit 10: LBA48, flagged in
	jne		.Not83					; EDX bit 31
	test	ah, 4
	jz		.Not83
	bts		edx, 31
.Not83:
	bt		edx, 31
	jnc		.Not61
	cmp		cl, 100					; LBA48: words 100-101 replace 60-61
	jne		.Not100
	movzx	esi, ax
.Not100:
	cmp		cl, 101
	je		.Hi
	cmp		cl, 102					; words 102-103: 2 TB and up
	jb		.Not61
	cmp		cl, 104
	jae		.Not61
	test	ax, ax
	jz		.Not61
	or		esi, -1					; (.Hi leaves it all ones)
.Hi:
	shl		eax, 16
	or		esi, eax
.Not61:
	cmp		cl, 59					; word 59: the block size I13 set
	jne		.Not59
	ror		ebx, 16					; in the upper half of EBX
	mov		bx, ax
	ror		ebx, 16
.Not59:
	cmp		cx, 27
	jb		.NotModel
	cmp		cx, 47
	jae		.NotModel
	xchg	al, ah					; ATA strings are big-endian words
	stosw
.NotModel:
	inc		cx
	cmp		cx, 256
	jb		.Read
	test	esi, esi				; the size into EBP: SI is needed for the strings
	jz		.Chs1
	mov		ebp, esi
.Chs1:

	mov		ax, bx					; "Primary   " / "Secondary ", then
	sub		ax, CM_DRIVES			; "master: " / "slave:  "
	mov		si, BS_Primary
	test	al, 8
	jz		.Channel
	mov		si, BS_Secondary
.Channel:
	call	BS_PrintSI
	mov		si, BS_Master
	test	al, 4
	jz		.Unit
	mov		si, BS_Slave
.Unit:
	call	BS_PrintSI
	mov		cx, 40					; the model, without trailing spaces
.Trim:
	cmp		BYTE [es:di-1], ' '
	ja		.Model
	dec		di
	loop	.Trim
.Model:
	mov		di, sp
	jcxz	.Size
.Char:
	mov		al, [es:di]
	inc		di
	call	BS_Char
	loop	.Char
.Size:
	add		sp, 40
	shr		ebp, 11					; 2048 sectors a MB; as the Storage page:
	mov		si, BS_MB				; MB up to 9999, then GB
	cmp		ebp, 10000
	jb		.Mb
	shr		ebp, 10
	mov		si, BS_GB
.Mb:
	mov		al, ' '
	call	BS_Char
	call	BS_Char
	xchg	eax, ebp
	call	BS_Dec
	call	BS_PrintSI
	ror		ebx, 16					; ", block 16": word 59 bit 8 valid, bits 0-7
	mov		si, BS_BlockOff
	test	bh, 1
	jz		.Block
	movzx	eax, bl
	cmp		al, 1
	jbe		.Block
	mov		si, BS_Block
	call	BS_PrintSI
	call	BS_Dec
	mov		si, BS_NewLineStr
.Block:
	call	BS_PrintSI
	ror		ebx, 16
.NoAnswer:
	pop		dx
	jmp		Ide_IdentifyEnd

; The strings, with the drive lines
SECTION .drvline
BS_Card:		PSTR	"IDE controller: "
BS_Isa:			PSTR	"Legacy"
BS_NotFound:	PSTR	{" not found, legacy mode", 13, 10}
BS_NoneFound:	PSTR	{"none found", 13, 10}
BS_Failed:		PSTR	{" detection failed", 13, 10}
BS_Pio:			PSTR	", PIO "
BS_16bit:		PSTR	{", 16-bit", 13, 10}
BS_32bit:		PSTR	{", 32-bit", 13, 10}
BS_Primary:		PSTR	"Primary   "
BS_Secondary:	PSTR	"Secondary "
BS_Master:		PSTR	"master: "
BS_Slave:		PSTR	"slave:  "
BS_MB:			PSTR	" MB"
BS_GB:			PSTR	" GB"
BS_Block:		PSTR	", block "
BS_BlockOff:	PSTR	{", block off", 13, 10}

; MR BIOS's Summary page (5E08h), right column: Floppy 2 and Floppy 3 are
; gone with the secondary floppy adapter (the Storage page has A: and B:
; only), so their rows show the IDE controller and its settings. In the
; Floppy page's old range, freed with it.
SECTION .idedata

MR_SummaryField	equ	521Dh	; SI = field (CS), BX:CX = value (Pascal): label, dots, value

;--------------------------------------------------------------------
; Summ_IdeLines (for 615Fh, in the Summary page's draw)
;	IDE Controller ......... Lion3+
;	PIO / Prefetch ........ 4+ / N/A
;	32-bit Mode ............... On
;	from the CMOS copy, as the Storage page shows them.
;	DS = 40h
;	Corrupts registers:
;		Nothing
;--------------------------------------------------------------------
Summ_IdeLines:
	pusha
	push	es
	push	bp
	sub		sp, 20					; a Pascal string, 18 at most
	mov		bp, sp
	push	ss
	pop		es
	mov		al, [CM_CARD]
	call	Card_NameToCSSI
	call	.Start
	cs lodsb
	movzx	cx, al
	cs rep movsb
	mov		si, Summ_FieldIde
	push	dx
	call	.Draw
	pop		dx

	call	.Start					; "4+ / Off": PIO speed, prefetch
	mov		si, IdePage_Items + (ITEM_CARD + 3) * ITEM_size
	call	IdePage_IsLocked		; ISA compatible: N/A
	jz		.PioNA
	mov		al, [CM_PIO]			; 0 Auto, 1-6 level 0-5
	and		al, 7
	sub		al, 1
	jb		.Auto
	add		al, '0'
	cmp		al, '5'
	jne		.Digit
	mov		ax, '4+'
	stosw
	jmp		.Slash
.Digit:
	stosb
	jmp		.Slash
.Auto:
	mov		eax, 'Auto'
	stosd
	jmp		.Slash
.PioNA:
	call	.NA
.Slash:
	mov		ax, ' /'
	stosw
	mov		al, ' '
	stosb
	mov		si, IdePage_Items + (ITEM_CARD + 2) * ITEM_size
	mov		cx, 0140h				; CM_CARD bit 6: prefetch off
	call	.OnOff
	mov		si, Summ_FieldPio
	call	.Draw

	call	.Start					; 32-bit: On, Off, N/A (the ADD2)
	mov		si, IdePage_Items + (ITEM_CARD + 1) * ITEM_size
	mov		cx, 0020h				; CM_CARD bit 5: 32-bit on
	call	.OnOff
	mov		si, Summ_Field32
	call	.Draw
	add		sp, 20
	pop		bp
	pop		es
	popa
	ret

; SI = the Storage page's item, CL = its bit in CM_CARD, CH = 1 if the bit
; means off: "On", "Off", or "N/A" when the page shows N/A
.OnOff:
	call	IdePage_IsLocked
	jz		.NA
	test	[CM_CARD], cl
	setnz	al
	xor		al, ch
	jz		.Off
	mov		ax, 'On'
	stosw
	ret
.Off:
	mov		ax, 'Of'
	stosw
	mov		al, 'f'
	stosb
	ret
.NA:
	mov		ax, 'N/'
	stosw
	mov		al, 'A'
	stosb
	ret

; MR BIOS's values have a space each side
.Start:
	lea		di, [bp+1]
	mov		al, ' '
	stosb
	ret
; SI = field: the value is from BP+1 to DI
.Draw:
	mov		al, ' '
	stosb
	lea		ax, [bp+1]
	sub		di, ax
	xchg	ax, di
	mov		[bp], al
	mov		bx, ss
	mov		cx, bp
	jmp		MR_SummaryField

; Fields as MR BIOS's: column, row, right edge, label (5DD6h, 5DDBh had these rows)
Summ_FieldIde:	db	2Bh, 0Bh, 4Dh
				dw	Summ_LabelIde
Summ_FieldPio:	db	2Bh, 0Ch, 4Dh
				dw	Summ_LabelPio
Summ_Field32:	db	2Bh, 0Dh, 4Dh	; Fixed 80 and 81 move down a row (hooks.asm)
				dw	Summ_Label32
Summ_LabelPio:	PSTR	"PIO / Prefetch"		; the other two are the Storage page's (IdePage_Text)

; The system lines at the top of the boot summary, in the Floppy page's
; old range (.idedata):
;	Memory 8192K (640K base, 7168K extended)
;	DRAM read 1 WS, write 0 WS
;	Cache 256K, read 2-1-1-1, write 0 WS
;	Floppy A: 1.44M 3½", B: None
;	ROM C000h 32K, shadowed, write-protected
;	BIOS F000h 64K, shadowed, write-protected
; Settings from the RTC (POST 29h zeroed MR BIOS's copy), as MR BIOS's
; Chipset, Cache and Shadow pages keep them:
;	43h	bits 6-7 DRAM read, bits 4-5 DRAM write wait states
;	40h	bit 5, 41h bit 0: burst read (index below); 41h bits 1, 6: SRAM write
;	1Ch	bits 5 and 7 both set: the external cache is on
;	34h-35h	shadow on, a bit per 16K from C000h (bits 8-11 E000h, 12-15 F000h)
;	36h-37h	the same bits: write-protected (clear: read/write; MR BIOS's Shadow page)
; The cache size is MR BIOS's 40:12Ah, which Hook_Post copies to BS_CACHE.
SECTION .idedata

;--------------------------------------------------------------------
; BS_System
;	DS = 40h
;	Corrupts registers:
;		EAX, EBX, ECX, EDX, ESI, EDI, ES
;--------------------------------------------------------------------
BS_System:
	mov		ah, 88h					; extended memory, KB
	int		15h
	jnc		.Ext
	xor		ax, ax
.Ext:
	movzx	ebx, ax
	mov		si, BS_Memory
	call	BS_PrintSI
	lea		eax, [ebx+1024]			; the first MB, with the 384K above 640K
	call	BS_KB
	mov		si, BS_Open
	call	BS_PrintSI
	movzx	eax, WORD [13h]
	call	BS_KB
	mov		si, BS_BaseComma
	call	BS_PrintSI
	xchg	eax, ebx
	call	BS_KB
	mov		si, BS_ExtDram
	call	BS_PrintSI
	mov		al, 43h
	call	BS_Cmos
	mov		bl, al
	shr		al, 6
	call	BS_Ws
	mov		si, BS_Write
	call	BS_PrintSI
	mov		al, bl
	shr		al, 4
	and		al, 3
	call	BS_Ws
	call	BS_NewLine

	mov		si, BS_CacheStr
	call	BS_PrintSI
	movzx	eax, WORD [BS_CACHE]
	mov		si, BS_NoneNl
	test	ax, ax
	jz		.CacheEnd
	call	BS_KB
	mov		al, 1Ch
	call	BS_Cmos
	and		al, 0A0h
	mov		si, BS_Off
	cmp		al, 0A0h
	jne		.CacheEnd
	mov		al, 41h
	call	BS_Cmos
	mov		bl, al
	mov		al, 40h
	call	BS_Cmos
	shr		al, 4					; 40h bit 5 -> bit 1
	and		al, 2
	test	bl, 1					; 41h bit 0 clear -> bit 2
	jnz		.Lead
	or		al, 4
.Lead:
	shr		al, 1					; 0-3: 2-1-1-1, 2-2-2-2, 3-1-1-1, 3-2-2-2
	mov		ah, 7
	mul		ah
	add		ax, BS_Bursts
	mov		si, BS_Read
	call	BS_PrintSI
	xchg	si, ax
	mov		cx, 7
.Burst:
	cs lodsb
	call	BS_Char
	loop	.Burst
	mov		si, BS_Write
	call	BS_PrintSI
	mov		al, bl					; SRAM write: 41h bits 1, 6
	and		al, 42h
	mov		ah, 1
	jz		.Sram
	dec		ah
	cmp		al, 2
	je		.Sram
	mov		ah, 2
.Sram:
	mov		al, ah
	call	BS_Ws
	mov		si, BS_NewLineStr
.CacheEnd:
	call	BS_PrintSI

	mov		si, BS_FloppyA
	call	BS_PrintSI
	mov		al, 10h
	call	BS_Cmos
	mov		bl, al
	shr		al, 4
	call	BS_FloppyType
	mov		si, BS_FloppyB
	call	BS_PrintSI
	mov		al, bl
	and		al, 0Fh
	call	BS_FloppyType
	call	BS_NewLine

	mov		bx, 0C000h				; option ROMs, on 2K boundaries
.Scan:
	mov		es, bx
	cmp		WORD [es:0], 0AA55h
	jne		.Next2K
	movzx	cx, BYTE [es:2]			; 512-byte units
	jcxz	.Next2K
	mov		si, BS_Rom
	call	.Line
	shl		cx, 5					; paragraphs, up to the next 2K
	add		cx, 7Fh
	and		cx, ~7Fh
	add		bx, cx
	jnc		.Check
	ret
.Next2K:
	add		bx, 80h
.Check:
	cmp		bx, 0F000h
	jb		.Scan
	mov		si, BS_Bios				; and the BIOS itself
	mov		cx, 128
	; Fall to .Line

; SI = "ROM " or "BIOS ", BX = segment, CX = 512-byte units:
; "ROM C000h 32K, shadowed, write-protected"
.Line:
	call	BS_PrintSI
	mov		ax, bx
	push	cx
	mov		cx, 4
.Hex:
	rol		ax, 4
	push	ax
	and		al, 0Fh
	cmp		al, 10
	sbb		al, 69h
	das
	call	BS_Char
	pop		ax
	loop	.Hex
	pop		cx
	mov		al, 'h'
	call	BS_Char
	mov		al, ' '
	call	BS_Char
	movzx	eax, cx
	inc		ax
	shr		ax, 1
	call	BS_KB
	push	cx
	mov		cx, bx					; the bit for its first 16K
	sub		cx, 0C000h
	shr		cx, 10
	mov		al, 35h
	call	BS_Cmos
	mov		ah, al
	mov		al, 34h
	call	BS_Cmos
	mov		si, BS_NoShadow
	bt		ax, cx
	jnc		.Shadow
	mov		al, 37h
	call	BS_Cmos
	mov		ah, al
	mov		al, 36h
	call	BS_Cmos
	mov		si, BS_ShadowRW
	bt		ax, cx
	jnc		.Shadow
	mov		si, BS_ShadowWP
.Shadow:
	pop		cx
	jmp		BS_PrintSI

; EAX: in decimal, then "K" (keeps every register)
BS_KB:
	call	BS_Dec
	push	ax
	mov		al, 'K'
	call	BS_Char
	pop		ax
	ret

; EAX: in decimal (keeps every register)
BS_Dec:
	pushad
	xor		cx, cx
	mov		ebx, 10
.Div:
	xor		edx, edx
	div		ebx
	push	dx
	inc		cx
	test	eax, eax
	jnz		.Div
.Out:
	pop		ax
	call	BS_Digit
	loop	.Out
	popad
	ret

; AL = 0-3: "n WS"
BS_Ws:
	call	BS_Digit
	mov		si, BS_WsStr
	jmp		BS_PrintSI

BS_NewLine:
	mov		si, BS_NewLineStr
	jmp		BS_PrintSI

; AL = CMOS 10h nibble: the Storage page's name for it, without its padding
BS_FloppyType:
	cmp		al, 6
	jbe		.Known
	mov		al, 0
.Known:
	mov		ah, 9
	mul		ah
	add		ax, IdePage_Floppy
	xchg	si, ax
	mov		cx, 9
.Trim:
	mov		di, si
	add		di, cx
	cmp		BYTE [cs:di-1], ' '
	jne		.Char
	loop	.Trim
.Char:
	cs lodsb
	call	BS_Char
	loop	.Char
	ret

; AL = CMOS address: AL = its value. NMI stays masked; MR BIOS writes
; 0Dh to port 70h after this (A323h).
BS_Cmos:
	or		al, 80h
	out		70h, al
	out		0EBh, al				; a delay, as MR BIOS has
	in		al, 71h
	ret

BS_Memory:		PSTR	"Memory "
BS_Open:		PSTR	" ("
BS_BaseComma:	PSTR	" base, "
BS_ExtDram:		PSTR	{" extended)", 13, 10, "DRAM read "}
BS_Read:		PSTR	", read "
BS_Write:		PSTR	", write "
BS_WsStr:		PSTR	" WS"
BS_CacheStr:	PSTR	"Cache "
BS_NoneNl:		PSTR	{"none", 13, 10}
BS_Off:			PSTR	{", off", 13, 10}
BS_Bursts:		db		"2-1-1-12-2-2-23-1-1-13-2-2-2"
BS_NewLineStr:	PSTR	{13, 10}
BS_FloppyA:		PSTR	"Floppy A: "
BS_FloppyB:		PSTR	", B: "
BS_Rom:			PSTR	"ROM "
BS_Bios:		PSTR	"BIOS "
BS_NoShadow:	PSTR	{", not shadowed", 13, 10}
BS_ShadowWP:	PSTR	{", shadowed, write-protected", 13, 10}
BS_ShadowRW:	PSTR	{", shadowed, read/write", 13, 10}
