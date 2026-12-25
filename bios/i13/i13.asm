; i13.asm - the VLB Edition's own INT 13h for hard disks.
;
; Lean on purpose: 386+, polled PIO only (drive interrupts off), the two
; standard channels (1F0h, 170h), four drives. It gives the same
; geometry as XTIDE Universal BIOS r638 (which earlier builds used), so
; disks partitioned under either read the same:
;	translation Auto: NORMAL up to 1024 cylinders; above that LBA-assisted
;	  if the drive has LBA, else LARGE (revised ECHS: 16 heads -> 15 when
;	  8193+ cylinders); CHS, ECHS and LBA can be forced in setup
;	LBA-assisted: 63 sectors, heads 16/32/64/128/255 from the CHS sector
;	  count; the only mode with the extensions (41h-48h)
;	under 15,482,880 LBA sectors, P-cylinders are cut to fit the LBA count
; Commands are 28-bit unless the request needs 48 bits.
;
; The drive table is written once, at POST, and only read after that:
; nothing at run time writes to it (the status goes to the BDA, timeouts
; use the BIOS tick count). So it lives in the BIOS's own shadow copy, in
; I13_Table, when POST can write there: no base memory is taken. If it
; can't (shadow off or already write-protected), 1 KB is taken from the
; top of base memory and the table goes there.
;
; Copyright (C) 2026 Douglar. Part of the OPTi 495 VLB BIOS.
;
; This program is free software; you can redistribute it and/or modify
; it under the terms of the GNU General Public License as published by
; the Free Software Foundation; either version 2 of the License, or
; (at your option) any later version. It comes WITHOUT ANY WARRANTY;
; see the GNU General Public License (COPYING) for details.

I13_SIG			equ	'V5'		; V5: .bMhz, the bus clock (V4 had 0); V4: .wVlb2,
							; the secondary's timing (V3 had none)
I13_MAXBLOCK	equ	64			; sectors a DRQ block: 32 KB, so a block's
								; transfer never runs past a 64 KB offset
I13_TICKS		equ	18*10		; timeouts: 10 s
ID_BUF_SEG		equ	07C0h		; IDENTIFY buffer at POST (0:7C00h, free until the boot)

; A drive
struc DRV
	.wBase		resw	1		; 1F0h or 170h
	.bSel		resb	1		; A0h master, B0h slave
	.bFlags		resb	1		; DF_*
	.bBlock		resb	1		; sectors a DRQ block (1: no READ/WRITE MULTIPLE)
	.bShift		resb	1		; LARGE: L-cylinder shift
	.wLCyl		resw	1		; L-CHS (cylinders not cut to 1024)
	.bLHeads	resb	1
	.bLSpt		resb	1
	.wPCyl		resw	1		; P-CHS, as INITIALIZE DEVICE PARAMETERS sets it
	.bPHeads	resb	1
	.bPSpt		resb	1
	.dLba		resd	1		; LBA sectors (low 32 bits)
	.wLbaHi		resw	1		; and bits 32-47
	.bMode		resb	1		; translation: XM_*
	.bPad		resb	1
endstruc
DF_LBA			equ	1		; LBA addressing, the extensions
DF_LBA48		equ	2		; 48-bit commands when needed
DF_32			equ	4		; 32-bit data transfers
XM_AUTO			equ	0		; as setup stores them (CMOS drive byte bits 2-3)
XM_NORMAL		equ	1
XM_LARGE		equ	2
XM_LBA			equ	3
MR_CmosSum		equ	0E9CEh	; MR BIOS: AX = the CMOS copy's 10h-2Dh sum, high byte in AL (as at 2Eh)

; The table: at a paragraph, used through FS:0
struc I13T
	.wSig		resw	1
	.bCount		resb	1
	.b32		resb	1		; POST: bit 0, 32-bit allowed; then .bMhz
	.rgVlb		resw	3		; AX, DX, BX for VlbGlue_SetChipAndDrives
	.wVlb2		resw	1		; and EBX's high word: the secondary's (BH bit 4: set)
	.rgDrv		resb	4*DRV_size
endstruc
I13T.bMhz		equ	I13T.b32	; after POST: the VL-bus clock in MHz

; The caller's registers: ES, DS, FS, then PUSHAD, BP = SP
F_DI	equ	0
F_SI	equ	4
F_BX	equ	16
F_DX	equ	20
F_DL	equ	20
F_DH	equ	21
F_CX	equ	24
F_CL	equ	24
F_CH	equ	25
F_AX	equ	28
F_AL	equ	28
F_AH	equ	29
F_DS	equ	34
F_ES	equ	36
F_FLAGS	equ	42				; after IP, CS

; Locals, below BP: the task file for the next command
L_SC	equ	-1				; sector count
L_R3	equ	-2				; sector / LBA 0-7
L_R4	equ	-3				; cylinder low / LBA 8-15
L_R5	equ	-4				; cylinder high / LBA 16-23
L_R6	equ	-5				; drive and head / LBA 24-27
L_H3	equ	-6				; 48-bit: LBA 24-31
L_H4	equ	-7				; LBA 32-39
L_H5	equ	-8				; LBA 40-47
L_EXT	equ	-9				; 1: 48-bit command
L_DONE	equ	-10				; sectors transferred
L_BSEG	equ	-12				; the buffer: segment
L_BOFF	equ	-14				; and offset (a far pointer, as in a packet)
L_SIZE	equ	14

; The drive settings, as setup stores them in the CMOS copy (DS = 40h,
; CM_DRIVES + 4n, n = 0 primary master .. 3 secondary slave): a byte with
; the type (bits 0-1: 0 Auto, 1 User, 2 None), translation (bits 2-3:
; XM_*) and block (bits 4-7: 0 Auto, 1 off, 2-8 = 1, 2 .. 64 sectors),
; then 3 bytes of user CHS: cylinders (14 bits), heads - 1 (4), sectors (6).
; Type Auto: translation and block are Auto too (the page only shows what
; its ? read there).

SECTION .i13						; at I13_ORG (overlay.asm), a paragraph

I13_Base:

;--------------------------------------------------------------------
; I13_Post (POST 26h, from Hook_Post)
;	Finds the drives, builds the table, hooks INT 13h.
;	Parameters:
;		AX, DX, EBX: the VLB chip as VlbGlue_SetAndTestInAX set it (AL = FFh:
;				none), for VlbGlue_SetChipAndDrives after a reset
;		CL:		bit 0: 32-bit transfers allowed
;		DS:		40h (the CMOS copy's drive settings, CM_DRIVES)
;	Corrupts registers:
;		Nothing
;--------------------------------------------------------------------
I13_Post:
	pushf							; ticks run while we wait; the
	sti								; caller's IF back at the end
	pushad
	push	ds
	push	es
	push	fs
	push	gs
	sub		sp, I13T_size + L_SIZE
	mov		bp, sp
	add		bp, L_SIZE				; the table image at SS:BP, locals below
	push	BYTE 0
	pop		gs

	push	ss						; the image: zeros, then the settings
	pop		es
	mov		di, bp
	push	cx
	push	ax
	mov		cx, I13T_size
	xor		al, al
	rep stosb
	pop		ax
	pop		cx
	mov		WORD [bp+I13T.wSig], I13_SIG
	mov		[bp+I13T.b32], cl
	mov		[bp+I13T.rgVlb], ax
	mov		[bp+I13T.rgVlb+2], dx
	mov		[bp+I13T.rgVlb+4], ebx	; and .wVlb2
	mov		si, CM_DRIVES

	lea		di, [bp+I13T.rgDrv]		; SS:DI = the next DRV
	xor		cx, cx					; CL = position 0-3
.NextPosition:
	mov		al, POST_DRIVE
	or		al, cl
	out		80h, al
	push	cx
	push	si
	push	di
	call	I13_DetectDrive			; CF clear: a drive
	pop		di
	pop		si
	pop		cx
	jc		.NoDrive
	inc		BYTE [bp+I13T.bCount]
	add		di, DRV_size
.NoDrive:
	add		si, 4
	inc		cx
	cmp		cl, 4
	jb		.NextPosition
	call	VlbGlue_BusMhzToCL		; for VlbGlue_SetChipAndDrives after a reset
	mov		[bp+I13T.bMhz], cl

	mov		al, POST_TABLE
	out		80h, al
	mov		dx, 3F6h				; drive interrupts off: polled
	mov		al, 2
	out		dx, al
	mov		dl, 76h
	out		dx, al

	; The table into the BIOS's shadow copy if it takes it, else 1 KB
	; from the top of base memory.
	; OPTi 495 register 22h bit 7 set: F000h writes go to the shadow RAM,
	; reads to the ROM; clear: reads from the shadow, writes ignored (as
	; 86Box models it; MR BIOS sets it to copy itself at AF97h, clears it
	; at AB09h). So: copy with it set, put it back, then read back. If
	; F000h isn't shadowed, the read-back sees the ROM and fails.
	cli
	mov		al, 22h
	out		22h, al
	in		al, 24h
	mov		bl, al					; as it was
	mov		al, 22h
	out		22h, al
	mov		al, bl
	or		al, 80h
	out		24h, al
	mov		ax, cs
	add		ax, I13_TABLE_PARA
	call	I13_CopyTable
	mov		al, 22h
	out		22h, al
	mov		al, bl
	out		24h, al
	sti
	call	I13_CompareTable		; CF set: didn't take
	jnc		.Placed
	dec		WORD [gs:413h]
	mov		ax, [gs:413h]
	shl		ax, 6
	call	I13_CopyTable
	call	I13_CompareTable
.Placed:
	mov		al, [bp+I13T.bCount]
	add		[gs:475h], al			; the BDA's hard disk count

	; Windows 95's 32-bit IDE driver (ESDI_506) loads only if CMOS 12h
	; (drive types) has a drive 0 type, as MR BIOS's own setup left it;
	; ours leaves it 0, so Windows would stay in MS-DOS compatibility
	; mode. As XUB does: F0h there, with the checksum. In the CMOS copy
	; too, so setup saves it.
	test	al, al
	jz		.NoWin9x
	push	BYTE 40h
	pop		ds
	test	BYTE [CMOS_COPY+12h], 0F0h
	jnz		.NoWin9x
	or		BYTE [CMOS_COPY+12h], 0F0h
	call	MR_CmosSum				; AX = the 10h-2Dh sum, as stored
	mov		[CMOS_COPY+2Eh], ax
	mov		si, .Win9xRegs
	mov		cx, 3
	cli
.Win9xOut:
	cs lodsb						; 92h, AEh, AFh: NMI masked
	out		70h, al
	movzx	bx, al
	mov		al, [bx+CMOS_COPY-80h]
	out		71h, al
	loop	.Win9xOut
	mov		al, 0Dh					; NMI back on, as MR BIOS leaves it
	out		70h, al
	sti
.NoWin9x:

%ifndef I13_NOVEC
	cli								; INT 13h: ours, the floppy handler
	mov		WORD [gs:13h*4], I13_Entry	; for drives below 80h
	mov		[gs:13h*4+2], cs
	sti
%endif

	add		sp, I13T_size + L_SIZE
	pop		gs
	pop		fs
	pop		es
	pop		ds
	popad
	popf
	ret
.Win9xRegs:	db	92h, 0AEh, 0AFh

SECTION .names						; .i13 is full (POST only; not .page7,
									; whose page record must stay at 071Ah)
; AX = segment: the image to ES:0
I13_CopyTable:
	mov		es, ax
	push	ds
	push	ss
	pop		ds
	mov		si, bp
	xor		di, di
	mov		cx, I13T_size
	rep movsb
	pop		ds
	ret

; ES:0 read back against the image. CF set if it didn't take.
I13_CompareTable:
	push	ds
	push	ss
	pop		ds
	mov		si, bp
	xor		di, di
	mov		cx, I13T_size
	repe cmpsb
	pop		ds
	je		.Ret					; CF clear
	stc
.Ret:
	ret

SECTION .i13

;--------------------------------------------------------------------
; I13_DetectDrive
;	Parameters:
;		CL:		position: 0 primary master .. 3 secondary slave
;		DS:SI:	its settings in the CMOS copy (the byte, then the user CHS)
;		SS:DI:	its DRV
;		SS:BP:	the table image
;	Returns:
;		CF:		Clear: a drive; the DRV filled, the drive set up
;	Corrupts registers:
;		EAX, EBX, ECX, EDX, ESI, DI, ES
;--------------------------------------------------------------------
I13_DetectDrive:
	mov		bh, cl					; the position, for the POST code (IDENTIFY
									; leaves CX 0)
	mov		bl, [si]				; type, translation, block
	mov		al, bl
	and		al, 3
	cmp		al, 2					; None (3 isn't a type: None too)
	jae		.None
	test	al, al					; Auto: translation and block Auto too
	jnz		.Typed
	mov		bl, 0
.Typed:
	mov		ax, 1F0h
	cmp		cl, 2
	jb		.Primary
	mov		ax, 170h
.Primary:
	mov		[ss:di+DRV.wBase], ax
	mov		al, 0A0h
	test	cl, 1
	jz		.Master
	mov		al, 0B0h
.Master:
	mov		[ss:di+DRV.bSel], al
	call	I13_IdentifyToBuffer	; ES = buffer; CF set: no answer
	jnc		.Identified
	test	bl, 1					; no IDENTIFY: only a user CHS makes a drive
	jz		.None
	push	di						; an empty ID for it
	xor		di, di
	mov		cx, 256
	xor		ax, ax
	rep stosw
	pop		di
.Identified:
	test	bl, 1					; user CHS: into the ID, and no LBA
	jz		.NotUser
	mov		eax, [si+1]				; cylinders, heads - 1, sectors
	mov		edx, eax
	and		ax, 3FFFh
	mov		[es:1*2], ax
	shr		edx, 14
	mov		al, dl
	and		ax, 0Fh
	inc		ax
	mov		[es:3*2], ax
	shr		edx, 4
	mov		al, dl
	and		ax, 3Fh
	mov		[es:6*2], ax
	and		BYTE [es:49*2+1], ~2
	and		BYTE [es:83*2+1], ~4
.NotUser:
	cmp		WORD [es:1*2], 0		; no P-CHS: no drive
	je		.None
	cmp		BYTE [es:3*2], 0
	je		.None
	cmp		BYTE [es:6*2], 0
	je		.None

	mov		al, POST_SETUP
	or		al, bh
	out		80h, al
	call	I13_Geometry

	; Block size: none when off, else the largest power of 2 up to the
	; setting (Auto 128), I13_MAXBLOCK and the drive's own largest
	; (word 47) that SET MULTIPLE takes
	mov		BYTE [ss:di+DRV.bBlock], 1
	mov		al, bl
	shr		al, 4					; 0 Auto, 1 off, 2-8 = 1 << (n - 2)
	sub		al, 2
	jb		.AutoOrOff
	cmp		al, 6
	ja		.Auto					; not a size: as Auto
	mov		cl, al
	mov		al, 1
	shl		al, cl
	jmp		.Setting
.AutoOrOff:
	inc		al
	jz		.Block1					; off
.Auto:
	mov		al, 128
.Setting:
	cmp		al, I13_MAXBLOCK
	jbe		.NotOver
	mov		al, I13_MAXBLOCK
.NotOver:
	cmp		al, [es:47*2]
	jbe		.Pow
	mov		al, [es:47*2]
.Pow:
	movzx	cx, al
	bsr		cx, cx					; ZF: 0, no multiple
	jz		.Block1
	mov		al, 1
	shl		al, cl
.TryBlock:
	mov		[ss:di+DRV.bBlock], al
	push	ds
	push	ss
	pop		ds
	call	I13_SetMultiple			; CF set: refused
	pop		ds
	jnc		.Block1
	mov		al, [ss:di+DRV.bBlock]
	shr		al, 1
	jnz		.TryBlock
	mov		BYTE [ss:di+DRV.bBlock], 1
.Block1:

	push	ds
	push	ss
	pop		ds
	test	BYTE [bp+I13T.b32], 1
	jz		.Not32
	call	I13_Check32
.Not32:
	call	I13_InitDrive			; INITIALIZE DEVICE PARAMETERS, SET MULTIPLE
	pop		ds
	clc
	ret
.None:
	stc
	ret

;--------------------------------------------------------------------
; I13_IdentifyToBuffer
;	Parameters:
;		SS:DI:	the DRV (wBase, bSel)
;	Returns:
;		CF:		Clear: an ATA drive answered, its ID at ES:0
;		ES:		ID_BUF_SEG
;	Corrupts registers:
;		EAX, ECX, EDX
;--------------------------------------------------------------------
I13_IdentifyToBuffer:
	mov		ax, ID_BUF_SEG
	mov		es, ax
	mov		dx, [ss:di+DRV.wBase]
	add		dx, 7
	in		al, dx
	cmp		al, 0FFh				; nothing on the bus
	je		.No
	dec		dx
	mov		al, [ss:di+DRV.bSel]
	out		dx, al
	inc		dx
	call	I13_WaitNotBusy
	jc		.No
	call	Ide_Echo				; no phantom drives on an empty channel
	jc		.No
	mov		al, 0ECh				; IDENTIFY DEVICE
	out		dx, al
	call	I13_WaitNotBusy
	jc		.No
	test	al, 1					; ERR: no ATA drive (or ATAPI)
	jnz		.No
	test	al, 8					; DRQ: else nothing answered
	jz		.No
	push	di
	sub		dx, 7
	xor		di, di
	mov		cx, 256
	rep insw
	pop		di
	clc
	ret
.No:
	stc
	ret

;--------------------------------------------------------------------
; I13_Geometry: as XUB r638's (AtaGeometry.asm, CreateDPT.asm), from the ID
;	Parameters:
;		BL:		the drive's flags (bits 2-3: translation)
;		ES:0:	its ID (user CHS already in it)
;		SS:DI:	the DRV
;	Corrupts registers:
;		EAX, ECX, EDX, ESI
;--------------------------------------------------------------------
I13_Geometry:
	mov		ax, [es:1*2]			; P-CHS
	mov		cl, [es:3*2]
	mov		ch, [es:6*2]
	mov		[ss:di+DRV.wPCyl], ax
	mov		[ss:di+DRV.bPHeads], cl
	mov		[ss:di+DRV.bPSpt], ch
	mov		dl, bl
	shr		dl, 2
	and		dl, 3					; XM_*
	cmp		dl, XM_LBA
	je		.Assisted
	cmp		dl, XM_AUTO
	jne		.Echs
	cmp		ax, 1024				; Auto: NORMAL, LBA-assisted or LARGE
	jbe		.Echs
	test	BYTE [es:49*2+1], 2
	jnz		.Assisted

	; NORMAL: cylinders cut to 1024. Otherwise revised ECHS, then halve
	; cylinders and double heads until 1024 or fewer.
.Echs:
	cmp		dl, XM_NORMAL
	jne		.Revised
	cmp		ax, 1024
	jbe		.Shift
	mov		ax, 1024
	jmp		.Shift
.Revised:
	cmp		ax, 8193
	jb		.Shift
	cmp		cl, 16
	jb		.Shift
	push	cx						; 16 heads -> 15, cylinders x 16/15
	movzx	cx, cl
	mul		cx
	dec		cx
	div		cx
	pop		cx
	dec		cx
.Shift:
	xor		dh, dh					; DH = shift
	mov		dl, XM_NORMAL
.Halve:
	cmp		ax, 1024
	jbe		.EchsDone
	cmp		cl, 128					; no more than 240 heads (XUB r638 went on
	jb		.Double					; to 480, kept as 224: ECHS forced on a
	mov		ax, 1024				; drive over 7.4 GiB); the rest is lost
	jmp		.EchsDone
.Double:
	shr		ax, 1
	shl		cl, 1
	inc		dh
	mov		dl, XM_LARGE
	jmp		.Halve
.EchsDone:
	mov		[ss:di+DRV.wLCyl], ax
	mov		[ss:di+DRV.bLHeads], cl
	mov		[ss:di+DRV.bLSpt], ch
	mov		[ss:di+DRV.bShift], dh
	mov		[ss:di+DRV.bMode], dl
	cmp		dl, XM_LARGE			; LARGE on 8193+ cylinders: 15 P-heads too
	jne		.Ret
	cmp		WORD [ss:di+DRV.wPCyl], 8193
	jb		.Ret
	cmp		BYTE [ss:di+DRV.bPHeads], 16
	jb		.Ret
	dec		BYTE [ss:di+DRV.bPHeads]
.Ret:
	ret

	; LBA-assisted, from the CHS sector count
.Assisted:
	movzx	eax, ax
	movzx	edx, cl
	imul	eax, edx
	movzx	edx, ch
	imul	eax, edx				; C x H x S
	xor		edx, edx
	mov		ecx, 63
	div		ecx						; EAX = cylinders at 1 head
	push	eax
	dec		eax
	shr		eax, 10
	inc		eax						; heads for 1024 cylinders
	mov		ecx, 16
.Heads:
	cmp		eax, ecx
	jbe		.HeadsDone
	shl		ecx, 1
	cmp		ecx, 256
	jb		.Heads
	dec		ecx						; 255
.HeadsDone:
	pop		eax
	xor		edx, edx
	div		ecx
	mov		[ss:di+DRV.wLCyl], ax
	mov		[ss:di+DRV.bLHeads], cl
	mov		BYTE [ss:di+DRV.bLSpt], 63
	mov		BYTE [ss:di+DRV.bShift], 0
	mov		BYTE [ss:di+DRV.bMode], XM_LBA
	or		BYTE [ss:di+DRV.bFlags], DF_LBA

	; The LBA count: 48-bit, if the drive has it, over 15482880; else
	; P-cylinders cut to fit the count, and the count to match them
	mov		eax, [es:60*2]
	xor		dx, dx
	test	BYTE [es:83*2+1], 4
	jz		.Lba28
	mov		eax, [es:100*2]
	mov		dx, [es:102*2]
.Lba28:
	test	dx, dx
	jnz		.Big
	cmp		eax, 15482880
	ja		.Big
	movzx	ecx, BYTE [ss:di+DRV.bPHeads]
	movzx	esi, BYTE [ss:di+DRV.bPSpt]
	imul	ecx, esi
	xor		edx, edx
	div		ecx
	mov		[ss:di+DRV.wPCyl], ax
	imul	eax, ecx
	xor		dx, dx
	jmp		.Store
.Big:
	test	BYTE [es:83*2+1], 4
	jz		.Store
	or		BYTE [ss:di+DRV.bFlags], DF_LBA48
.Store:
	mov		[ss:di+DRV.dLba], eax
	mov		[ss:di+DRV.wLbaHi], dx
	ret

;--------------------------------------------------------------------
; I13_Check32: DF_32 if the data port really is 32-bit: MR BIOS's own
; check, as XUB's: 33h then CCh to the sector count, then a dword from
; the data port. A port that splits it into two 16-bit reads shows the
; sector count in the upper word.
; Not on the primary channel: the safety test (VlbGlue_SetAndTestInAX)
; has read a whole IDENTIFY there 32-bit and compared it with the 16-bit
; one, and this check's data-port read with no command running wedged the
; HT-6560A (Douglar's POST card, 2026-12-09: POST stopped right after it).
; Never on the W83759A's secondary (I13_Check32Port): this check passed it,
; but 32-bit writes there lost a data bit.
;	Parameters:
;		DS:DI:	the DRV
;	Corrupts registers:
;		EAX, CX, DX
;--------------------------------------------------------------------
I13_Check32:
	call	I13_Check32Port			; ZF: 1F0h, the safety test checked it
	je		.Is32					; (W83759A secondary: returns, 16-bit)
	mov		cl, 33h
.Try:
	add		dx, 2
	mov		al, cl
	out		dx, al
	sub		dx, 2
	in		eax, dx
	shr		eax, 16
	cmp		al, cl
	je		.Ret					; split: 16-bit
	not		cl
	cmp		cl, 33h
	jne		.Try
.Is32:
	or		BYTE [di+DRV.bFlags], DF_32
.Ret:
	ret

;====================================================================
; Run time. FS:0 = the table, FS:DI = the drive's DRV, DS = the caller's
;====================================================================

;--------------------------------------------------------------------
; I13_Entry: the INT 13h vector
;--------------------------------------------------------------------
I13_Entry:
%ifdef I13_DEBUG
	push	ax
	mov		al, '*'
	call	I13_DebugChar
	pop		ax
%endif
	cmp		dl, 80h
	jae		.Ours
	jmp		FLOPPY_INT13			; floppies: MR BIOS's handler, as before
.Ours:
	sti
	cld
	push	es
	push	ds
	push	fs
	pushad
	mov		bp, sp
	sub		sp, L_SIZE
%ifdef I13_DEBUG
	mov		al, '['
	call	I13_DebugChar
	mov		al, [bp+F_AH]
	call	I13_DebugHex
	mov		al, [bp+F_DL]
	call	I13_DebugHex
%endif
	call	I13_TableToFS			; (none found: an empty one)
	mov		bl, dl
	sub		bl, 80h					; BL = drive index
	mov		ah, [bp+F_AH]
	test	ah, ah
	jz		I13_Fn00
	cmp		ah, 08h
	je		I13_Fn08
	cmp		ah, 15h
	je		I13_Fn15
	cmp		bl, [fs:I13T.bCount]
	jae		I13_RetBadCmd			; not ours
	mov		ax, [bp+F_BX]			; the buffer, for 02h-04h (42h-44h: the
	mov		[bp+L_BOFF], ax			; packet's, in I13_Packet)
	mov		ax, [bp+F_ES]
	mov		[bp+L_BSEG], ax
	mov		ah, [bp+F_AH]			; the function again
	movzx	di, bl
	imul	di, DRV_size
	add		di, I13T.rgDrv
	movzx	bx, ah
	cmp		ah, 15h
	jb		.Old
	sub		bl, 41h
	jb		I13_RetBadCmd
	cmp		bl, 48h-41h
	ja		I13_RetBadCmd
	test	BYTE [fs:di+DRV.bFlags], DF_LBA	; the extensions: LBA-assisted only
	jz		I13_RetBadCmd
	add		bl, 15h
.Old:
	add		bx, bx
	jmp		[cs:I13_Jump+bx]

I13_Jump:
	dw	I13_Fn00, I13_Fn01, I13_Fn02, I13_Fn03, I13_Fn04, I13_RetBadCmd	; 00-05
	dw	I13_RetBadCmd, I13_RetBadCmd, I13_Fn08, I13_Fn09, I13_RetBadCmd	; 06-0A
	dw	I13_RetBadCmd, I13_RetOk, I13_Fn09, I13_RetBadCmd, I13_RetBadCmd	; 0B-0F
	dw	I13_Fn10, I13_Fn11, I13_RetBadCmd, I13_RetBadCmd, I13_Fn10			; 10-14
	dw	I13_Fn41, I13_Fn42, I13_Fn43, I13_Fn44, I13_RetBadCmd, I13_RetBadCmd	; 41-46
	dw	I13_RetOk, I13_Fn48												; 47-48

;--------------------------------------------------------------------
; The returns. AH = status: to the BDA (40:74h), the caller's AH and CF.
;--------------------------------------------------------------------
I13_RetBadCmd:
	mov		ah, 01h
	jmp		I13_RetAH
I13_RetOk:
	xor		ah, ah
I13_RetAH:
	push	BYTE 0
	pop		ds
	mov		[474h], ah
	or		BYTE [492h], 4			; disk activity for MR BIOS's power
									; management (its own INT 13h and IRQ 14
									; handler did this; without it the doze
									; timer ran out in Win98 Setup)
I13_RetAHnoBda:
	mov		[bp+F_AH], ah
	and		BYTE [bp+F_FLAGS], ~1
	test	ah, ah
	jz		.Out
	or		BYTE [bp+F_FLAGS], 1
.Out:
	or		BYTE [bp+F_FLAGS+1], 2	; IF on, as XUB does: some callers count
									; on INT 13h to turn interrupts back on
%ifdef I13_DEBUG
	mov		al, [bp+F_AH]
	call	I13_DebugHex
	mov		al, ']'
	call	I13_DebugChar
%endif
	mov		sp, bp
	popad
	pop		fs
	pop		ds
	pop		es
	iret

; With the transfer count in AL too (02h-04h)
I13_RetAHcount:
	mov		al, [bp+L_DONE]
	mov		[bp+F_AL], al
	jmp		I13_RetAH

;--------------------------------------------------------------------
; FS = the table's segment: in the BIOS's shadow copy, else the 1 KB
; taken from base memory (looked for from the top of base memory up, as
; more may have been taken since), else an empty one: no drives.
;	Corrupts registers:
;		AX
;--------------------------------------------------------------------
I13_TableToFS:
	mov		ax, cs
	add		ax, I13_TABLE_PARA
	mov		fs, ax
	cmp		WORD [fs:I13T.wSig], I13_SIG
	je		.Ret
	push	BYTE 0
	pop		fs
	mov		ax, [fs:413h]
	shl		ax, 6
.Look:
	cmp		ax, 0A000h
	jae		.None
	mov		fs, ax
	cmp		WORD [fs:I13T.wSig], I13_SIG
	je		.Ret
	add		ax, 64
	jmp		.Look
.None:
	mov		ax, cs
	add		ax, I13_EMPTY_PARA
	mov		fs, ax
.Ret:
	ret

;--------------------------------------------------------------------
; 00h reset: the floppies (as an AT BIOS does), then both channels
; (SRST), the VLB chip and every drive again
;--------------------------------------------------------------------
I13_Fn00:
	xor		ax, ax					; the floppy controller
	xor		dl, dl
	pushf							; an INT: flags, then the far call
	call	0F000h:FLOPPY_INT13
	cmp		BYTE [fs:I13T.bCount], 0
	je		I13_RetOk
	mov		dx, 3F6h
	call	I13_Srst
	mov		dx, 376h
	call	I13_Srst
	mov		ax, [fs:I13T.rgVlb]		; the chip, as POST set it
	cmp		al, 0FFh
	je		.NoChip
	mov		dx, [fs:I13T.rgVlb+2]
	mov		ebx, [fs:I13T.rgVlb+4]	; and .wVlb2
	mov		cl, [fs:I13T.bMhz]
	call	VlbGlue_SetChipAndDrives
.NoChip:
	mov		di, I13T.rgDrv
	movzx	cx, BYTE [fs:I13T.bCount]
.Drive:
	push	cx
	push	ds
	push	fs
	pop		ds
	call	I13_InitDrive
	pop		ds
	pop		cx
	add		di, DRV_size
	loop	.Drive
	jmp		I13_RetOk

; DX = device control: SRST, if anything's on the channel
I13_Srst:
	push	dx
	sub		dx, 1FFh				; status
	in		al, dx
	pop		dx
	cmp		al, 0FFh
	je		.Ret
	mov		al, 6					; SRST, nIEN
	out		dx, al
	call	I13_Wait400
	call	I13_Wait400
	mov		al, 2					; nIEN
	out		dx, al
	sub		dx, 1FFh
	call	I13_WaitNotBusy
.Ret:
	ret

;--------------------------------------------------------------------
; 01h status: the last one, and clear it
;--------------------------------------------------------------------
I13_Fn01:
	push	BYTE 0
	pop		ds
	mov		ah, [474h]
	mov		BYTE [474h], 0
	jmp		I13_RetAHnoBda

;--------------------------------------------------------------------
; 08h parameters: L-CHS, cylinders cut to 1024; DL = the drive count: the
; BDA's (40:75h), which counts another BIOS's drives too
;--------------------------------------------------------------------
I13_Fn08:
	push	BYTE 0
	pop		ds
	mov		al, [475h]
	mov		[bp+F_DL], al
	cmp		bl, [fs:I13T.bCount]
	jae		.NotOurs
	movzx	di, bl
	imul	di, DRV_size
	add		di, I13T.rgDrv
	call	I13_GetLchsToAXCLCH
	dec		ax						; last cylinder, head
	dec		cl
	mov		[bp+F_DH], cl
	xchg	al, ah					; CH = cylinder 0-7, CL 6-7 = bits 8-9
	shl		al, 6
	or		al, ch
	mov		[bp+F_CX], ax
	mov		BYTE [bp+F_AL], 0
	jmp		I13_RetOk
.NotOurs:
	mov		WORD [bp+F_CX], 0
	mov		BYTE [bp+F_DH], 0
	mov		ah, 07h					; no such drive
	jmp		I13_RetAH

; FS:DI = DRV: AX = L-cylinders (at most 1024), CL = heads, CH = sectors
I13_GetLchsToAXCLCH:
	mov		ax, [fs:di+DRV.wLCyl]
	cmp		ax, 1024
	jbe		.Cyl
	mov		ax, 1024
.Cyl:
	mov		cl, [fs:di+DRV.bLHeads]
	mov		ch, [fs:di+DRV.bLSpt]
	ret

;--------------------------------------------------------------------
; 15h type: 3 and the L-CHS sector count, as 08h gives it; 0, no drive
;--------------------------------------------------------------------
I13_Fn15:
	cmp		bl, [fs:I13T.bCount]
	jb		.Ours
	xor		ah, ah					; no drive, CF clear
	mov		[bp+F_AH], ah
	and		BYTE [bp+F_FLAGS], ~1
	jmp		I13_RetAHnoBda.Out
.Ours:
	movzx	di, bl
	imul	di, DRV_size
	add		di, I13T.rgDrv
	call	I13_GetLchsToAXCLCH
	movzx	eax, ax
	movzx	edx, cl
	imul	eax, edx
	movzx	edx, ch
	imul	eax, edx
	mov		[bp+F_DX], ax			; CX:DX
	shr		eax, 16
	mov		[bp+F_CX], ax
	push	BYTE 0
	pop		ds
	mov		BYTE [474h], 0
	mov		BYTE [bp+F_AH], 3
	and		BYTE [bp+F_FLAGS], ~1
	jmp		I13_RetAHnoBda.Out

;--------------------------------------------------------------------
; 09h, 0Dh: set the drive up again
;--------------------------------------------------------------------
I13_Fn09:
	push	fs
	pop		ds
	call	I13_InitDrive
	jmp		I13_RetAH

;--------------------------------------------------------------------
; 10h, 14h: ready? 11h: recalibrate (and the same answer)
;--------------------------------------------------------------------
I13_Fn11:
	call	I13_SelectDrive
	jc		I13_RetAH
	mov		al, 10h					; RECALIBRATE: a drive without it aborts,
	out		dx, al					; which is fine
	call	I13_WaitNotBusy
	jc		I13_RetAH
I13_Fn10:
	call	I13_SelectDrive
	jc		I13_RetAH
	mov		ah, 0AAh				; not ready
	test	al, 40h					; DRDY
	jz		I13_RetAH
	jmp		I13_RetOk

;--------------------------------------------------------------------
; 02h read, 03h write, 04h verify: L-CHS in CX, DH; AL sectors; ES:BX
;--------------------------------------------------------------------
I13_Fn02:
	call	I13_OldAddress
	jc		I13_RetAH
	call	I13_Read
	jmp		I13_RetAHcount
I13_Fn03:
	call	I13_OldAddress
	jc		I13_RetAH
	call	I13_Write
	jmp		I13_RetAHcount
I13_Fn04:
	call	I13_OldAddress
	jc		I13_RetAH
	call	I13_Verify
	jmp		I13_RetAHcount

; The task file from CX, DH, AL. CF set (AH) if they're out of range.
I13_OldAddress:
	mov		BYTE [bp+L_DONE], 0
	mov		al, [bp+F_AL]
	mov		ah, 01h
	test	al, al
	jz		.Bad
	mov		[bp+L_SC], al
	mov		cx, [bp+F_CX]
	movzx	esi, cl					; ESI = sector, 1-63
	and		si, 3Fh
	mov		ah, 04h
	jz		.Bad
	shr		cl, 6
	xchg	cl, ch					; CX = cylinder
	movzx	ebx, BYTE [bp+F_DH]		; EBX = head
	cmp		bl, [fs:di+DRV.bLHeads]
	jae		.Bad
	movzx	eax, BYTE [fs:di+DRV.bLSpt]
	cmp		esi, eax
	ja		.Bad
	mov		al, [fs:di+DRV.bMode]
	cmp		al, XM_LBA
	je		.Lba
	cmp		al, XM_LARGE
	jne		.Chs
	movzx	ax, bl					; LARGE: P-cyl = (L-cyl << shift) + L-head / P-heads
	div		BYTE [fs:di+DRV.bPHeads]
	mov		bl, ah					; P-head
	movzx	ax, al
	push	cx
	mov		dx, cx
	mov		cl, [fs:di+DRV.bShift]
	shl		dx, cl
	pop		cx
	add		ax, dx
	xchg	cx, ax
.Chs:
	mov		ax, si
	mov		[bp+L_R3], al			; sector
	mov		[bp+L_R4], cl			; cylinder
	mov		[bp+L_R5], ch
	mov		al, [fs:di+DRV.bSel]
	or		al, bl
	mov		[bp+L_R6], al
	mov		BYTE [bp+L_EXT], 0
	clc
	ret
.Lba:
	movzx	eax, cx					; (C x heads + H) x 63 + S - 1
	movzx	edx, BYTE [fs:di+DRV.bLHeads]
	imul	eax, edx
	add		eax, ebx
	imul	eax, eax, 63
	lea		eax, [eax+esi-1]
	xor		dx, dx
	jmp		I13_LbaToTaskFile
.Bad:
	stc
	ret

; DX:EAX = LBA, [bp+L_SC] = count: the task file, 28-bit if it fits
I13_LbaToTaskFile:
	mov		[bp+L_R3], al
	mov		[bp+L_R4], ah
	mov		[bp+L_H4], dl
	mov		[bp+L_H5], dh
	mov		ecx, eax
	shr		ecx, 16
	mov		[bp+L_R5], cl
	mov		[bp+L_H3], ch
	mov		BYTE [bp+L_EXT], 0
	test	dx, dx
	jnz		.Ext
	movzx	ecx, BYTE [bp+L_SC]		; 28-bit if the last sector is under 2^28
	dec		ecx
	add		ecx, eax
	jc		.Ext
	cmp		ecx, 0FFFFFFFh
	ja		.Ext
	shr		eax, 24
	or		al, 40h					; LBA
	or		al, [fs:di+DRV.bSel]
	mov		[bp+L_R6], al
	clc
	ret
.Ext:
	test	BYTE [fs:di+DRV.bFlags], DF_LBA48
	mov		ah, 04h					; past what the drive can address
	jz		.No
	mov		BYTE [bp+L_EXT], 1
	mov		al, [fs:di+DRV.bSel]
	or		al, 40h
	mov		[bp+L_R6], al
	clc
	ret
.No:
	stc
	ret

;--------------------------------------------------------------------
; 41h check extensions: EDD 1.1, the fixed-disk access subset
;--------------------------------------------------------------------
I13_Fn41:
	cmp		WORD [bp+F_BX], 55AAh
	jne		I13_RetBadCmd
	mov		WORD [bp+F_BX], 0AA55h
	mov		WORD [bp+F_CX], 1
	mov		ah, 21h
	mov		[bp+F_AH], ah
	and		BYTE [bp+F_FLAGS], ~1
	jmp		I13_RetAHnoBda.Out

;--------------------------------------------------------------------
; 42h read, 43h write, 44h verify: the packet at DS:SI
;--------------------------------------------------------------------
I13_Fn42:
	call	I13_Packet
	jc		I13_RetAH
	call	I13_Read
	jmp		I13_PacketDone
I13_Fn43:
	call	I13_Packet
	jc		I13_RetAH
	call	I13_Write
	jmp		I13_PacketDone
I13_Fn44:
	call	I13_Packet
	jc		I13_RetAH
	call	I13_Verify
I13_PacketDone:
	mov		ds, [bp+F_DS]			; the count done back to the packet
	mov		si, [bp+F_SI]
	movzx	bx, BYTE [bp+L_DONE]
	mov		[si+2], bx
	jmp		I13_RetAH

; The task file and buffer from the packet. CF set (AH) if it's bad.
I13_Packet:
	mov		BYTE [bp+L_DONE], 0
	mov		ds, [bp+F_DS]
	mov		si, [bp+F_SI]
	mov		ah, 01h
	cmp		BYTE [si], 10h
	jb		.Bad
	mov		ax, [si+2]
	test	ax, ax
	jz		.Zero
	cmp		ax, 127
	mov		ah, 01h
	ja		.Bad
	mov		[bp+L_SC], al
	mov		eax, [si+4]				; the buffer
	cmp		eax, 0FFFFFFFFh			; a 64-bit address: not supported
	je		.Bad
	mov		[bp+L_BOFF], eax		; offset, then segment (L_BSEG)
	mov		eax, [si+8]
	mov		dx, [si+12]
	cmp		WORD [si+14], 0
	jne		.Range
	jmp		I13_LbaToTaskFile
.Zero:
	xor		ah, ah					; nothing to do: done
	stc
	ret
.Range:
	mov		ah, 04h
.Bad:
	stc
	ret

;--------------------------------------------------------------------
; 48h drive parameters, as XUB's: 1Ah bytes, or 1Eh with no DPTE
;--------------------------------------------------------------------
I13_Fn48:
	mov		ds, [bp+F_DS]
	mov		si, [bp+F_SI]
	mov		cx, [si]
	mov		ah, 01h
	cmp		cx, 1Ah
	jb		I13_RetAH
	mov		WORD [si], 1Ah
	cmp		cx, 1Eh
	jb		.NoDpte
	mov		WORD [si], 1Eh
	mov		DWORD [si+1Ah], 0FFFFFFFFh
.NoDpte:
	mov		WORD [si+2], 1			; DMA boundary errors handled
	mov		eax, [fs:di+DRV.dLba]
	mov		[si+10h], eax
	movzx	eax, WORD [fs:di+DRV.wLbaHi]
	mov		[si+14h], eax
	mov		WORD [si+18h], 512
	cmp		DWORD [fs:di+DRV.dLba], 15482880	; small enough: CHS valid
	ja		.Chs
	cmp		WORD [fs:di+DRV.wLbaHi], 0
	jne		.Chs
	or		BYTE [si+2], 2
.Chs:
	movzx	eax, WORD [fs:di+DRV.wPCyl]
	mov		[si+4], eax
	movzx	eax, BYTE [fs:di+DRV.bPHeads]
	mov		[si+8], eax
	mov		al, [fs:di+DRV.bPSpt]
	mov		[si+0Ch], eax
	jmp		I13_RetOk

;====================================================================
; Transfers
;====================================================================

; BX = the DRV from here on; the buffer for the next block (L_BSEG:L_BOFF
; plus what's done) as ES:DI and DS:SI, with an offset under 16, so no
; block runs past a 64 KB offset. A buffer in the HMA (at or above
; FFFF0h, segment FFFFh with A20 on: DOS=HIGH, Windows' standard mode)
; stays FFFFh:offset: worked out from the paragraph alone, its segment
; would wrap past FFFFh and the data would land in the interrupt table.
; ZF set when all is done.
;	Corrupts registers:
;		EAX, ECX
I13_Buffer:
	mov		bx, di
I13_NextBlock:
	movzx	eax, WORD [bp+L_BSEG]
	shl		eax, 4
	movzx	ecx, WORD [bp+L_BOFF]
	add		eax, ecx
	movzx	ecx, BYTE [bp+L_DONE]
	shl		ecx, 9					; 512 bytes a sector
	add		eax, ecx				; EAX = the next sector's address
	cmp		eax, 0FFFF0h
	jb		.Low
	sub		eax, 0FFFF0h			; the HMA: FFFFh, the rest as offset
	mov		di, ax
	mov		ax, 0FFFFh
	jmp		short .Set
.Low:
	mov		di, ax
	and		di, 0Fh
	shr		eax, 4
.Set:
	mov		es, ax
	mov		ds, ax
	mov		si, di
	mov		al, [bp+L_DONE]
	cmp		al, [bp+L_SC]
	ret

; The command for a read (AL = 0), write (AL = 1) or verify (AL = 2):
; READ/WRITE MULTIPLE when blocks, their EXT forms for 48-bit
I13_Command:
	movzx	bx, al
	cmp		BYTE [fs:di+DRV.bBlock], 1
	jbe		.Single
	add		bx, 3
.Single:
	cmp		BYTE [bp+L_EXT], 0
	je		.Got
	add		bx, 6
.Got:
	mov		al, [cs:bx+.Cmds]
	ret
.Cmds:
	db	20h, 30h, 40h, 0C4h, 0C5h, 40h		; 28-bit
	db	24h, 34h, 42h, 29h, 39h, 42h		; 48-bit

; Issues the command in AL from the task file. DX = status on return.
; CF set (AH) if the drive doesn't take it.
I13_Issue:
	push	ax
	call	I13_SelectDrive			; with L_R6
	pop		ax
	jc		.Ret
	push	ax
	mov		dx, [fs:di+DRV.wBase]
	inc		dx
	inc		dx						; sector count
	cmp		BYTE [bp+L_EXT], 0
	je		.Low
	xor		al, al					; 48-bit: the high bytes first
	out		dx, al
	inc		dx
	mov		al, [bp+L_H3]
	out		dx, al
	inc		dx
	mov		al, [bp+L_H4]
	out		dx, al
	inc		dx
	mov		al, [bp+L_H5]
	out		dx, al
	sub		dx, 3
.Low:
	mov		al, [bp+L_SC]
	out		dx, al
	inc		dx
	mov		al, [bp+L_R3]
	out		dx, al
	inc		dx
	mov		al, [bp+L_R4]
	out		dx, al
	inc		dx
	mov		al, [bp+L_R5]
	out		dx, al
	add		dx, 2
	pop		ax
	out		dx, al
	clc
.Ret:
	ret

; Selects the drive (L_R6, or just the drive for 10h/11h), waits for it.
; DX = status, AL = status. CF set (AH) on a timeout.
I13_SelectDrive:
	mov		dx, [fs:di+DRV.wBase]
	add		dx, 6
	mov		al, [bp+L_R6]
	cmp		BYTE [bp+F_AH], 10h		; 10h, 11h, 14h: no task file
	jb		.Out
	cmp		BYTE [bp+F_AH], 14h
	ja		.Out
	mov		al, [fs:di+DRV.bSel]
.Out:
	out		dx, al
	inc		dx
	jmp		I13_WaitNotBusy

I13_Read:
	xor		al, al
	call	I13_Command
	call	I13_Issue
	jc		.Ret
	push	di
	call	I13_Buffer				; FS:BX = DRV, ES:DI = buffer
.Block:
	call	I13_WaitDrq
	jc		.Done
	call	I13_BlockCountToCX		; CX = sectors this block
	add		[bp+L_DONE], cl
	sub		dx, 7
	test	BYTE [fs:bx+DRV.bFlags], DF_32
	jnz		.Dwords
	shl		cx, 8
	rep insw
	jmp		.Moved
.Dwords:
	shl		cx, 7
	rep insd
.Moved:
	add		dx, 7
	call	I13_NextBlock
	jnz		.Block
	call	I13_WaitNotBusy			; the end: an error after the data?
	jc		.Done
	call	I13_CheckErr
.Done:
	pop		di
.Ret:
	ret

I13_Write:
	mov		al, 1
	call	I13_Command
	call	I13_Issue
	jc		.Ret
	push	di
	call	I13_Buffer				; DS:SI = buffer
.Block:
	call	I13_WaitDrq
	jc		.Done
	call	I13_BlockCountToCX
	sub		dx, 7
	test	BYTE [fs:bx+DRV.bFlags], DF_32
	jnz		.Dwords
	shl		cx, 8
	rep outsw
	jmp		.Moved
.Dwords:
	shl		cx, 7
	rep outsd
.Moved:
	add		dx, 7
	call	I13_BlockCountToCX
	add		[bp+L_DONE], cl			; counted once written
	call	I13_NextBlock
	jnz		.Block
	call	I13_WaitNotBusy			; the drive writes the last block
	jc		.Done
	call	I13_CheckErr
.Done:
	pop		di
.Ret:
	ret

I13_Verify:
	mov		al, 2
	call	I13_Command
	call	I13_Issue
	jc		.Ret
	call	I13_WaitNotBusy
	jc		.Ret
	call	I13_CheckErr
	jc		.Ret
	mov		al, [bp+L_SC]
	mov		[bp+L_DONE], al
.Ret:
	ret

; CX = the sectors in this block: the block size, or what's left
I13_BlockCountToCX:
	movzx	cx, BYTE [bp+L_SC]
	sub		cl, [bp+L_DONE]
	cmp		cl, [fs:bx+DRV.bBlock]
	jbe		.Ret
	mov		cl, [fs:bx+DRV.bBlock]
.Ret:
	ret

; DX = status: waits for DRQ. CF set (AH) on an error or timeout.
I13_WaitDrq:
	call	I13_WaitNotBusy
	jc		.Ret
	test	al, 21h					; ERR, DF
	jnz		I13_CheckErr
	test	al, 8
	jnz		.Ret					; CF clear
	mov		ah, 0E0h				; no DRQ
	stc
.Ret:
	ret

; AL = status, DX = status port: CF set and AH = the INT 13h error, if
; the status shows one
I13_CheckErr:
	test	al, 20h					; DF
	mov		ah, 0CCh				; write fault
	jnz		.Err
	test	al, 1
	jz		.Clear
	sub		dx, 6
	in		al, dx					; the error register
	add		dx, 6
	mov		ah, 10h					; UNC: uncorrectable
	test	al, 40h
	jnz		.Err
	mov		ah, 04h					; IDNF: sector not found
	test	al, 10h
	jnz		.Err
	mov		ah, 0Ah					; BBK: bad sector
	test	al, 80h
	jnz		.Err
	mov		ah, 02h					; AMNF: address mark
	test	al, 1
	jnz		.Err
	mov		ah, 40h					; TK0NF: seek failed
	test	al, 2
	jnz		.Err
	mov		ah, 01h					; ABRT and others
.Err:
	stc
	ret
.Clear:
	xor		ah, ah					; no error: AH = 0, CF clear
	ret

; DX = status: waits for BSY to clear. AL = status. CF set, AH = 80h on
; a timeout (I13_TICKS of the BIOS tick count). Interrupts must be on.
I13_WaitNotBusy:
	push	ecx
	push	esi
	push	ds
	push	BYTE 0
	pop		ds
	mov		esi, [46Ch]
.Poll:
	in		al, dx
	test	al, 80h
	jz		.Ok						; CF clear
	mov		ecx, [46Ch]
	sub		ecx, esi
	jns		.Count
	mov		esi, [46Ch]				; midnight: count again
	jmp		.Poll
.Count:
	cmp		ecx, I13_TICKS
	jb		.Poll
	mov		ah, 80h
	stc
.Ok:
	pop		ds
	pop		esi
	pop		ecx
	ret

%ifdef I13_DEBUG
I13_DebugHex:
	push	ax
	shr		al, 4
	call	.Nib
	pop		ax
.Nib:
	and		al, 0Fh
	add		al, '0'
	cmp		al, '9'
	jbe		I13_DebugChar
	add		al, 7
I13_DebugChar:
	pushad
	mov		ah, 0Eh
	mov		bx, 7
	int		10h
	popad
	ret
%endif

; About 400 ns: four status reads
I13_Wait400:
	push	ax
	in		al, dx
	in		al, dx
	in		al, dx
	in		al, dx
	pop		ax
	ret

;--------------------------------------------------------------------
; I13_InitDrive: INITIALIZE DEVICE PARAMETERS (the P-CHS), then SET
; MULTIPLE with its block size. Errors are left: a drive that doesn't
; know a command aborts it.
;	Parameters:
;		DS:DI:	the DRV
;	Returns:
;		AH:		0, or 80h if the drive didn't come out of BSY
;	Corrupts registers:
;		EAX, DX
;--------------------------------------------------------------------
I13_InitDrive:
	mov		dx, [di+DRV.wBase]
	add		dx, 6
	mov		al, [di+DRV.bPHeads]
	dec		al
	or		al, [di+DRV.bSel]
	out		dx, al
	inc		dx
	call	I13_WaitNotBusy
	jc		.Ret
	sub		dx, 5
	mov		al, [di+DRV.bPSpt]
	out		dx, al
	add		dx, 5
	mov		al, 91h					; INITIALIZE DEVICE PARAMETERS
	out		dx, al
	call	I13_Wait400
	call	I13_WaitNotBusy
	jc		.Ret
	call	I13_SetMultiple
	xor		ah, ah
	clc
.Ret:
	ret

; SET MULTIPLE with DS:DI's block size (none for 1). CF set if refused.
I13_SetMultiple:
	cmp		BYTE [di+DRV.bBlock], 1
	jbe		.Ret					; CF clear (1) or set (0: never)
	mov		dx, [di+DRV.wBase]
	add		dx, 6
	mov		al, [di+DRV.bSel]
	out		dx, al
	inc		dx
	call	I13_WaitNotBusy
	jc		.Ret
	sub		dx, 5
	mov		al, [di+DRV.bBlock]
	out		dx, al
	add		dx, 5
	mov		al, 0C6h				; SET MULTIPLE MODE
	out		dx, al
	call	I13_Wait400
	call	I13_WaitNotBusy
	jc		.Ret
	test	al, 1					; ERR: refused
	jz		.Ret
	stc
.Ret:
	ret

;--------------------------------------------------------------------
; The table, in the BIOS's shadow copy when POST can write it there
;--------------------------------------------------------------------
	align	16, db 0
I13_Table:
	times I13T_size db 0
	align	16, db 0
I13_Empty:							; no table found: no drives
	times 16 db 0
I13_End:
I13_TABLE_PARA	equ	(I13_ORG + (I13_Table - I13_Base)) >> 4
I13_EMPTY_PARA	equ	(I13_ORG + (I13_Empty - I13_Base)) >> 4
