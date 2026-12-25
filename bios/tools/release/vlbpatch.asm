; vlbpatch.asm - VLBPATCH.COM: makes OPTI4VLB.BIN (MR BIOS 1.60 VLB Edition)
; from your own OPTI4BH.BIN (MR BIOS 1.60 for OPTi 495 boards). It carries
; only the bytes the VLB Edition changes; everything else comes from your
; file. Checks the CRC-32 of the original and of the result.
;
; Build: nasm -f bin -o VLBPATCH.COM vlbpatch.asm (patch.dat from mkpatch.pl)
; Needs a 386 or later, and DOS (or DOSBox).
;
; Copyright (C) 2026 Douglar. Part of the OPTi 495 VLB BIOS.
;
; This program is free software; you can redistribute it and/or modify
; it under the terms of the GNU General Public License as published by
; the Free Software Foundation; either version 2 of the License, or
; (at your option) any later version. It comes WITHOUT ANY WARRANTY;
; see the GNU General Public License (COPYING) for details.

	cpu		386
	org		100h

	mov		dx, sTitle
	call	Say
	xor		ax, ax				; a 386? An 8086 sets FLAGS bits 12-15 always,
	push	ax					; a 286 (real mode) clears 12-14 always
	popf
	pushf
	pop		ax
	and		ax, 0F000h
	cmp		ax, 0F000h
	mov		dx, sNot386
	je		Fail
	mov		ax, 7000h
	push	ax
	popf
	pushf
	pop		ax
	test	ax, 7000h
	mov		dx, sNot386
	jz		Fail

	mov		ax, cs				; the 64 KB buffer, after the program's segment
	add		ax, 1000h
	mov		[wBuf], ax
	add		ax, 1000h
	cmp		ax, [2]				; PSP: the top of our memory
	mov		dx, sNoMem
	ja		Fail

	mov		ax, 3D00h			; read the original
	mov		dx, sIn
	int		21h
	mov		dx, sNoIn
	jc		Fail
	mov		bx, ax
	push	ds
	mov		ds, [cs:wBuf]
	xor		dx, dx
	call	Half
	jc		.BadSize
	mov		dx, 8000h
	call	Half
	jc		.BadSize
	pop		ds
	mov		ah, 3Fh				; nothing after 64 KB
	mov		cx, 1
	mov		dx, bScratch
	int		21h
	jc		.Size
	test	ax, ax
	jz		.Close
.Size:
	push	ds
.BadSize:
	pop		ds
	mov		dx, sSize
	jmp		Fail
.Close:
	mov		ah, 3Eh
	int		21h

	call	Crc					; the right file?
	cmp		eax, [Patch+4]
	je		.Apply
	push	eax
	mov		dx, sWrong
	call	Say
	pop		eax
	call	SayHex
	mov		dx, sWant
	call	Say
	mov		eax, [Patch+4]
	call	SayHex
	mov		dx, sCrLf
	jmp		Fail

.Apply:
	mov		es, [wBuf]
	mov		si, Patch + 12
.Record:
	lodsw
	mov		di, ax
	lodsw
	mov		cx, ax
	jcxz	.Applied
	rep movsb
	jmp		.Record
.Applied:
	push	cs
	pop		es
	call	Crc
	cmp		eax, [Patch+8]
	mov		dx, sBadResult
	jne		Fail

	mov		ah, 3Ch				; write the result
	xor		cx, cx
	mov		dx, sOut
	int		21h
	mov		dx, sNoOut
	jc		Fail
	mov		bx, ax
	push	ds
	mov		ds, [cs:wBuf]
	xor		dx, dx
	mov		ah, 40h
	mov		cx, 8000h
	int		21h
	jc		.WriteFail
	cmp		ax, cx
	jne		.WriteFail
	mov		dx, 8000h
	mov		ah, 40h
	int		21h
	jc		.WriteFail
	cmp		ax, cx
	jne		.WriteFail
	pop		ds
	mov		ah, 3Eh
	int		21h
	jc		.WriteFail2
	mov		dx, sDone
	call	Say
	mov		ax, 4C00h
	int		21h
.WriteFail:
	pop		ds
.WriteFail2:
	mov		dx, sNoOut
	; Fall to Fail

Fail:							; DX = message
	call	Say
	mov		ax, 4C01h
	int		21h

Half:							; 32 KB from BX to DS:DX; CF set unless all read
	mov		ah, 3Fh
	mov		cx, 8000h
	int		21h
	jc		.Ret
	cmp		ax, cx
	jne		.Short
	ret
.Short:
	stc
.Ret:
	ret

Crc:							; EAX = CRC-32 of the 64 KB buffer
	push	es
	mov		es, [wBuf]
	xor		si, si
	mov		ecx, 10000h
	or		eax, -1
.Byte:
	xor		al, [es:si]
	inc		si
	mov		dl, 8
.Bit:
	shr		eax, 1
	jnc		.Next
	xor		eax, 0EDB88320h
.Next:
	dec		dl
	jnz		.Bit
	dec		ecx
	jnz		.Byte
	not		eax
	pop		es
	ret

Say:							; DS:DX, '$'-terminated
	mov		ah, 9
	int		21h
	ret

SayHex:							; EAX, 8 digits
	mov		cx, 8
.D:
	rol		eax, 4
	push	eax
	and		al, 0Fh
	cmp		al, 10
	sbb		al, 69h
	das
	mov		dl, al
	mov		ah, 2
	int		21h
	pop		eax
	loop	.D
	ret

sTitle:		db	"VLBPATCH: MR BIOS 1.60 VLB Edition 1.0 for OPTi 495 (OPTI4BH)", 13, 10
			db	"Reads OPTI4BH.BIN, writes OPTI4VLB.BIN. GPL v2+, see LICENSE.TXT", 13, 10, '$'
sNot386:	db	"Needs a 386 or later.", 13, 10, '$'
sNoMem:		db	"Not enough memory (needs about 80 KB).", 13, 10, '$'
sNoIn:		db	"Can't open OPTI4BH.BIN: put the MR BIOS 1.60 image here under that name.", 13, 10, '$'
sSize:		db	"OPTI4BH.BIN isn't 64 KB.", 13, 10, '$'
sWrong:		db	"OPTI4BH.BIN isn't MR BIOS 1.60 for OPTi 495: CRC-32 ", '$'
sWant:		db	", want ", '$'
sBadResult:	db	"The result's CRC-32 is wrong: nothing written.", 13, 10, '$'
sNoOut:		db	"Can't write OPTI4VLB.BIN.", 13, 10, '$'
sDone:		db	"Done: OPTI4VLB.BIN written and checked.", 13, 10, '$'
sCrLf:		db	13, 10, '$'
sIn:		db	"OPTI4BH.BIN", 0
sOut:		db	"OPTI4VLB.BIN", 0
wBuf:		dw	0
bScratch:	db	0

Patch:
	incbin	"patch.dat"
