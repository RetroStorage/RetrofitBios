; idepage.asm - the IDE setup page for MR BIOS 1.60 (OPTI4BH).
;
; Replaces page 7 (VL-Bus IDE, 82C611 only) at F000:071Ah. Same page-record
; layout as MR BIOS's own pages (see ../README.md, "Setup pages and CMOS"):
; the menu table at 0260h keeps pointing here.
;
; The settings live in MR BIOS's RAM copy of CMOS (40:12Ch + CMOS address),
; so the setup framework's F10 save writes and checksums them:
;	1Eh + 4n	drive n (primary master, primary slave, secondary master, secondary slave)
;		byte 0	bits 0-1 type (0 Auto, 1 User, 2 None), bits 2-3 translation
;				(0 Auto, 1 CHS, 2 ECHS, 3 LBA), bits 4-7 block
;				size (0 Auto, 1 off, 2-8 = 1, 2, 4 .. 64 sectors; 1 matches the old
;				"block off" bit)
;		bytes 1-3	cylinders (bits 0-13), heads - 1 (bits 14-17), sectors (bits 18-23)
;	3Eh		bits 0-4 the controller: 0-16 VLB Autodetect (1-13: the chip
;			found last, vlbide chip id + 1; 14-16 from a build with all
;			16 chips: found again; 0: none yet), 30 Disabled, 31
;			Legacy (17-29 too: no VLB chip set up); bit 5 32-bit, bit 6
;			prefetch off; bit 7 set by POST when no controller was found
;			(the IDE rows are locked then)
;	3Dh		bits 0-2 PIO speed (0 Auto, 1-6 = vlbide level 0-5); bits 4-7 are Boot-Seq's
;
; Leaving the page (PgUp or Esc) runs the safety test (vlbglue.asm) when the
; card, 32-bit, prefetch or PIO setting changed: if it fails, those go back
; to what they were and a message says so. The F10 save comes after leaving
; the page, so untested card settings are never saved.
;
; Included by the overlay with the other new code; it places itself with
; "section".
;
; Copyright (C) 2026 Douglar. Part of the OPTi 495 VLB BIOS.
;
; This program is free software; you can redistribute it and/or modify
; it under the terms of the GNU General Public License as published by
; the Free Software Foundation; either version 2 of the License, or
; (at your option) any later version. It comes WITHOUT ANY WARRANTY;
; see the GNU General Public License (COPYING) for details.

; MR BIOS routines (segment F000h), see ../README.md
MR_Print		equ	8D79h	; SI = Pascal string (CS, or DS with AH bit 7), DX = row:col, AH = style
MR_PageDone		equ	5301h	; restores the help line, returns to the framework
MR_Help			equ	5304h	; SI = Pascal help string
MR_EDITFOOT		equ	3F84h	; "ESC for Menu  Moves Cursor  SpaceBar + - to Change" (MR's pages, page 7 too)
MR_KeyDispatch	equ	531Ch	; waits for a key, jumps through the table at CS:SI

CMOS_COPY		equ	12Ch	; DS = 40h: [CMOS_COPY + CMOS address]
CM_FLOPPY		equ	CMOS_COPY + 10h	; drive A: bits 4-7, B: bits 0-3 (0 None, 1 360K, 2 1.2M, 3 720K, 4 1.44M, 6 2.88M)
CM_FLOPPYCFG	equ	CMOS_COPY + 11h	; MR BIOS: bit 2 step rate fast, bit 3 a floppy controller
CM_DRIVES		equ	CMOS_COPY + 1Eh
CM_PIO			equ	CMOS_COPY + 3Dh
CM_CARD			equ	CMOS_COPY + 3Eh
MASK_CARDPIO	equ	077Fh	; AL = 3Eh, AH = 3Dh: the bits the safety test covers

STYLE			equ	08h		; MR BIOS's normal field style
STYLE_HL		equ	10h		; selected
STYLE_DICT		equ	20h		; MR BIOS's word list (6BC2h): 00h n = word n, 01h-0Fh = that many spaces
STYLE_DS		equ	80h		; string in DS
MR_W_FLOPPY		equ	2		; "Floppy", word 2 of MR BIOS's list at 6BC2h
MR_H_PRESSKEY	equ	7		; " - Press Any Key to Continue", word 7 of its help list (3DC3h)

; Kinds of item. Up to K_BLOCK they're lists (CS strings, fixed width).
K_CARD			equ	0
K_ONOFF			equ	1		; 0 Off, 1 On
K_OFFON			equ	2		; a bit that means "off": 0 On, 1 Off
K_PIO			equ	3
K_TYPE			equ	4
K_XLAT			equ	5
K_BLOCK			equ	6
K_FLOPPY		equ	7		; CMOS 10h nibble; 5 is skipped
K_STEP			equ	8		; 0 Slow, 1 Fast
K_NUM			equ	9		; number 0..mask, "-" when the drive's type is Auto
K_NUM1			equ	10		; number stored minus 1 (heads)

CARD_NONE		equ	31		; Legacy (the name is old)
CARD_OFF		equ	30		; Disabled: no controller set up, no drives looked for
COL_FOUND		equ	40		; the chip found, right of the Controller item
CARD_LAST		equ	13		; vlbide's last chip id + 1 (vlbglue.asm's ID_)
CARD_AUTO		equ	16		; 1-16 stored: Autodetect (14-16: a chip id of a
						; BIOS with all 16 chips, detected again)

; Pascal string
%macro PSTR 1
	db	%%e - %%s
%%s:	db	%1
%%e:
%endmacro

; Stack frame, BP = SP after IdePage_Enter
struc FRAME
	.bItem		resb	1
	.bPad		resb	1
	.wOld		resw	1		; 3Eh, 3Dh when the page was entered
	.szValue	resb	18		; Pascal string being printed
endstruc

SECTION .page7

IdePage_Record:					; the page record, at 071Ah
	dw	0						; +0: shown always
	dw	IdePage_Title			; +2
	dw	0						; +4: no work RAM
	dw	IdePage_Draw			; +6
	dw	IdePage_Ret				; +8: F10: nothing, the framework saves CMOS
	dw	IdePage_Interact		; +0Ah

IdePage_Title:	PSTR	" Storage "

; The item table follows here; the text goes in another freed gap

;--------------------------------------------------------------------
; Item table: CMOS-copy address, bit position and width (of a dword read
; there), screen row and column, kind, and the top value for + and -
; (0: the field's mask).
;--------------------------------------------------------------------
struc ITEM
	.wAddr		resw	1
	.bShift		resb	1
	.bBits		resb	1
	.bRow		resb	1
	.bCol		resb	1
	.bKind		resb	1
	.bMax		resb	1
endstruc
%macro ITEMDEF 7	; addr, shift, bits, row, col, kind, max
	dw	%1
	db	%2, %3, %4, %5, %6, %7
%endmacro

ROW_FLOPPY	equ	5
ROW_CARD	equ	9
ROW_DRIVE	equ	15
COL_CARD	equ	22
COL_TYPE	equ	15
COL_XLAT	equ	22
COL_BLOCK	equ	28
; Drive table columns (Douglar's layout, 2026-12-07): Type 4, Mode 6 and
; Block 4 wide; Cyls, Heads, Sects 5 wide, right-aligned under their
; headers; then Size and Name
COL_CYL		equ	35
COL_HEAD	equ	41
COL_SECT	equ	47
COL_SIZE	equ	53		; Size, 7 wide, and Name, 17: shown only, not items (IdePage_ShowSize)
COL_NAME	equ	61

IdePage_Items:
	ITEMDEF	CM_FLOPPY,    4, 4, ROW_FLOPPY,   COL_CARD, K_FLOPPY, 6
	ITEMDEF	CM_FLOPPY,    0, 4, ROW_FLOPPY+1, COL_CARD, K_FLOPPY, 6
	ITEMDEF	CM_FLOPPYCFG, 2, 1, ROW_FLOPPY+2, COL_CARD, K_STEP, 1
ITEM_CARD	equ	($ - IdePage_Items) / 8	; the card item: IdePage_IsCard, the redraw after it
	ITEMDEF	CM_CARD, 0, 5, ROW_CARD,   COL_CARD, K_CARD, CARD_NONE
	ITEMDEF	CM_CARD, 5, 1, ROW_CARD+1, COL_CARD, K_ONOFF, 1
	ITEMDEF	CM_CARD, 6, 1, ROW_CARD+2, COL_CARD, K_OFFON, 1
	ITEMDEF	CM_PIO,  0, 3, ROW_CARD+3, COL_CARD, K_PIO, 6
%assign n 0
%rep 4
	ITEMDEF	CM_DRIVES+4*n,    0,  2, ROW_DRIVE+n, COL_TYPE,  K_TYPE, 2
	ITEMDEF	CM_DRIVES+4*n,    2,  2, ROW_DRIVE+n, COL_XLAT,  K_XLAT, 3
	ITEMDEF	CM_DRIVES+4*n,    4,  4, ROW_DRIVE+n, COL_BLOCK, K_BLOCK, 8
	ITEMDEF	CM_DRIVES+4*n+1,  0, 14, ROW_DRIVE+n, COL_CYL,   K_NUM, 0
	ITEMDEF	CM_DRIVES+4*n+1, 14,  4, ROW_DRIVE+n, COL_HEAD,  K_NUM1, 0
	ITEMDEF	CM_DRIVES+4*n+1, 18,  6, ROW_DRIVE+n, COL_SECT,  K_NUM, 0
%assign n n+1
%endrep
ITEM_COUNT	equ	($ - IdePage_Items) / ITEM_size

; The fixed text and list strings: in another freed gap (the overlay places .idedata)
SECTION .idedata

; Fixed text: col, row, Pascal string (with MR BIOS's word list); 0 ends.
; The Summary page's labels share two of them (Summ_LabelIde, Summ_Label32).
%macro TEXT 3
	db	%2, %1
	PSTR	{%3}
%endmacro
IdePage_Text:
	TEXT	ROW_FLOPPY,   2, {0, MR_W_FLOPPY, " A:"}
	TEXT	ROW_FLOPPY+1, 2, {0, MR_W_FLOPPY, " B:"}
	TEXT	ROW_FLOPPY+2, 2, "Step-Rate"
Summ_LabelIde	equ	$ + 2
	TEXT	ROW_CARD,    2, "IDE Controller"
Summ_Label32	equ	$ + 2
	TEXT	ROW_CARD+1,  2, "32-bit Mode"
	TEXT	ROW_CARD+2,  2, "Prefetch"
	TEXT	ROW_CARD+3,  2, "PIO Speed"
	TEXT	ROW_DRIVE-1, COL_TYPE,  "Type"
	TEXT	ROW_DRIVE-1, COL_XLAT,  "Mode"
	TEXT	ROW_DRIVE-1, COL_BLOCK, "Block"
	TEXT	ROW_DRIVE-1, COL_CYL+1, "Cyls"
	TEXT	ROW_DRIVE-1, COL_HEAD,  "Heads"
	TEXT	ROW_DRIVE-1, COL_SECT,   "Sects"
	TEXT	ROW_DRIVE-1, COL_SIZE+3, "Size"
	TEXT	ROW_DRIVE-1, COL_NAME,  "Name"
	TEXT	ROW_DRIVE,   2, "Pri Master"
	TEXT	ROW_DRIVE+1, 2, "Pri Slave"
	TEXT	ROW_DRIVE+2, 2, "Sec Master"
	TEXT	ROW_DRIVE+3, 2, "Sec Slave"
	TEXT	ROW_DRIVE+5, 2, "Press ? to auto detect ATA devices"
	dw	0

; List values, fixed width so they overwrite each other
; The controller values in the order + and - step through: Disabled,
; Legacy, VLB Autodetect (0 here: the chip found goes in its place)
IdePage_CardOrder:
	db	CARD_OFF, CARD_NONE, 0
CARD_COUNT	equ	$ - IdePage_CardOrder
IdePage_OffOn:	db	"Off", "On "
IdePage_Pio:	db	"Auto"
IdePage_Type:	db	"Auto", "User", "None"
IdePage_Xlat:	db	"Auto  ", "CHS   ", "ECHS  ", "LBA   "
IdePage_Block:	db	"Auto", "0   ", "1   ", "2   ", "4   ", "8   ", "16  ", "32  ", "64  "
IdePage_Floppy:	db	"None     ", "360K 5", 0ACh, 22h, " ", "1.2M 5", 0ACh, 22h, " ", "720K 3", 0ABh, 22h, " "
				db	"1.44M 3", 0ABh, 22h, "2.88M 3", 0ABh, 22h, "2.88M 3", 0ABh, 22h	; 5 (skipped) and 6
IdePage_Rate:	db	"Slow", "Fast"
IdePage_Lists:	dw	IdePage_NA, IdePage_OffOn, IdePage_OffOn, IdePage_Pio, IdePage_Type, IdePage_Xlat, IdePage_Block, IdePage_Floppy, IdePage_Rate
IdePage_Widths:	db	16, 3, 3, 4, 4, 6, 4, 9, 4
IdePage_NA:		db	"N/A      "	; as wide as the widest list that can be locked
IdePage_Dash:	db	"-     "	; mode and block with no controller


SECTION .page7

;--------------------------------------------------------------------
; Key table for MR_KeyDispatch: count, character classes (4 = digits),
; their handler, then key, key, handler.
;--------------------------------------------------------------------
IdePage_Keys:
	db	10, 4
	dw	IdePage_Digit
	dw	353Fh, 352Fh, IdePage_Detect		; ? (or /): detect the drives
	dw	4900h, 49E0h, IdePage_Leave		; PgUp
	dw	011Bh, 011Bh, IdePage_Leave		; Esc
	dw	5000h, 50E0h, IdePage_Down
	dw	4800h, 48E0h, IdePage_Up
	dw	4E2Bh, 0D2Bh, IdePage_Plus		; +
	dw	3920h, 3920h, IdePage_Plus		; Space
	dw	4A2Dh, 0C2Dh, IdePage_Minus		; -
	dw	0E08h, 0E08h, IdePage_Backspace

;--------------------------------------------------------------------
; Common entry: DS = 40h, a FRAME on the stack, BP at it.
;--------------------------------------------------------------------
IdePage_Enter:
	pop		ax						; our return address
	push	BYTE 40h
	pop		ds
	sub		sp, FRAME_size
	mov		bp, sp
	jmp		ax

IdePage_Exit:						; jmp here: drop the frame, back to the framework
	add		sp, FRAME_size
	jmp		MR_PageDone

;--------------------------------------------------------------------
; +6: draw the page
;--------------------------------------------------------------------
IdePage_Draw:
	call	IdePage_Enter
	call	IdePage_SenseCard		; what is there now (setup can run before POST's look)
	mov		si, IdePage_Text
.NextText:
	cs lodsw						; AL = col, AH = row
	test	ax, ax
	jz		.TextDone
	xchg	dx, ax
	mov		ah, STYLE | STYLE_DICT
	call	IdePage_PrintSI
	cs lodsb
	cbw
	add		si, ax
	jmp		.NextText
.TextDone:
	call	IdePage_ShowAll
	jmp		IdePage_Exit

; Every item's value, unselected (FRAME.bItem kept)
IdePage_ShowAll:
	push	WORD [bp+FRAME.bItem]
	mov		cx, ITEM_COUNT
.NextItem:
	push	cx
	dec		cx
	mov		[bp+FRAME.bItem], cl
	call	IdePage_Unhighlight
	pop		cx
	loop	.NextItem
	pop		WORD [bp+FRAME.bItem]
	ret

;--------------------------------------------------------------------
; +0Ah: the page's key loop
;--------------------------------------------------------------------
IdePage_Interact:
	call	IdePage_Enter
	mov		si, MR_EDITFOOT		; the footer while editing, as MR's pages set it
	call	MR_Help
	call	IdePage_GetCardPioToAX
	mov		[bp+FRAME.wOld], ax
	mov		BYTE [bp+FRAME.bItem], 0
	call	IdePage_Highlight
.Loop:
	mov		si, IdePage_Keys
	call	MR_KeyDispatch
	jmp		.Loop

IdePage_GetCardPioToAX:
	mov		al, [CM_CARD]
	mov		ah, [CM_PIO]
	ret

IdePage_Down:
	mov		al, 1
	jmp		IdePage_Move
IdePage_Up:
	mov		al, -1
IdePage_Move:						; past the items that can't be changed (a
	push	ax						; None or Auto drive's settings, N/A rows)
	call	IdePage_Unhighlight
	pop		ax
	mov		cx, ITEM_COUNT			; at most once round
.Again:
	push	ax
	add		al, [bp+FRAME.bItem]
	jns		.NotBelowFirst
	mov		al, ITEM_COUNT - 1
.NotBelowFirst:
	cmp		al, ITEM_COUNT
	jb		.Store
	xor		ax, ax
.Store:
	mov		[bp+FRAME.bItem], al
	call	IdePage_ItemToSI
	call	IdePage_IsLocked		; ZF set: locked
	pop		ax
	loopz	.Again
	jmp		IdePage_Highlight

; + and -: step through the values, wrapping. The controller steps
; through IdePage_CardOrder, looking for each (Card_Sense) as it comes.
IdePage_Plus:
	push	BYTE 1
	jmp		IdePage_Step
IdePage_Minus:
	push	BYTE -1
IdePage_Step:
	call	IdePage_GetValue		; EAX = value, EDX = mask, CS:SI = item
	pop		di						; +1 or -1
	call	IdePage_IsLocked
	jz		IdePage_Ret
	movsx	edi, di
	call	IdePage_IsCard
	je		.Card
	call	IdePage_TopToECX
	add		eax, edi
	js		.ToTop					; below 0: the top value
	cmp		eax, ecx
	jbe		IdePage_SetAndShow
	xor		eax, eax				; past the top: 0
	jmp		IdePage_SetAndShow
.ToTop:
	xchg	eax, ecx
	jmp		IdePage_SetAndShow
.Card:
	cmp		al, CARD_AUTO
	ja		.Look
	mov		al, 0					; Autodetect, whichever chip
.Look:
	mov		si, IdePage_CardOrder
	mov		cx, CARD_COUNT
.Find:
	cmp		al, [cs:si]
	je		.Found
	inc		si
	loop	.Find
	mov		si, IdePage_CardOrder	; not in the list: from the first
.Found:
	add		si, di
	cmp		si, IdePage_CardOrder
	jae		.NotBelow
	add		si, CARD_COUNT
.NotBelow:
	cmp		si, IdePage_CardOrder + CARD_COUNT
	jb		.InList
	sub		si, CARD_COUNT
.InList:
	mov		al, [cs:si]
	call	IdePage_SenseAL
	jmp		IdePage_SetAndShow

; ?: detects the drives. Each position: Type Auto when a drive answers
; IDENTIFY, None when not (I13 then skips it). The controller stays as it
; is (its own row detects it); nothing with it Disabled or none found.
IdePage_Detect:
	call	Ide_NoCtrl
	jz		IdePage_Ret
	mov		bx, CM_DRIVES
.NextDrive:
	call	IdePage_IdentifyChs		; CF set: no drive
	mov		ah, 0					; Auto
	jnc		.Answered
	mov		ah, 2					; None
.Answered:
	mov		al, [bx]
	and		al, ~3
	or		al, ah
	mov		[bx], al
	add		bx, 4
	cmp		bx, CM_DRIVES + 4*4
	jb		.NextDrive
IdePage_Refresh:					; every value again, the selected one highlighted
	call	IdePage_ShowAll
	jmp		IdePage_Highlight

; Digits and Backspace edit numbers, as shown (heads are stored minus 1)
IdePage_Digit:						; AL = '0'..'9'
	sub		al, '0'
	movzx	ebx, al
	call	IdePage_GetShownNumber	; ZF clear: not a number
	jnz		IdePage_Ret
	imul	eax, eax, 10
	add		eax, ebx
	cmp		eax, edx
	jbe		IdePage_SetShownNumber
	xchg	eax, ebx				; too big: start again with this digit
	jmp		IdePage_SetShownNumber

IdePage_Backspace:
	call	IdePage_GetShownNumber
	jnz		IdePage_Ret
	xor		edx, edx
	mov		ecx, 10
	div		ecx
IdePage_SetShownNumber:
	cmp		BYTE [cs:si+ITEM.bKind], K_NUM1
	jne		IdePage_SetAndShow
	dec		eax
	jns		IdePage_SetAndShow
	xor		eax, eax
	; Fall to IdePage_SetAndShow

; EAX = new value for the selected item
IdePage_SetAndShow:
	call	IdePage_ItemToSI
	cmp		BYTE [cs:si+ITEM.bKind], K_FLOPPY
	jne		.NotFloppy
	cmp		al, 5					; not a CMOS 10h type: one more step (EDI = +1 or -1)
	jne		.NotFloppy
	add		eax, edi
.NotFloppy:
	mov		bx, [cs:si+ITEM.wAddr]
	cmp		BYTE [cs:si+ITEM.bKind], K_TYPE
	jne		.Store
	cmp		al, 1					; to User: start from the drive's own CHS;
	ja		.Store					; to Auto: its CHS, for show
	jb		.Identify
	mov		dl, [bx]				; it was User already: keep its CHS
	and		dl, 3
	cmp		dl, 1
	je		.Store
.Identify:
	call	IdePage_IdentifyChs
.Store:
	mov		cl, [cs:si+ITEM.bShift]
	call	IdePage_MaskToEDX
	shl		edx, cl
	shl		eax, cl
	and		eax, edx
	not		edx
	and		[bx], edx
	or		[bx], eax
	mov		cx, 0105h				; a new type: the row's mode, block and CHS
	cmp		BYTE [cs:si+ITEM.bKind], K_TYPE	; (5 items on) lock, unlock, change
	je		.Redraw
	call	IdePage_IsCard			; a new card: everything after it can go
	jne		IdePage_Highlight		; "N/A" or back (None locks the drive rows)
	jmp		IdePage_Refresh
.Redraw:
	push	WORD [bp+FRAME.bItem]
	add		[bp+FRAME.bItem], ch
	mov		ch, 0
.NextChs:
	push	cx
	call	IdePage_Unhighlight
	pop		cx
	inc		BYTE [bp+FRAME.bItem]
	loop	.NextChs
	pop		WORD [bp+FRAME.bItem]
	; Fall to IdePage_Highlight

IdePage_Highlight:
	mov		ah, STYLE | STYLE_HL
	jmp		IdePage_ShowItem
IdePage_Unhighlight:
	mov		ah, STYLE
	; Fall to IdePage_ShowItem

;--------------------------------------------------------------------
; Prints the selected item's value. AH = style.
;--------------------------------------------------------------------
IdePage_ShowItem:
	push	ax
	push	ss
	pop		es
	lea		di, [bp+FRAME.szValue+1]
	call	IdePage_GetValue		; EAX = value, CS:SI = item
	push	si
	movzx	bx, BYTE [cs:si+ITEM.bKind]
	cmp		bl, K_NUM
	jae		.Number
	movzx	cx, BYTE [cs:bx+IdePage_Widths]
	call	IdePage_IsLocked
	jnz		.Open
	mov		si, IdePage_NA			; prefetch, PIO with no VLB chip
	cmp		bl, K_TYPE
	jb		.Auto
	ja		.ModeBlock
	mov		si, IdePage_Type		; controller None: the drive's type shows None
	mov		al, 2
	jmp		.Index
.Open:
	add		bx, bx
	mov		si, [cs:bx+IdePage_Lists]
	cmp		bl, 2*K_OFFON
	jne		.NotOffOn
	xor		al, 1
.NotOffOn:
	cmp		bl, 2*K_PIO
	jne		.NotPio
	sub		al, 1
	jb		.Auto
	add		al, '0'
	mov		cl, 3
	cmp		al, '5'					; the fastest level shows as "4+"
	jne		.PioDigit
	mov		ax, '4+'
	stosb
	mov		al, ah
	dec		cx
.PioDigit:
	stosb
	mov		al, ' '
	jmp		.Fill
.NotPio:
	cmp		bl, 2*K_CARD
	jne		.Index
	call	IdePage_CardToCSSI		; CS:SI = Pascal name, 16 at most
	cs lodsb
	mov		cl, al
	sub		al, 16
	neg		al
	cs rep movsb
	mov		cl, al
	mov		al, ' '
	jmp		.Fill
.ModeBlock:							; controller Disabled or none found, or type None: "-";
	cmp		bl, K_FLOPPY			; type Auto: the value ? read, as it is
	jae		.Auto					; (floppies: N/A)
	call	IdePage_ShowsDash
	mov		si, IdePage_Dash
	jne		.Open
.Auto:
	xor		ax, ax
.Index:
	mul		cl
	add		si, ax
	cs rep movsb
	jmp		.Done

.Number:							; right-aligned, 5 wide. Type User: to edit; Auto:
	mov		cx, 4					; what ? (or choosing Auto) read from the drive,
	call	IdePage_IsLocked		; if anything; otherwise "-"
	jnz		.ShowNumber
	call	IdePage_ShowsChs
	jnz		.ShowNumber
	mov		al, ' '
	rep stosb
	mov		al, '-'
	stosb
	jmp		.Done
.ShowNumber:
	cmp		bl, K_NUM1
	jne		.NotPlusOne
	inc		eax
.NotPlusOne:
	inc		cx
	call	IdePage_Number
	jmp		.Done
.Fill:
	rep stosb
.Done:
	pop		si
	lea		ax, [bp+FRAME.szValue+1]
	sub		di, ax
	xchg	ax, di
	mov		[bp+FRAME.szValue], al
	mov		dl, [cs:si+ITEM.bCol]
	mov		dh, [cs:si+ITEM.bRow]
	pop		ax
	call	IdePage_PrintValue
	jmp		IdePage_ShowSize		; on a drive's row, its Size too

; In the INT 13h gap after vlbide (.idecode): page 7 is full
SECTION .idecode

;--------------------------------------------------------------------
; IdePage_Leave (PgUp, Esc)
;	With changed card or PIO settings, sets the card up with the safety
;	test. Three ways it can go besides a pass:
;	  - the chosen chip isn't there, or the test fails: the old settings
;	    go back, and the footer says which until a key
;	  - only 32-bit failed: the new timing stays, 32-bit Mode goes Off on
;	    the page, and the footer says so until a key
;--------------------------------------------------------------------
IdePage_Leave:
	pop		ax						; return into .Loop
%ifdef PAGE_DEBUG
	pusha
	mov		ax, ss
	call	.Hex
	mov		ax, sp
	call	.Hex
	popa
	jmp		.DebugDone
.Hex:
	mov		cx, 4
.Nib:
	rol		ax, 4
	push	ax
	and		al, 0Fh
	add		al, 90h
	daa
	adc		al, 40h
	daa
	mov		ah, 0Eh
	mov		bx, 7
	int		10h
	pop		ax
	loop	.Nib
	ret
.DebugDone:
%endif
	call	IdePage_Unhighlight
	call	IdePage_GetCardPioToAX
	mov		cx, [bp+FRAME.wOld]
	xor		cx, ax
	and		cx, MASK_CARDPIO
	jz		IdePage_Exit
	call	VlbGlue_SetAndTestInAX	; CF set: failed, the chip is at its slowest
	jnc		.Passed
	mov		si, IdePage_NotFound
	inc		al						; FFh: the chip isn't there
	jz		.Restore
	mov		si, IdePage_Failed
.Restore:
	mov		ax, [bp+FRAME.wOld]
	mov		[CM_CARD], al
	mov		[CM_PIO], ah			; Boot-Seq's bits didn't change on this page
	push	si
	call	VlbGlue_SetAndTestInAX	; the old ones back
	pop		si
	jmp		.Tell
.Passed:
	cmp		cl, [CM_CARD]
	je		IdePage_Exit
	mov		[CM_CARD], cl			; 32-bit went off
	cmp		al, ID_ADD2				; the ADD2's bit: the page shows N/A anyway
	je		IdePage_Exit
	mov		si, IdePage_No32
.Tell:
	push	si
	call	IdePage_ShowAll			; the values as they are now
	pop		si
	call	MR_Help
	mov		ah, 10h
	int		16h
	jmp		IdePage_Exit

; Help lines (MR_Help expands MR BIOS's help words: 00h n)
IdePage_NotFound:	PSTR	{"Not saved: no controller found.", 0, MR_H_PRESSKEY}
IdePage_Failed:		PSTR	{"Not saved: controller test failed.", 0, MR_H_PRESSKEY}
IdePage_No32:		PSTR	{"32-bit test failed: set to Off.", 0, MR_H_PRESSKEY}

;--------------------------------------------------------------------
; IdePage_IdentifyChs
;	Reads IDENTIFY from a drive (16-bit, drive interrupts off) and puts
;	its cylinders, heads and sectors (words 1, 3, 6) in the 3 bytes after
;	its type byte. Nothing changes if no drive answers or the values are
;	out of range; cylinders above 16383 are cut to 16383.
;	Parameters:
;		BX:		the drive's type byte in the CMOS copy (CM_DRIVES + 4n)
;		DS:		40h
;	Returns:
;		CF:		Set if the drive didn't answer IDENTIFY
;	Corrupts registers:
;		Nothing
;--------------------------------------------------------------------
IdePage_IdentifyChs:
	pushad
	push	es
	call	Ide_IdentifyStart		; CX = 0: CH = 0, no answer (yet)
	push	dx
	jc		.Done
	sub		dx, 7					; data
	sub		sp, 512					; the 256 words on the stack
	mov		di, sp
	push	ss
	pop		es
	inc		ch						; 256
	rep insw
	mov		bp, sp
	mov		si, [bp+2*1]			; cylinders
	mov		di, [bp+2*3]			; heads
	mov		cx, [bp+2*47]			; CL: the largest block
	mov		dx, [bp+2*49]			; DH bit 1: LBA
	mov		bp, [bp+2*6]			; sectors
	add		sp, 512
	mov		ch, 1					; answered
	; Mode and Block as Auto picks them at boot (shown while the type is
	; Auto). Mode: CHS to 1024 cylinders, then LBA, or ECHS without
	mov		al, 1
	cmp		si, 1024
	jbe		.Mode
	inc		ax
	test	dh, 2
	jz		.Mode
	inc		ax
.Mode:								; Block: 1 off, 2-8 = 1, 2 .. 64 sectors:
	mov		ah, 1					; the drive's largest, 64 at most
	movzx	dx, cl
	cmp		dl, 64
	jbe		.Max
	mov		dl, 64
.Max:
	bsr		dx, dx					; ZF: no READ MULTIPLE
	jz		.Block
	add		dl, 2
	mov		ah, dl
.Block:
	shl		al, 2
	shl		ah, 4
	or		al, ah
	mov		dl, [bx]
	and		dl, 3					; the type stays
	or		dl, al
	cmp		si, 16383
	jbe		.CylOk
	mov		si, 16383
.CylOk:
	dec		di						; heads - 1: 0-15
	cmp		di, 15
	ja		.Done
	dec		bp						; sectors 1-63
	cmp		bp, 62
	ja		.Done
	inc		bp
	movzx	eax, bp
	shl		eax, 4
	or		ax, di
	shl		eax, 14
	or		ax, si
	shl		eax, 8
	mov		al, dl					; type, mode, block
	mov		[bx], eax
.Done:
	pop		dx
	call	Ide_IdentifyEnd
	cmp		ch, 1					; CF set: CH = 0, no answer
	pop		es
	popad
	ret

SECTION .entry						; .idecode is full: the shared space

;--------------------------------------------------------------------
; Ide_IdentifyStart
;	Sends IDENTIFY DEVICE to a drive, with drive interrupts off, and
;	waits for its data. Ide_IdentifyEnd turns interrupts back on.
;	Parameters:
;		BX:		the drive's type byte in the CMOS copy (CM_DRIVES + 4n):
;				n bit 0 slave, bit 1 secondary channel
;	Returns:
;		DX:		the status port (1F7h or 177h); the data is at DX - 7
;		CX:		0
;		CF:		Set if the drive didn't answer
;	Corrupts registers:
;		EAX, upper ECX
;	.Pos: the same with AL = 4n (the safety test's drives)
;--------------------------------------------------------------------
Ide_IdentifyStart:
	mov		ax, bx
	sub		ax, CM_DRIVES			; 4n
.Pos:
	call	Ide_Select
	jc		.Return
	mov		al, 0ECh				; IDENTIFY DEVICE
	call	Ide_Command
	jc		.Return
	and		al, 9					; ERR, DRQ
	cmp		al, 8
	je		.Return					; CF clear
	stc
.Return:
	mov		cx, 0					; keeps CF
	ret

SECTION .glue						; fills .glue's gap

;--------------------------------------------------------------------
; Ide_Select
;	Selects a drive, with drive interrupts off (nIEN), and checks it's
;	there to take a command: not floating (FFh), not busy, and its
;	registers keep what's written to them (Ide_Echo).
;	Parameters:
;		AL:		4n: n bit 0 slave, bit 1 secondary channel
;	Returns:
;		DX:		the status port (1F7h or 177h)
;		CF:		Set if no drive is there
;	Corrupts registers:
;		EAX, ECX
;--------------------------------------------------------------------
Ide_Select:
	mov		dx, 1F7h				; status, primary
	test	al, 8
	jz		.Primary
	mov		dl, 77h					; 177h, secondary
.Primary:
	shl		al, 2					; bit 4: slave
	and		al, 10h
	or		al, 0A0h
	xchg	cx, ax
	add		dx, 1FFh				; device control, 3F6h / 376h
	mov		al, 2					; nIEN
	out		dx, al
	sub		dx, 200h				; drive and head, 1F6h / 176h
	mov		al, cl
	out		dx, al
	inc		dx
	in		al, dx
	inc		al
	stc
	jz		.Return					; FFh: nothing on the bus
	call	Ide_WaitNotBusy
	jnc		Ide_Echo
.Return:
	ret

; DX = status port, AL = a command: sends it and waits for BSY to clear
; (AL = status, CF set on timeout; corrupts ECX)
Ide_Command:
	out		dx, al
	in		al, dx					; 400 ns for BSY to come up
	in		al, dx
	in		al, dx
	in		al, dx
	jmp		Ide_WaitNotBusy

SECTION .entry

; DX = status port, a drive selected and not busy: CF set unless the
; sector count and number registers keep what's written to them. An empty
; channel can read back the last value written, or a status that looks
; like an answer to IDENTIFY (phantom drives, seen on the 2015PL's empty
; secondary channel). Keeps every register.
Ide_Echo:
	push	ax
	sub		dx, 5					; sector count
	mov		al, 55h
	out		dx, al
	inc		dx						; sector number
	mov		al, 0AAh
	out		dx, al
	dec		dx
	in		al, dx
	mov		ah, al
	inc		dx
	in		al, dx
	add		dx, 4
	cmp		ax, 55AAh
	pop		ax
	je		.Ret					; CF clear
	stc
.Ret:
	ret

SECTION .idecode

; DX = status port: interrupts back on, after clearing a pending one
Ide_IdentifyEnd:
	in		al, dx
	add		dx, 1FFh
	mov		al, 0
	out		dx, al
	ret

;--------------------------------------------------------------------
; IdePage_IsLocked
;	Parameters:
;		CS:SI:	the item
;		DS:		40h
;	Returns:
;		ZF:		Set if the item is shown as "N/A", "None" or "-" and can't
;				be changed: the CHS of a drive whose type isn't User; with
;				Legacy, prefetch and PIO; prefetch on a chip with no
;				prefetch bit; 32-bit on the ADD2; with Disabled, or no
;				controller found, all of those and every drive item (stored
;				values kept). The Controller item never is.
;	Corrupts registers:
;		Nothing
;--------------------------------------------------------------------
IdePage_IsLocked:
	push	eax
	push	ebx
	movzx	bx, BYTE [cs:si+ITEM.bKind]
	cmp		bl, K_TYPE
	jb		.Vlb
	cmp		bl, K_FLOPPY
	je		.Floppy
	cmp		bl, K_STEP
	je		.Floppy
	call	Ide_NoCtrl				; a drive item: locked with Disabled,
	jz		.Return					; or none found
	cmp		bl, K_NUM
	jae		.Chs
	cmp		bl, K_TYPE + 1
	jb		.Return					; ZF clear: the type
	mov		bx, [cs:si+ITEM.wAddr]	; mode, block: locked while the type is
	mov		al, [bx]				; Auto (boot picks them; ? shows them)
	and		al, 3					; or None (they show "-")
	jz		.Return
	cmp		al, 2
	jmp		.Return
.Floppy:
	test	BYTE [CM_FLOPPYCFG], 8	; floppies: no controller, N/A
	jmp		.Return
.Vlb:
	dec		bx						; K_ONOFF, K_OFFON, K_PIO: 0-2
	cmp		bl, 2
	ja		.Return					; ZF clear
	shl		bx, 2
	mov		ebx, [cs:bx+IdePage_Locks]
	movzx	eax, BYTE [CM_CARD]
	test	al, al
	js		.NoIde
	and		al, 1Fh
	dec		ax						; chip id
	cmp		al, CARD_LAST
	jb		.Qdi
	cmp		al, CARD_OFF - 1
	mov		al, 16					; Legacy (0, 17-29, 31)
	jne		.Chip
.NoIde:
	mov		al, 17					; Disabled, or none found
	jmp		SHORT .Chip
.Qdi:
	test	al, al					; the QDI chip, sensed as a QD6500 (config
	jnz		.Chip					; bits 7-6 = 11): bit 18, no prefetch
	cmp		BYTE [BS_CHIP], 1
	jne		.Chip
	mov		ah, [BS_INFO]
	and		ah, 0C0h
	cmp		ah, 0C0h
	mov		ah, 0
	jne		.Chip
	mov		al, 18
.Chip:
	bt		ebx, eax				; bits 0-15 chip ids, 16 ISA compatible, 17 None,
									; 18 the QD6500
	setnc	al
	jmp		.Test
.Chs:
	mov		bx, [cs:si+ITEM.wAddr]
	mov		al, [bx-1]				; the drive's type byte
	and		al, 3
	cmp		al, 1					; User
	sete	al
.Test:
	test	al, al					; ZF set: locked
.Return:
	pop		ebx
	pop		eax
	ret

SECTION .entry

; CS:SI = a locked CHS item: ZF clear if it shows a number anyway, its
; drive being Auto with the CHS that ? read (the controller there and
; not Disabled), in mode CHS or ECHS; ZF set: "-" (also for mode LBA)
IdePage_ShowsChs:
	call	Ide_NoCtrl
	jz		.Ret
	push	eax
	push	bx
	mov		bx, [cs:si+ITEM.wAddr]	; the CHS items' address: the type byte + 1
	mov		eax, [bx-1]				; type byte, then the CHS
	pop		bx
	test	al, 3					; Auto
	jnz		.Dash
	not		al
	test	al, 0Ch					; mode LBA (3)
	jz		.Dash
	shr		eax, 8					; ZF clear: some CHS
	jmp		.Return
.Dash:
	cmp		al, al
.Return:
	pop		eax
.Ret:
	ret

SECTION .hooks						; fills .hooks' gap, before .vlb3

; ZF set if the controller is Disabled, or none was found (CMOS 3Eh);
; keeps every register
Ide_NoCtrl:
	push	ax
	mov		al, [CM_CARD]
	and		al, 9Fh					; bit 7 none found, bits 0-4 the card
	cmp		al, 80h
	jb		.Card
	mov		al, CARD_OFF			; none found: as Disabled
.Card:
	cmp		al, CARD_OFF
	pop		ax
	ret

SECTION .idecode

; Per kind, the cards it's locked on: bit n chip id n, bit 16 Legacy,
; bit 17 Disabled or none found (everything N/A), bit 18 the QD6500
IdePage_Locks:
	dd	1 << ID_ADD2 | 1 << 17		; 32-bit: the Dataworld ADD2, None
	dd	111_0001_0101_1010_0000b		; prefetch: QD6500, None, ISA, ATronics,
									; Promise, SiS VL-IDE (Set_Sis never sets it:
									; hung the 83C601), Lion3+, UMC (no prefetch bit)
	dd	11b << 16					; PIO: Legacy, Disabled

SECTION .page7

; MR_Print, keeping every register
IdePage_PrintSI:
	pusha
	call	MR_Print
	popa
IdePage_Ret:
	ret

;--------------------------------------------------------------------
; IdePage_GetValue
;	Returns:
;		EAX:	the selected item's value
;		EDX:	its mask, unshifted
;		CS:SI:	the item
;	Corrupts registers:
;		BX, CL
;--------------------------------------------------------------------
IdePage_GetValue:
	call	IdePage_ItemToSI
	mov		bx, [cs:si+ITEM.wAddr]
	mov		eax, [bx]
	mov		cl, [cs:si+ITEM.bShift]
	shr		eax, cl
	call	IdePage_MaskToEDX
	and		eax, edx
	cmp		BYTE [cs:si+ITEM.bKind], K_NUM
	jae		.Return
	cmp		al, [cs:si+ITEM.bMax]	; a list value out of range (old CMOS
	ja		.Invalid				; bytes) shows and steps as Auto
	call	IdePage_IsCard
	jne		.Return
	cmp		al, CARD_OFF
	je		.Return
	test	al, al					; 0: Autodetect, none found yet
	jz		.Return
	dec		al
	cmp		al, CARD_AUTO			; 1-16: Autodetect
	inc		al						; (keeps CF)
	jb		.Return
	mov		al, CARD_NONE			; 17-29: Legacy
	ret
.Invalid:
	xor		eax, eax
.Return:
	ret

; As IdePage_GetValue, and ZF set if it's a number: then EAX and EDX
; are the number as shown and its top value
IdePage_GetShownNumber:
	push	ebx
	call	IdePage_GetValue
	pop		ebx
	call	IdePage_IsLocked
	jz		.Locked
	cmp		BYTE [cs:si+ITEM.bKind], K_NUM
	jb		.Return			; ZF clear
	cmp		BYTE [cs:si+ITEM.bKind], K_NUM1
	jne		.Number
	inc		eax
	inc		edx
.Number:
	cmp		al, al					; ZF set
.Return:
	ret
.Locked:
	test	si, si					; ZF clear: the item table isn't at 0
	ret

; IdePage_IsLocked is in .idecode

IdePage_MaskToEDX:					; EDX = (1 << bits) - 1, CL kept
	push	cx
	mov		cl, [cs:si+ITEM.bBits]
	xor		edx, edx
	inc		dx
	shl		edx, cl
	dec		edx
	pop		cx
	ret

IdePage_ItemToSI:
	movzx	si, BYTE [bp+FRAME.bItem]
	shl		si, 3					; ITEM_size
	add		si, IdePage_Items
	ret

IdePage_IsCard:						; ZF set if CS:SI is the card item
	cmp		si, IdePage_Items + ITEM_CARD * ITEM_size
	ret

; ECX = the top value for + and -: the list's, or the field's mask
IdePage_TopToECX:
	movzx	ecx, BYTE [cs:si+ITEM.bMax]
	jecxz	.Mask
	ret
.Mask:
	mov		ecx, edx
	ret

; MR BIOS's Summary page, Fixed 80 and Fixed 81 (6242h): the BIOS drive's
; type on the Storage page. Drive 80h is the first position that isn't
; None, 81h the second, in I13's order (primary master, primary slave,
; secondary master, secondary slave).
SECTION .glue

MR_NONE			equ	43CCh	; " None "

;--------------------------------------------------------------------
; Summ_FixedType (for 6242h)
;	Parameters:
;		BX:		0 for Fixed 80, 1 for Fixed 81
;		DS:		40h
;	Returns:
;		CX:		" Auto ", " User " or " None " (CS), for MR BIOS to print
;		ZF:		Set (MR BIOS then prints CX and nothing more)
;	Corrupts registers:
;		AL, BX
;--------------------------------------------------------------------
Summ_FixedType:
	push	si
	mov		si, CM_DRIVES
	mov		cx, MR_NONE
	call	Ide_NoCtrl				; controller Disabled or none found: no drives
	jz		.Done
.Next:
	mov		al, [si]
	and		al, 3
	cmp		al, 2					; None
	je		.Skip
	dec		bx
	jns		.Skip
	mov		cx, Summ_Auto
	test	al, al
	jz		.Done
	mov		cx, Summ_User
	jmp		.Done
.Skip:
	add		si, 4
	cmp		si, CM_DRIVES + 16
	jb		.Next
.Done:
	pop		si
	cmp		al, al
	ret

SECTION .page7
Summ_Auto:	PSTR	" Auto "
Summ_User:	PSTR	" User "

SECTION .entry

;--------------------------------------------------------------------
; IdePage_SenseAL
;	Looks for the controller a new Controller value stands for, as POST
;	does (Card_Sense), and notes in CMOS 3Eh bit 7 whether one is there.
;	Parameters:
;		AL:		the value
;		DS:		40h
;	Returns:
;		EAX:	the value to store: VLB Autodetect's is the chip found
;	Corrupts registers:
;		Nothing else
;--------------------------------------------------------------------
IdePage_SenseAL:
	call	Card_Sense
	pushf
	and		BYTE [CM_CARD], 7Fh
	popf
	jnc		.Seen
	or		BYTE [CM_CARD], 80h
.Seen:
	movzx	eax, al
	ret

SECTION .idecode

;--------------------------------------------------------------------
; IdePage_CardToCSSI
;	The Controller item's name, and to its right what was found: VLB
;	Autodetect's chip (or "No VLB chip"), "None found" with no
;	controller, nothing for Legacy or Disabled.
;	Parameters:
;		AL:		the value, as IdePage_GetValue gives it
;		DS:		40h
;	Returns:
;		CS:SI:	"Disabled", "Legacy" or "VLB Autodetect" (Pascal)
;	Corrupts registers:
;		Nothing else
;--------------------------------------------------------------------
IdePage_CardToCSSI:
	pusha
	mov		dx, ROW_CARD << 8 | COL_FOUND
	mov		ah, STYLE | STYLE_DICT
	mov		si, IdePage_Blank
	call	IdePage_PrintSI
	cmp		al, CARD_OFF
	je		.Named
	mov		si, IdePage_NoneFound
	test	BYTE [CM_CARD], 80h
	jnz		.Print
	cmp		al, CARD_LAST
	ja		.Named					; Legacy
	mov		si, IdePage_NoChip
	sub		al, 1
	jb		.Print
	call	VlbGlue_ChipNameToCSSI
.Print:
	mov		ah, STYLE
	call	IdePage_PrintSI
.Named:
	popa
	mov		si, Card_None			; "Disabled"
	cmp		al, CARD_OFF
	je		.Return
	mov		si, BS_Isa				; "Legacy"
	cmp		al, CARD_AUTO
	ja		.Return
	mov		si, IdePage_Auto
.Return:
	ret

SECTION .names						; the rest of .names' gap
IdePage_Auto:		PSTR	"VLB Autodetect"
IdePage_NoChip:		PSTR	"No VLB chip"
SECTION .entry
IdePage_NoneFound:	PSTR	"None found"
IdePage_Blank:		PSTR	{15, 2}		; 17 spaces, through MR BIOS's word list

; ZF set if the selected Mode or Block item shows "-": its drive's type
; is None, or the controller is Disabled or none was found (DH corrupted)
IdePage_ShowsDash:
	push	bx
	push	si
	call	IdePage_ItemToSI
	mov		bx, [cs:si+ITEM.wAddr]	; the drive's type byte
	mov		dh, [bx]
	and		dh, 3
	cmp		dh, 2					; None
	je		.Return
	call	Ide_NoCtrl
.Return:
	pop		si
	pop		bx
	ret

SECTION .drvline

; The controller as set, looked for again: VLB Autodetect's chip and
; CMOS 3Eh bit 7 as found now (MR BIOS can run setup before Hook_Post)
IdePage_SenseCard:
	mov		al, [CM_CARD]
	and		al, 1Fh
	call	IdePage_SenseAL
	and		BYTE [CM_CARD], ~1Fh
	or		[CM_CARD], al
	ret

SECTION .entry

;--------------------------------------------------------------------
; IdePage_ShowSize
;	After the Type item, or a User drive's CHS item, is printed: that
;	drive's Size and Name at the right of its row, read live from the
;	drive (nothing is kept). Type Auto: the size from IDENTIFY (LBA48,
;	LBA28, else CHS sectors); only for a drive whose CHS ? (or choosing
;	Auto) filled in, so no IDENTIFY goes to a position never found.
;	Type User: the size from its CHS as set, the name if the drive
;	answers. "-" and no name: type None, no answer, or the controller
;	Disabled or none found. Binary units, as the boot line (2048 sectors
;	a MB): "99MB" up to 9999 MB, then "37GB".
;	Parameters:
;		CS:SI:	the item just printed
;		DH:		its row
;		SS:BP:	FRAME
;		DS:		40h
;	Corrupts registers:
;		EAX, EBX, ECX, EDX, SI, DI, ES
;--------------------------------------------------------------------
IdePage_ShowSize:
	mov		al, [cs:si+ITEM.bKind]
	cmp		al, K_TYPE
	je		.Row
	cmp		al, K_NUM
	jb		.Ret
	mov		bx, [cs:si+ITEM.wAddr]	; a CHS item: only a User drive's
	test	BYTE [bx-1], 1			; (its size comes from them)
	jz		.Ret
.Row:
	push	dx
	movzx	bx, dh
	shl		bx, 2
	add		bx, CM_DRIVES - 4*ROW_DRIVE	; the type byte
	call	Ide_NoCtrl
	jz		.NoName
	test	BYTE [bx], 2			; None
	jnz		.NoName
	mov		ecx, [bx]
	shr		ecx, 8					; the CHS
	test	BYTE [bx], 1
	jnz		.User
	test	ecx, ecx
	jz		.NoName					; Auto, nothing found by ?
	call	IdePage_ShowName		; EAX = its sectors
	jnc		.Text
	jmp		SHORT .Dash
.User:
	push	ecx
	call	IdePage_ShowName		; the name, if it answers
	pop		ecx
	mov		eax, ecx				; cylinders x heads x sectors
	and		eax, 3FFFh
	shr		ecx, 14
	movzx	edx, cl
	and		dl, 15
	inc		dx
	mul		edx
	shr		ecx, 4
	mul		ecx
	jmp		SHORT .Text
.NoName:
	call	IdePage_ShowName.Blank
.Dash:
	or		eax, -1
.Text:
	push	ss
	pop		es
	lea		di, [bp+FRAME.szValue+1]
	mov		BYTE [bp+FRAME.szValue], 7
	cmp		eax, -1
	je		.DashText
	shr		eax, 11					; MB
	mov		cx, 'MB'
	cmp		eax, 10000
	jb		.Num
	shr		eax, 10
	mov		cx, 'GB'
.Num:
	push	cx
	mov		cx, 5
	call	IdePage_Number
	pop		ax
	stosw
	jmp		SHORT .Print
.DashText:
	mov		cx, 6
	mov		al, ' '
	rep stosb
	mov		al, '-'
	stosb
.Print:
	pop		dx						; the row (IdePage_Number corrupts DX)
	mov		dl, COL_SIZE
	mov		ah, STYLE
	call	IdePage_PrintValue
.Ret:
	ret

;--------------------------------------------------------------------
; IdePage_ShowName
;	Reads a drive's IDENTIFY (on the stack) and prints its model's first
;	17 characters in the Name column; blanks it if the drive doesn't
;	answer (.Blank: blanks it, no IDENTIFY).
;	Parameters:
;		BX:		the drive's type byte in the CMOS copy
;		DH:		its row
;		DS:		40h
;	Returns:
;		EAX:	its sectors: LBA48 (FFFFFFFEh from 2 TB), LBA28, else CHS
;		CF:		Set if it didn't answer
;	Corrupts registers:
;		ECX, DX, SI, DI, ES
;--------------------------------------------------------------------
IdePage_ShowName:
	push	dx						; the row
	call	Ide_IdentifyStart		; DX = status, CX = 0
	jc		.NoAnswer
	push	dx
	sub		dx, 7					; data
	sub		sp, 512
	mov		di, sp
	push	ss
	pop		es
	inc		ch						; 256 words
	rep insw
	mov		di, sp
	mov		eax, [ss:di+2*60]		; LBA28 sectors
	test	BYTE [ss:di+2*83+1], 4	; word 83 bit 10: LBA48
	jz		.Lba28
	mov		eax, [ss:di+2*100]
	cmp		WORD [ss:di+2*102], 0
	je		.Lba28
	mov		eax, 0FFFFFFFEh			; 2 TB and up
.Lba28:
	test	eax, eax
	jnz		.Sized
	movzx	eax, WORD [ss:di+2*1]	; no LBA: cylinders x heads x sectors
	movzx	ecx, WORD [ss:di+2*3]
	mul		ecx
	mov		cx, [ss:di+2*6]
	mul		ecx
.Sized:
	push	eax
	lea		si, [di+2*27]			; the model: big-endian words
	mov		cx, 9					; 18 characters, 17 shown
.Char:
	mov		ax, [ss:si]
	xchg	al, ah
	cmp		al, ' '
	jae		.Lo
	mov		al, ' '
.Lo:
	cmp		ah, ' '
	jae		.Hi
	mov		ah, ' '
.Hi:
	mov		[ss:si], ax
	inc		si
	inc		si
	loop	.Char
	lea		si, [di+2*27-1]
	mov		BYTE [ss:si], 17		; a Pascal string in place
	mov		dx, [ss:di+512+2]		; the row
	mov		dl, COL_NAME
	mov		ah, STYLE | STYLE_DS
	push	ds
	push	ss
	pop		ds
	call	IdePage_PrintSI
	pop		ds
	pop		eax
	add		sp, 512
	pop		dx						; status
	push	eax
	call	Ide_IdentifyEnd
	pop		eax
	pop		dx
	clc
	ret
.NoAnswer:
	call	Ide_IdentifyEnd
	pop		dx
.Blank:
	mov		si, IdePage_Blank
	mov		dl, COL_NAME
	mov		ah, STYLE | STYLE_DICT
	call	IdePage_PrintSI
	stc
	ret


; EAX = a number, CX = width: right-aligned at ES:DI, DI after it
; (corrupts EAX, EBX, CX, EDX)
IdePage_Number:
	push	eax
	mov		al, ' '
	rep stosb
	pop		eax
	push	di
	mov		ebx, 10
.Digit:
	xor		edx, edx
	div		ebx
	add		dl, '0'
	dec		di
	mov		[es:di], dl
	test	eax, eax
	jnz		.Digit
	pop		di
	ret

; FRAME.szValue (SS:BP) printed at DX with style AH (keeps every register)
IdePage_PrintValue:
	push	ax
	push	si
	push	ds
	or		ah, STYLE_DS
	push	ss
	pop		ds
	lea		si, [bp+FRAME.szValue]
	call	IdePage_PrintSI
	pop		ds
	pop		si
	pop		ax
	ret
