; drvtest.asm - boot-time check of INT 13h on big drives (CHS, EBIOS, LBA28/48)
;
; Boots from a hard disk (sector 0 and the next NSECT sectors) or from a
; floppy (the same image written raw to it), and always tests drive 80h.
;
; Each boundary below has a window of stamped sectors, LBA B-32 to B+31:
; "VLBSTAMP", then the sector's LBA as a qword, 63 times. mkdisk.pl stamps
; an 86Box image from the host; on a real drive with no stamps, this
; program asks, then writes them itself (destroying those sectors).
;
; For each boundary that fits the drive:
;	ext	EBIOS read (AH=42h) of 16 sectors from B-8, across the boundary
;	chs	CHS read (AH=02h) of B-1 and B, if they're inside AH=08h's geometry
;		(with no EBIOS, as in CHS or ECHS, only this, on stamps already there)
;	write	EBIOS write (AH=43h) of "VLBWRITE" + LBA to B+4, read back by
;		EBIOS and CHS, and B+3, B+5 still their own stamps
; Then the last sector, and a read one past the end (must fail).
;
; Build:	nasm -f bin -o drvtest.bin drvtest.asm			(boot sectors)
;		nasm -f bin -DDOS -o DRVTEST.EXE drvtest.asm	(DOS program)
; The DOS program runs the same tests from a DOS prompt (a boot floppy), and
; appends what it printed to DRVTEST.TXT in the current directory instead of
; writing it to LBA 8-15. Its exit code is 0 on PASS, 1 otherwise.

	cpu		386

NSECT	equ		7				; sectors after the boot sector
BUF		equ		1000h			; segment of the 16-sector read buffer
LOGSEG	equ		2000h			; what's printed, written to LBA 8-15 at the end
LOGMAX	equ		8 * 512			; the log's size
WIN		equ		32				; window: B-WIN .. B+WIN-1

%ifdef DOS
; An EXE laid out as a COM: CS = SS = the PSP (FFF0h + the load segment),
; IP = 100h, SP = FFFEh, and the whole 64 KB segment (the buffers go after
; the program)
SECTION mz start=0
	db		"MZ"
	dw		(ImageEnd - Start + 32) % 512
	dw		(ImageEnd - Start + 32 + 511) / 512
	dw		0						; no relocations
	dw		2						; header: 2 paragraphs
	dw		1000h - 10h - (ImageEnd - Start + 15) / 16	; the rest of 64 KB
	dw		0FFFFh
	dw		0FFF0h, 0FFFEh			; SS:SP
	dw		0
	dw		100h, 0FFF0h			; IP, CS
	dw		1Ch, 0
	times 32 - ($ - $$) db 0
SECTION .text follows=mz vstart=100h
Start:
	mov		ax, cs					; the buffers: after the program
	add		ax, (ImageEnd - Start + 100h + 15) / 16
	mov		[wBufSeg], ax
	add		ax, 16 * 512 / 16
	mov		[wLogSeg], ax
	jmp		Main
%else
	org		7C00h

; ---------------------------------------------------------------- loader
	cli
	xor		ax, ax
	mov		ds, ax
	mov		es, ax
	mov		ss, ax
	mov		sp, 7C00h
	sti
	cld
	mov		ax, 0200h + NSECT	; the rest of the program, from CHS 0/0/2
	mov		cx, 2
	mov		dh, 0
	mov		bx, 7E00h
	int		13h
	jnc		Main
	mov		si, sLoadFail
	call	Print
	jmp		Halt
%endif

Print:							; DS:SI = zero-terminated string
	lodsb
	test	al, al
	jz		.Ret
	call	PutChar
	jmp		Print
.Ret:
	ret

PutChar:						; and into the log, LOGSEG:0, for LBA 8-15
	pusha
	mov		ah, 0Eh
	mov		bx, 7
	int		10h
	push	es
	push	WORD [cs:wLogSeg]
	pop		es
	mov		bx, [cs:wLogPos]
	cmp		bx, LOGMAX - 1
	jae		.Full
	mov		[es:bx], al
	inc		WORD [cs:wLogPos]
.Full:
	pop		es
	popa
	ret

wLogPos:	dw	0
wLogSeg:	dw	LOGSEG				; the DOS program sets both at Start
wBufSeg:	dw	BUF

Halt:
%ifdef DOS
	mov		ax, 4C00h				; exit code 0: PASS, 1: anything else
	cmp		WORD [wFails], 0
	jne		.Fail
	cmp		BYTE [bPassed], 0
	jne		.Exit
.Fail:
	inc		ax
.Exit:
	int		21h
%else
	sti
	hlt
	jmp		Halt

sLoadFail:	db	"drvtest: can't load the program", 13, 10, 0

	times 510 - ($ - $$) db 0
	dw		0AA55h
%endif

; ---------------------------------------------------------------- main
Main:
	push	WORD [wLogSeg]		; a clean log
	pop		es
	xor		di, di
	mov		cx, 8 * 512 / 2
	xor		ax, ax
	rep stosw
	push	ds
	pop		es
	mov		si, sTitle
	call	Print

	mov		ah, 8				; CHS geometry
	mov		dl, 80h
	xor		di, di
	int		13h
	pushf
	push	dx
	push	cx
	push	ax
	mov		si, sRaw08			; the fingerprint: registers as they came
	call	Print
	pop		ax
	call	PrintHex
	mov		si, sRawCx
	call	Print
	pop		ax
	call	PrintHex
	mov		si, sRawDx
	call	Print
	pop		ax
	call	PrintHex
	mov		si, sCrLf
	call	Print
	pop		ax
	push	ax
	popf
	jc		.NoGeo
	mov		ah, 8
	mov		dl, 80h
	xor		di, di
	int		13h
	movzx	eax, cl
	and		al, 3Fh
	mov		[dSpt], eax
	movzx	eax, dh
	inc		ax
	mov		[dHeads], eax
	movzx	eax, ch
	mov		ah, cl
	shr		ah, 6
	inc		ax
	mov		[dCyls], eax
	mul		DWORD [dHeads]
	mul		DWORD [dSpt]
	mov		[dChsTotal], eax
.NoGeo:
	mov		si, sGeo
	call	Print
	mov		eax, [dCyls]
	call	PrintDec
	mov		al, '/'
	call	PutChar
	mov		eax, [dHeads]
	call	PrintDec
	mov		al, '/'
	call	PutChar
	mov		eax, [dSpt]
	call	PrintDec
	mov		si, sEq
	call	Print
	mov		eax, [dChsTotal]
	call	PrintSize

	mov		ah, 15h				; type and CHS size
	mov		dl, 80h
	int		13h
	push	dx
	push	cx
	push	ax
	mov		si, sRaw15
	call	Print
	pop		ax
	call	PrintHex
	mov		si, sRawCx
	call	Print
	pop		ax
	call	PrintHex
	mov		si, sRawDx
	call	Print
	pop		ax
	call	PrintHex
	mov		si, sCrLf
	call	Print

	mov		ah, 41h				; EBIOS
	mov		bx, 55AAh
	mov		dl, 80h
	int		13h
	pushf
	push	cx
	push	bx
	push	ax
	mov		si, sRaw41
	call	Print
	pop		ax
	call	PrintHex
	mov		si, sRawBx
	call	Print
	pop		ax
	call	PrintHex
	mov		si, sRawCx
	call	Print
	pop		ax
	call	PrintHex
	mov		si, sCrLf
	call	Print
	popf
	jc		.NoExt
	mov		ah, 41h
	mov		bx, 55AAh
	mov		dl, 80h
	int		13h
	cmp		bx, 0AA55h
	jne		.NoExt
	mov		BYTE [bExt], 1
	mov		si, Params			; total sectors
	mov		WORD [si], 1Eh
	mov		ah, 48h
	mov		dl, 80h
	int		13h
	jc		.NoExt
	call	PrintParams
	mov		eax, [Params+10h]
	mov		[dTotal], eax
	cmp		DWORD [Params+14h], 0
	je		.Ext
	or		DWORD [dTotal], -1	; 2 TB and up: say 4G sectors
.Ext:
	mov		si, sExt
	call	Print
	mov		eax, [dTotal]
	call	PrintSize
	jmp		.Stamps
.NoExt:
	mov		si, sNoExt
	call	Print
	mov		eax, [dChsTotal]
	mov		[dTotal], eax

.Stamps:						; stamps there? (the first window that fits)
	cmp		BYTE [bExt], 0
	je		.NoStampTest
	call	FirstBoundary		; EAX = B, CF set: none fits
	jc		.NoneFit
	sub		eax, WIN
	mov		cx, 1
	call	ReadExt
	jc		.Ask
	xor		di, di
	call	CheckStamp
	je		.Tests
.Ask:
	mov		si, sAsk
	call	Print
	xor		ah, ah
	int		16h
	or		al, 20h
	cmp		al, 'y'
	jne		Finish
	call	StampAll
	jmp		.Tests
.NoStampTest:					; no EBIOS (CHS, ECHS): the stamps by CHS
	mov		si, sNoStampTest
	call	Print
	mov		si, Bounds
.ChsNext:
	lodsd
	test	eax, eax
	jz		.Verdict
	push	si
	mov		[dB], eax
	mov		si, [si]
	call	Print
	call	TestChsOnly
	pop		si
	add		si, 2
	jmp		.ChsNext
.NoneFit:
	mov		si, sSmall
	call	Print
	jmp		Finish

.Tests:
	mov		si, Bounds
.NextBound:
	lodsd
	test	eax, eax
	jz		.End
	mov		ebx, eax
	add		eax, WIN
	cmp		eax, [dTotal]
	ja		.Skip
	push	si
	mov		[dB], ebx
	mov		si, [si]			; the name
	call	Print
	call	TestBoundary
	pop		si
.Skip:
	add		si, 2
	jmp		.NextBound

.End:							; the last sector, and one past it
	mov		si, sLast
	call	Print
	mov		eax, [dTotal]
	dec		eax
	call	PrintDec
	mov		si, sColon
	call	Print
	mov		eax, [dTotal]
	dec		eax
	mov		cx, 1
	call	ReadExt
	mov		si, sReadErr
	jc		.LastOut
	xor		di, di
	mov		eax, [dTotal]
	dec		eax
	call	CheckStamp
	mov		si, sOk
	je		.LastOut
	mov		si, sBad
	inc		WORD [wFails]
.LastOut:
	call	Print
	mov		si, sPast
	call	Print
	mov		eax, [dTotal]
	mov		cx, 1
	call	ReadExt
	mov		si, sPastOk
	jc		.PastOut
	mov		si, sPastBad
	inc		WORD [wFails]
.PastOut:
	call	Print

.Verdict:
	mov		si, sFail
	cmp		WORD [wFails], 0
	jne		.Result
	mov		si, sPass
	inc		BYTE [bPassed]
.Result:
	call	Print
	; Fall to Finish

%ifdef DOS
;--------------------------------------------------------------------
; Finish: the log appended to DRVTEST.TXT in the current directory
;--------------------------------------------------------------------
Finish:
	mov		dx, sLogName
	mov		ax, 3D01h				; open for writing
	int		21h
	jnc		.Open
	mov		ah, 3Ch					; or create it
	xor		cx, cx
	int		21h
	jc		.NoFile
.Open:
	xchg	bx, ax					; BX = handle
	mov		ax, 4202h				; to its end
	xor		cx, cx
	xor		dx, dx
	int		21h
	mov		cx, [wLogPos]
	push	ds
	mov		ds, [wLogSeg]
	xor		dx, dx
	mov		ah, 40h
	int		21h
	pop		ds
	pushf
	mov		ah, 3Eh
	int		21h
	popf
	jc		.NoFile
	mov		si, sLogged
	call	Print
	jmp		Halt
.NoFile:
	mov		si, sNoLog
	call	Print
	jmp		Halt
%else
;--------------------------------------------------------------------
; Finish: the log to LBA 8-15, by CHS (works with or without EBIOS)
;--------------------------------------------------------------------
Finish:
	cmp		DWORD [dChsTotal], 16
	jb		Halt
	push	WORD [wLogSeg]
	pop		es
	xor		bx, bx
	mov		eax, 8
.Next:
	pushad
	xor		edx, edx
	div		DWORD [dSpt]
	inc		dx
	mov		cl, dl
	xor		edx, edx
	div		DWORD [dHeads]
	mov		dh, dl
	mov		ch, al
	shl		ah, 6
	or		cl, ah
	mov		dl, 80h
	mov		ax, 0301h
	int		13h
	popad
	add		bx, 512
	inc		eax
	cmp		eax, 16
	jb		.Next
	jmp		Halt
%endif

;--------------------------------------------------------------------
; PrintParams: AH=48h's buffer, the fields that matter
;--------------------------------------------------------------------
PrintParams:
	mov		si, sRaw48
	call	Print
	mov		ax, [Params]
	call	PrintHex
	mov		si, sFlags
	call	Print
	mov		ax, [Params+2]
	call	PrintHex
	mov		si, sChsF
	call	Print
	mov		eax, [Params+4]
	call	PrintDec
	mov		al, '/'
	call	PutChar
	mov		eax, [Params+8]
	call	PrintDec
	mov		al, '/'
	call	PutChar
	mov		eax, [Params+0Ch]
	call	PrintDec
	mov		si, sBps
	call	Print
	mov		ax, [Params+18h]
	call	PrintHex
	mov		si, sDpte
	call	Print
	mov		ax, [Params+1Ch]
	call	PrintHex
	mov		al, ':'
	call	PutChar
	mov		ax, [Params+1Ah]
	call	PrintHex
	mov		si, sCrLf
	jmp		Print

PrintHex:						; AX, 4 digits
	pusha
	mov		cx, 4
.D:
	rol		ax, 4
	push	ax
	and		al, 0Fh
	cmp		al, 10
	sbb		al, 69h
	das
	call	PutChar
	pop		ax
	loop	.D
	popa
	ret

;--------------------------------------------------------------------
; TestChsOnly: [dB] = B. With no EBIOS: B-1 and B by CHS (AH=02h, through
; AH=08h's geometry), those inside it; " chs OK" (or n/a) and CR LF.
;--------------------------------------------------------------------
TestChsOnly:
	mov		si, sAt
	call	Print
	mov		eax, [dB]
	call	PrintDec
	mov		si, sColon
	call	Print
	mov		si, sChsT+2				; "chs ": no ext before it
	call	Print
	mov		eax, [dB]
	dec		eax
	cmp		eax, [dChsTotal]
	jb		.Next
	mov		si, sNa
	call	Print
	jmp		.Done
.Next:
	call	ReadChs
	jc		.Err
	xor		di, di
	push	eax
	call	CheckStamp
	pop		eax
	jne		.Bad
	inc		eax
	cmp		eax, [dB]
	ja		.Ok						; B-1 and B done
	cmp		eax, [dChsTotal]
	jb		.Next					; B past the CHS end: B-1 alone
.Ok:
	call	Ok
	jmp		.Done
.Err:
	call	Err
	jmp		.Done
.Bad:
	call	Bad
.Done:
	mov		si, sCrLf
	jmp		Print

;--------------------------------------------------------------------
; TestBoundary: [dB] = B. Prints " ext OK, chs OK, write OK" and CR LF.
;--------------------------------------------------------------------
TestBoundary:
	mov		si, sAt
	call	Print
	mov		eax, [dB]
	call	PrintDec
	mov		si, sColon
	call	Print

	mov		si, sExtT			; 16 sectors from B-8 by EBIOS
	call	Print
	mov		eax, [dB]
	sub		eax, 8
	mov		cx, 16
	call	ReadExt
	jc		.ExtErr
	xor		di, di
	mov		eax, [dB]
	sub		eax, 8
	mov		cx, 16
.ExtNext:
	call	CheckStamp
	je		.ExtGood
	mov		ebx, [dB]			; B+4 holds an earlier run's write
	add		ebx, 4
	cmp		eax, ebx
	jne		.ExtBad
	mov		si, sWriteMagic
	call	CheckMagic
	jne		.ExtBad
.ExtGood:
	inc		eax
	add		di, 512
	loop	.ExtNext
	call	Ok
	jmp		.Chs
.ExtErr:
	call	Err
	jmp		.Chs
.ExtBad:
	call	Bad

.Chs:
	mov		si, sChsT
	call	Print
	mov		eax, [dB]
	cmp		eax, [dChsTotal]
	jb		.ChsDo
	mov		si, sNa
	call	Print
	jmp		.Write
.ChsDo:
	dec		eax
	call	ReadChs
	jc		.ChsErr
	xor		di, di
	mov		eax, [dB]
	dec		eax
	call	CheckStamp
	jne		.ChsBad
	mov		eax, [dB]
	call	ReadChs
	jc		.ChsErr
	xor		di, di
	mov		eax, [dB]
	call	CheckStamp
	jne		.ChsBad
	call	Ok
	jmp		.Write
.ChsErr:
	call	Err
	jmp		.Write
.ChsBad:
	call	Bad

.Write:
	mov		si, sWriteT
	call	Print
	mov		eax, [dB]			; "VLBWRITE" + LBA to B+4
	add		eax, 4
	mov		si, sWriteMagic
	call	FillSector
	mov		eax, [dB]
	add		eax, 4
	call	WriteExt
	jc		.WrErr
	mov		eax, [dB]			; read B+3 .. B+5 back
	add		eax, 3
	mov		cx, 3
	call	ReadExt
	jc		.WrErr
	xor		di, di
	mov		eax, [dB]
	add		eax, 3
	call	CheckStamp			; B+3: its own stamp
	jne		.WrBad
	mov		di, 512
	inc		eax
	mov		si, sWriteMagic		; B+4: written
	call	CheckMagic
	jne		.WrBad
	mov		di, 1024
	inc		eax
	call	CheckStamp			; B+5: its own stamp
	jne		.WrBad
	mov		eax, [dB]			; B+4 by CHS too, if it's inside
	add		eax, 4
	cmp		eax, [dChsTotal]
	jae		.WrOk
	call	ReadChs
	jc		.WrErr
	xor		di, di
	mov		eax, [dB]
	add		eax, 4
	mov		si, sWriteMagic
	call	CheckMagic
	jne		.WrBad
.WrOk:
	call	Ok
	jmp		.Done
.WrErr:
	call	Err
	jmp		.Done
.WrBad:
	call	Bad
.Done:
	mov		si, sCrLf
	jmp		Print

Ok:
	mov		si, sOk
	jmp		Print
Err:
	inc		WORD [wFails]
	mov		si, sErr
	jmp		Print
Bad:							; EAX = the LBA whose sector was wrong
	inc		WORD [wFails]
	push	eax
	mov		si, sBadAt
	call	Print
	pop		eax
	jmp		PrintDec

;--------------------------------------------------------------------
; Disk access: buffer BUF:0. CF set on an error.
;--------------------------------------------------------------------
ReadExt:						; EAX = LBA, CX = count
	mov		BYTE [bFn], 42h
	jmp		Ext
WriteExt:						; EAX = LBA, 1 sector
	mov		cx, 1
	mov		BYTE [bFn], 43h
Ext:
	cmp		BYTE [bExt], 0
	jne		.Go
	stc
	ret
.Go:
	pushad
	mov		BYTE [Dap], 10h
	mov		[Dap+2], cx
	mov		WORD [Dap+4], 0
	push	WORD [wBufSeg]
	pop		WORD [Dap+6]
	mov		[Dap+8], eax
	mov		DWORD [Dap+12], 0
	mov		ah, [bFn]
	mov		al, 0				; AH=43h: no verify
	mov		si, Dap
	mov		dl, 80h
	int		13h
	popad
	ret

ReadChs:						; EAX = LBA, 1 sector
	pushad
	xor		edx, edx
	div		DWORD [dSpt]
	inc		dx
	mov		cl, dl				; sector
	xor		edx, edx
	div		DWORD [dHeads]
	mov		dh, dl				; head
	mov		ch, al				; cylinder
	shl		ah, 6
	or		cl, ah
	mov		dl, 80h
	push	es
	push	WORD [wBufSeg]
	pop		es
	xor		bx, bx
	mov		ax, 0201h
	int		13h
	pop		es
	popad
	ret

;--------------------------------------------------------------------
; Stamps. BUF:DI = sector, EAX = LBA. ZF set if it's right.
;--------------------------------------------------------------------
CheckStamp:
	mov		si, sStampMagic
CheckMagic:						; SI = the 8-byte magic
	pusha
	push	es
	push	WORD [wBufSeg]
	pop		es
	mov		cx, 8
	repe	cmpsb
	jne		.Out
	mov		cx, 63
.Q:
	cmp		[es:di], eax
	jne		.Out
	cmp		DWORD [es:di+4], 0
	jne		.Out
	add		di, 8
	loop	.Q
	cmp		al, al
.Out:
	pop		es
	popa
	ret

FillSector:						; BUF:0 = SI magic, then EAX 63 times
	pusha
	push	es
	push	WORD [wBufSeg]
	pop		es
	xor		di, di
	movsd
	movsd
	mov		cx, 63
.Q:
	stosd
	push	eax
	xor		eax, eax
	stosd
	pop		eax
	loop	.Q
	pop		es
	popa
	ret

; Writes every window that fits, a sector at a time (a real drive with no
; stamps; the user said yes)
StampAll:
	mov		si, sStamping
	call	Print
	mov		si, Bounds
.Next:
	lodsd
	add		si, 2
	test	eax, eax
	jz		.Last
	mov		ebx, eax
	add		eax, WIN
	cmp		eax, [dTotal]
	ja		.Next
	mov		eax, ebx
	sub		eax, WIN
	call	.Window
	jmp		.Next
.Last:
	mov		eax, [dTotal]
	sub		eax, 2 * WIN
.Window:						; EAX = first of 2*WIN sectors
	push	si
	mov		cx, 2 * WIN
.Sector:
	mov		si, sStampMagic
	call	FillSector
	push	cx
	call	WriteExt			; sets CX = 1
	pop		cx
	jc		.Fail
	inc		eax
	loop	.Sector
	pop		si
	ret
.Fail:
	mov		si, sStampFail
	call	Print
	jmp		Finish

; EAX = the first boundary whose window fits; CF set if none
FirstBoundary:
	push	si
	mov		si, Bounds
.Next:
	lodsd
	add		si, 2
	test	eax, eax
	jz		.None
	mov		ebx, eax
	add		eax, WIN
	cmp		eax, [dTotal]
	ja		.Next
	xchg	eax, ebx
	pop		si
	clc
	ret
.None:
	pop		si
	stc
	ret

;--------------------------------------------------------------------
; Output
;--------------------------------------------------------------------
PrintDec:						; EAX
	pushad
	xor		cx, cx
	mov		ebx, 10
.D:
	xor		edx, edx
	div		ebx
	push	dx
	inc		cx
	test	eax, eax
	jnz		.D
.O:
	pop		ax
	add		al, '0'
	call	PutChar
	loop	.O
	popad
	ret

PrintSize:						; EAX sectors: "n sectors (m MB)" CR LF
	push	eax
	call	PrintDec
	mov		si, sSectors
	call	Print
	pop		eax
	shr		eax, 11
	call	PrintDec
	mov		si, sMb
	jmp		Print

; ---------------------------------------------------------------- data
; Boundaries: LBA, name
Bounds:
	dd	1032192
	dw	s528
	dd	8257536
	dw	s4g
	dd	16450560
	dw	s8g
	dd	66060288
	dw	s32g
	dd	268435456
	dw	s128g
	dd	0

s528:		db	"528 MB  ", 0		; 1024/16/63: no translation
s4g:		db	"4.2 GB  ", 0		; 1024/128/63
s8g:		db	"8.4 GB  ", 0		; 1024/255/63: the end of CHS
s32g:		db	"32 GB   ", 0		; 65536/16/63
s128g:		db	"128 GiB ", 0		; 2^28: the end of LBA28

sTitle:		db	"drvtest: INT 13h big-drive check, drive 80h", 13, 10, 0
sRaw08:		db	"AH=08h AX=", 0
sRaw15:		db	"AH=15h AX=", 0
sRaw41:		db	"AH=41h AX=", 0
sRaw48:		db	"AH=48h size=", 0
sRawBx:		db	" BX=", 0
sRawCx:		db	" CX=", 0
sRawDx:		db	" DX=", 0
sFlags:		db	" flags=", 0
sChsF:		db	" chs=", 0
sBps:		db	" bps=", 0
sDpte:		db	" dpte=", 0
sNoStampTest:	db	"No EBIOS: stamps by CHS only", 13, 10, 0
sGeo:		db	"CHS (AH=08h) ", 0
sEq:		db	" = ", 0
sExt:		db	"EBIOS (AH=48h) ", 0
sNoExt:		db	"No EBIOS (AH=41h): CHS only", 13, 10, 0
sSectors:	db	" sectors (", 0
sMb:		db	" MB)", 13, 10, 0
sAsk:		db	"No stamps found. Write them (overwrites sectors around each", 13, 10
			db	"boundary and at the end of the drive)? Y/N ", 0
sStamping:	db	13, 10, "Stamping...", 13, 10, 0
sStampFail:	db	"Stamp write failed", 13, 10, 0
sSmall:		db	"The drive is smaller than the first boundary", 13, 10, 0
sAt:		db	"LBA ", 0
sColon:		db	": ", 0
sComma:		db	", ", 0
sExtT:		db	"ext ", 0
sChsT:		db	", chs ", 0
sWriteT:	db	", write ", 0
sOk:		db	"OK", 0
sErr:		db	"ERROR", 0
sBad:		db	"WRONG DATA", 0
sBadAt:		db	"WRONG at ", 0
sNa:		db	"n/a", 0
sCrLf:		db	13, 10, 0
sLast:		db	"Last    LBA ", 0
sReadErr:	db	"ERROR", 0
sPast:		db	13, 10, "Past the end: ", 0
sPastOk:	db	"error, as it should", 13, 10, 0
sPastBad:	db	"READ WORKED (should fail)", 13, 10, 0
sPass:		db	"PASS", 13, 10, 0
sFail:		db	"FAIL", 13, 10, 0
sStampMagic:	db	"VLBSTAMP"
sWriteMagic:	db	"VLBWRITE"

dCyls:		dd	0
dHeads:		dd	1
dSpt:		dd	1
dChsTotal:	dd	0
dTotal:		dd	0
dB:			dd	0
wFails:		dw	0
bExt:		db	0
bFn:		db	0
bPassed:	db	0
Dap:		times 16 db 0
Params:		times 1Ah db 0

%ifdef DOS
sLogName:	db	"DRVTEST.TXT", 0
sLogged:	db	"Log appended to DRVTEST.TXT", 13, 10, 0
sNoLog:		db	"Can't write DRVTEST.TXT", 13, 10, 0
	align	16
ImageEnd:
%else
	times (NSECT + 1) * 512 - ($ - $$) db 0
%endif
