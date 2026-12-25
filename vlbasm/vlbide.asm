; vlbide.asm - VL-bus IDE controller detection and PIO timing in 8086
; assembly (NASM), small enough for an option ROM (XTIDE Universal BIOS)
; or a system BIOS. PROTOTYPE: runs in the new BIOS; most chips not yet checked on
; hardware.
;
; It does what IDETEST's probes (common/detect.c) and VLBPIO's timing code
; (vlbpio/vlbpio.c) do, the same port sequences in the same order, without
; the text, the read-backs that only feed the report, and the /PF /PW
; options (VLBPIO's defaults are built in). It needs no RAM: what detection
; finds comes back in registers, for the caller to keep.
;
; Two entry points:
;
;   VLB_Detect      runs the probes in VLBPIO's order and stops at the
;                   first match.
;     out:  CF clear  AL = chip id (index into ChipTable)
;                     AH = chip info (see each probe)
;                     DX = the chip's port
;           CF set    no controller found
;     trashes BX, CX, SI, DI
;
;   VLB_Probe       runs one chip's probe (AL = chip id), for a BIOS
;                   that keeps only the id; out as VLB_Detect
;
;   VLB_Name        (with -DVLB_NAMES) AL = chip id -> CS:SI = its name
;
;   VLB_SetPio      sets the controller's timing for both drives of a
;                   channel.
;     in:   AL, AH, DX  as VLB_Detect returned them
;           BL = level 0-5: 0 the chip's slowest setting, 1-4 PIO 1-4
;                worked out from the bus clock, 5 the chip's fastest
;           BH = drive flags for the channel's drives: bit 0 master
;                lists PIO 3 or 4, bit 1 the slave does, bit 2 every
;                drive has IORDY; bit 4 set: the secondary channel (170h)
;           CL = VL-bus clock in MHz (25-50; 33 when unknown)
;           DI = the other channel's BL and BH, for the SiS VL-IDE, whose
;                one byte holds both channels' wait states and can't be
;                read back (BL above 5: not known, the slowest)
;     out:  CF clear  set; CF set  the chip doesn't time this channel,
;           nothing written. The primary: every chip but a QD6500
;           strapped to 170h. The secondary: the QD6580 with the
;           channel on, the UM8672F with the channel on (D4h bit 2), the
;           SiS VL-IDE (VLBPIO's /2), the 2015PL with the channel on (04h
;           bit 5), and the Lion3+, which turns its second port on
;           (register 6 bit 7) unless something else answers at 170h. No
;           other chip: not the CMD 640, nor a QD6500 strapped to 170h
;     trashes AX, BX, CX, DX, SI, DI
;
; Both keep DS, ES and BP, and keep the caller's interrupt flag (every
; CLI is a PUSHF/CLI ... POPF pair). Stack: under 20 bytes.
;
; Build options: define VLB_NO_<chip> to leave a chip out, e.g.
;   nasm -f bin -DVLB_NO_VIC -DVLB_NO_SIS407 vlbide.asm
; Chip ids are the order of ChipTable, so they change with the options.
;
; One-chip build: define VLB_ONLY=<chip> (QDI, ADI2, VIA, VIA496, CMD, ADD2,
; UMC, HOLTEK, LION3, SIS, OPTI, PROMISE, VIC, WINBOND, 2015PL, SIS407),
; e.g. nasm -f bin -DVLB_ONLY=OPTI vlbide.asm. Only that chip's code and
; the helpers it calls are built, with no chip table (its id is 0), and the
; active, recovery and address setup clocks for levels 1-4 come from tables
; worked out at assembly time for a 25, 33, 40 and 50 MHz bus (CL up to 25,
; 33, 40, above), instead of from the ATA timings at the clock in CL.
;
; Written in 2026 by Douglar.
; To the extent possible under law, the author has dedicated all copyright
; and related rights in this file to the public domain worldwide. It is
; distributed without any warranty. See CC0 1.0:
; https://creativecommons.org/publicdomain/zero/1.0/

        cpu     8086

%ifdef VLB_STANDALONE
        org     0
%endif

%ifdef VLB_ONLY
 %define VLB_ONE
 ; chip, routine suffix, clock ranges as in ChipTable (0: a level chip),
 ; then what it needs: SEC (times the secondary), NIB, W1, W1D, R1D, W4, R4
 ; (helpers), S14, S25 (address setup 1-4 or 2-5 clocks)
 %macro ONECHIP 3-*
  %ifnidn VLB_ONLY, %1
   %define VLB_NO_%1
  %else
   %define ONE_PROBE Probe_%2
   %define ONE_SET Set_%2
   ONERNG %3
   %rotate 3
   %rep %0 - 3
    %define NEED_%1
    %rotate 1
   %endrep
  %endif
 %endmacro
 %macro ONERNG 1-4
  %if %0 = 4
   %define ONE_RNG
   %define ONE_AMIN %1
   %define ONE_AMAX %2
   %define ONE_RMIN %3
   %define ONE_RMAX %4
  %endif
 %endmacro
 ONECHIP QDI, Qdi, {2, 17, 2, 15}, SEC, NIB
 ONECHIP ADI2, Adi2, {1, 16, 1, 16}, NIB, W4, R4
 ONECHIP VIA, Via, {1, 16, 1, 16}, NIB, W4
 ONECHIP VIA496, Via496, {1, 16, 1, 16}, NIB
 ONECHIP CMD, Cmd, {2, 16, 3, 17}, NIB, W4, R4, S25
 ONECHIP ADD2, Add2, {1, 16, 1, 16}, NIB, W1
 ONECHIP UMC, Umc, 0, SEC, W1D, R1D
 ONECHIP HOLTEK, Holtek, {2, 15, 2, 16}, NIB
 ONECHIP LION3, Lion3, {1, 16, 1, 16}, SEC, NIB, W1
 ONECHIP SIS, Sis, 0, SEC, NIB
 ONECHIP OPTI, Opti, {1, 16, 2, 17}, NIB, S14
 ONECHIP PROMISE, Promise, 0
 ONECHIP VIC, Vic, {2, 15, 2, 15}, NIB, W1
 ONECHIP WINBOND, Winbond, {2, 17, 2, 15}, NIB, W4, R4
 ONECHIP 2015PL, 2015pl, 0, SEC
 ONECHIP SIS407, Sis407, 0
 %ifndef ONE_PROBE
  %error "VLB_ONLY names no chip"
 %endif
 %ifdef NEED_S14
  %define NEED_S
 %endif
 %ifdef NEED_S25
  %define NEED_S
 %endif
%else
 %define NEED_NIB                       ; every chip: every helper
 %define NEED_W1
 %define NEED_W1D
 %define NEED_R1D
 %define NEED_W4
 %define NEED_S
 %define NEED_R4
%endif

; RANGES: a chip's clock ranges (amin, amax, rmin, rmax), for Plan. In a
; one-chip build Plan's answers for levels 1-4 follow, worked out here as
; Plan does, for 25, 33, 40 and 50 MHz: recovery, active.
%macro RANGES 4
        db      %1, %2, %3, %4
 %ifdef VLB_ONE
  %assign %%lv 1
  %rep 4
   PIOVAL %%lv
   %assign %%mi 0
   %rep 4
    MHZOF %%mi
    %assign %%a (PA * MHZ + 999) / 1000
    %assign %%r (PR * MHZ + 999) / 1000
    %if %%r < 1
     %assign %%r 1
    %endif
    %assign %%c (PC * MHZ + 999) / 1000 - %%a
    %if %%r < %%c
     %assign %%r %%c
    %endif
    %if %%a < %1
     %assign %%a %1
    %endif
    %if %%r < %3
     %assign %%r %3
    %endif
    %if %%r > %4
     %assign %%a %%a + %%r - %4
     %assign %%r %4
    %endif
    %if %%a > %2
     %assign %%a %2
    %endif
        db      %%r, %%a
    %assign %%mi %%mi + 1
   %endrep
   %assign %%lv %%lv + 1
  %endrep
 %endif
%endmacro
; PIOVAL n: PIO n's active, recovery, cycle and address setup (ns), as
; PioAct, PioRec, PioCyc, PioSetup
%macro PIOVAL 1
 %if %1 = 1
  %assign PA 125
  %assign PR 0
  %assign PC 383
  %assign PS 50
 %elif %1 = 2
  %assign PA 100
  %assign PR 0
  %assign PC 240
  %assign PS 30
 %elif %1 = 3
  %assign PA 80
  %assign PR 70
  %assign PC 180
  %assign PS 30
 %else
  %assign PA 70
  %assign PR 25
  %assign PC 120
  %assign PS 25
 %endif
%endmacro
%macro MHZOF 1
 %if %1 = 0
  %assign MHZ 25
 %elif %1 = 1
  %assign MHZ 33
 %elif %1 = 2
  %assign MHZ 40
 %else
  %assign MHZ 50
 %endif
%endmacro
; SETUPS lo, hi: address setup clocks for levels 1-4 at 25, 33, 40 and 50
; MHz, as SetupClk works them out
%macro SETUPS 2
 %assign %%lv 1
 %rep 4
  PIOVAL %%lv
  %assign %%mi 0
  %rep 4
   MHZOF %%mi
   %assign %%s (PS * MHZ + 999) / 1000
   %if %%s < %1
    %assign %%s %1
   %endif
   %if %%s > %2
    %assign %%s %2
   %endif
        db      %%s
   %assign %%mi %%mi + 1
  %endrep
  %assign %%lv %%lv + 1
 %endrep
%endmacro

%ifndef VLB_ONE
; ---------------------------------------------------------------------
; Chip table, in probe order (VLBPIO's): probe, set routine, then the
; active and recovery clock ranges (amin, amax, rmin, rmax) of a chip
; that takes clock counts; 0 for a chip that takes a level.
; ---------------------------------------------------------------------
%macro CHIP 6
        dw      %1, %2
        db      %3, %4, %5, %6
%endmacro

ChipTable:
%ifndef VLB_NO_QDI
        CHIP    Probe_Qdi,     Set_Qdi,     2, 17, 2, 15   ; QD6580 ranges; QD6500 in Set_Qdi
%endif
%ifndef VLB_NO_ADI2
        CHIP    Probe_Adi2,    Set_Adi2,    1, 16, 1, 16
%endif
%ifndef VLB_NO_VIA
        CHIP    Probe_Via,     Set_Via,     1, 16, 1, 16
%endif
%ifndef VLB_NO_VIA496
        CHIP    Probe_Via496,  Set_Via496,  1, 16, 1, 16
%endif
%ifndef VLB_NO_CMD
        CHIP    Probe_Cmd,     Set_Cmd,     2, 16, 3, 17
%endif
%ifndef VLB_NO_ADD2
        CHIP    Probe_Add2,    Set_Add2,    1, 16, 1, 16
%endif
%ifndef VLB_NO_UMC
        CHIP    Probe_Umc,     Set_Umc,     0, 0, 0, 0
%endif
%ifndef VLB_NO_HOLTEK
        CHIP    Probe_Holtek,  Set_Holtek,  2, 15, 2, 16   ; HT-6560B; 6560A in Set_Holtek
%endif
%ifndef VLB_NO_LION3
        CHIP    Probe_Lion3,   Set_Lion3,   1, 16, 1, 16
%endif
%ifndef VLB_NO_SIS
        CHIP    Probe_Sis,     Set_Sis,     0, 0, 0, 0
%endif
%ifndef VLB_NO_OPTI
        CHIP    Probe_Opti,    Set_Opti,    1, 16, 2, 17
%endif
%ifndef VLB_NO_PROMISE
        CHIP    Probe_Promise, Set_Promise, 0, 0, 0, 0
%endif
%ifndef VLB_NO_VIC
        CHIP    Probe_Vic,     Set_Vic,     2, 15, 2, 15
%endif
%ifndef VLB_NO_WINBOND
        CHIP    Probe_Winbond, Set_Winbond, 2, 17, 2, 15
%endif
%ifndef VLB_NO_2015PL
        CHIP    Probe_2015pl,  Set_2015pl,  0, 0, 0, 0
%endif
%ifndef VLB_NO_SIS407
        CHIP    Probe_Sis407,  Set_Sis407,  0, 0, 0, 0
%endif
        dw      0                               ; end

; ATA PIO timing (ns), PIO 0-4: cycle, active, recovery, address setup
PioCyc:   dw    600, 383, 240, 180, 120
PioAct:   db    165, 125, 100,  80,  70
PioRec:   db      0,   0,   0,  70,  25
PioSetup: db     70,  50,  30,  30,  25
%endif

; =====================================================================
; Entry points
; =====================================================================
%ifdef VLB_ONE
; One chip: its probe, its id 0; its set routine after its plan
VLB_Detect:
VLB_Probe:
        call    SelMaster
        push    ds
        push    cs
        pop     ds
        call    ONE_PROBE
        mov     al, 0                   ; the id (keeps CF)
        pop     ds
        ret

VLB_SetPio:
        call    SelMaster
        push    ds
        push    bp
        push    cs
        pop     ds
        mov     ch, ah                  ; CH = chip info
        mov     bp, cx
        and     bp, 0FFh                ; BP = MHz
 %ifndef NEED_SEC
        test    bh, 10h                 ; the secondary: not this chip
        jz      .set
        xor     bp, bp
        jmp     short .done
.set:
 %endif
 %ifdef ONE_RNG
        mov     si, OneRanges
        call    Plan
 %endif
        call    ONE_SET                 ; BP = 0 when it finds the channel off
.done:  cmp     bp, 1                   ; CF set for BP = 0
        pop     bp
        pop     ds
        ret
 %ifdef ONE_RNG
OneRanges:
        RANGES  ONE_AMIN, ONE_AMAX, ONE_RMIN, ONE_RMAX
 %endif
%else
VLB_Detect:
        call    SelMaster
        push    ds
        push    cs
        pop     ds
        mov     si, ChipTable
.next:  lodsw                           ; the probe
        test    ax, ax
        jz      .none
        push    si
        call    ax
        pop     si
        lea     si, [si+6]              ; next entry (keeps CF)
        jc      .next
        mov     cx, si                  ; id = entry number
        sub     cx, ChipTable + 8
        shr     cx, 1
        shr     cx, 1
        shr     cx, 1
        mov     al, cl
        clc
        pop     ds
        ret
.none:  stc
        pop     ds
        ret

; VLB_Probe: runs one chip's probe, for a BIOS that keeps only the chip
; id in its settings: it finds the chip's port again, and that the chip
; is there, before VLB_SetPio writes anything.
;   in:  AL = chip id     out: as VLB_Detect
VLB_Probe:
        call    SelMaster
        push    ds
        push    cs
        pop     ds
        push    ax
        mov     ah, 0
        mov     cl, 3
        shl     ax, cl
        xchg    si, ax
        call    [ChipTable+si]
        pop     cx
        mov     al, cl                  ; the id back (keeps AH, CF)
        pop     ds
        ret

VLB_SetPio:
        call    SelMaster
        push    ds
        push    bp
        push    cs
        pop     ds
        mov     ch, ah                  ; CH = chip info
        mov     bp, cx
        and     bp, 0FFh                ; BP = MHz
        mov     ah, 0
        mov     cl, 3
        shl     ax, cl
        add     ax, ChipTable + 2       ; each entry: probe, then set routine
        xchg    si, ax
        lodsw                           ; the set routine; SI -> its clock ranges
        test    bh, 10h
        jz      .set
        push    si                      ; the secondary: only the chips in SecSet
        push    cx
        mov     si, SecSet
.find:  mov     cx, [si]
        inc     si
        inc     si
        cmp     cx, ax
        je      .found
        jcxz    .no
        jmp     short .find
.no:    xor     bp, bp
.found: pop     cx
        pop     si
        test    bp, bp
        jz      .done
.set:   call    .go                     ; BP = 0 when the routine finds the channel off
.done:  cmp     bp, 1                   ; CF set for BP = 0
        pop     bp
        pop     ds
        ret
.go:    push    ax                      ; Plan (or this RET) returns into the routine
        cmp     byte [si], 0
        jne     Plan
        ret

; The set routines that take the secondary channel (BH bit 4)
SecSet:
%ifndef VLB_NO_QDI
        dw      Set_Qdi
%endif
%ifndef VLB_NO_UMC
        dw      Set_Umc
%endif
%ifndef VLB_NO_SIS
        dw      Set_Sis
%endif
%ifndef VLB_NO_2015PL
        dw      Set_2015pl
%endif
%ifndef VLB_NO_LION3
        dw      Set_Lion3
%endif
        dw      0
%endif

%ifdef VLB_NAMES
; VLB_Name: AL = chip id -> CS:SI = the chip's name, zero-terminated
VLB_Name:
        mov     ah, 0
        shl     ax, 1
        xchg    si, ax
        mov     si, [cs:NameTable+si]
        ret
%endif

; =====================================================================
; Helpers
; =====================================================================
; SelMaster: selects the primary master. The chips set up through the task
; file (SiS, OPTi, Promise) read back 1F2h-1F4h, and with an absent slave
; selected a drive answers those reads with 00h (a BIOS that just read
; IDENTIFY from each position leaves the slave selected). Keeps everything.
SelMaster:
        push    ax
        push    dx
        mov     dx, 1F6h
        mov     al, 0A0h
        out     dx, al
        in      al, dx                  ; a bus cycle for the drive to switch
        pop     dx
        pop     ax
        ret

Delay:                                  ; about 2 us: two reads of the POST port
        push    ax
        in      al, 80h
        in      al, 80h
        pop     ax
        ret

%ifndef VLB_ONE
; Clk: AX = ns -> AX = clocks at BP MHz, rounded up (never faster)
Clk:    push    dx
        push    bx
        mul     bp
        add     ax, 999
        adc     dx, 0
        mov     bx, 1000
        div     bx
        pop     bx
        pop     dx
        ret

%endif

%ifndef VLB_ONE
 %define NEED_PLAN
%endif
%ifdef ONE_RNG
 %define NEED_PLAN
%endif
%ifdef NEED_PLAN
; Plan: active and recovery clocks for level BL within the ranges at SI,
; as VLBPIO's plan(). Out: AH = active, AL = recovery. Keeps BX, CH, DX.
Plan:   mov     ah, [si+1]              ; level 0: the most clocks
        mov     al, [si+3]
        test    bl, bl
        jz      .ret
        mov     ah, [si]                ; level 5: the fewest
        mov     al, [si+2]
        cmp     bl, 5
        je      .ret
%ifdef VLB_ONE
        push    bx                      ; levels 1-4: the table after the ranges
        call    LvIx
        shl     bx, 1
        mov     ax, [si+bx+4]
        pop     bx
%else
        push    bx
        mov     bh, 0
        mov     al, [PioAct+bx]
        mov     ah, 0
        call    Clk
        xchg    di, ax                  ; DI = active
        mov     al, [PioRec+bx]
        mov     ah, 0
        call    Clk
        cmp     ax, 1                   ; at least 1
        adc     al, 0
        mov     cl, al                  ; CL = recovery
        shl     bx, 1
        mov     ax, [PioCyc+bx]
        call    Clk
        pop     bx
        sub     ax, di                  ; active + recovery must fill the cycle
        cmp     cl, al
        jae     .c0
        mov     cl, al
.c0:    mov     ax, di
        cmp     al, [si]
        jae     .c1
        mov     al, [si]
.c1:    cmp     cl, [si+2]
        jae     .c2
        mov     cl, [si+2]
.c2:    cmp     cl, [si+3]              ; too much recovery: move it to active
        jbe     .c3
        sub     cl, [si+3]
        add     al, cl
        mov     cl, [si+3]
.c3:    cmp     al, [si+1]
        jbe     .c4
        mov     al, [si+1]
.c4:    mov     ah, al
        mov     al, cl
%endif
.ret:   ret
%endif

%ifdef NEED_NIB
; Nib: AL = (AH << 4) | (AL & 0Fh)
Nib:    push    cx
        mov     cl, 4
        shl     ah, cl
        pop     cx
        and     al, 0Fh
        or      al, ah
        ret
%endif

%ifdef NEED_S
; Address setup clocks for level BL, between CL and CH (CH at level 0,
; CL at level 5). Out: AL.
SetupClk:
        mov     al, ch
        test    bl, bl
        jz      .r
        mov     al, cl
        cmp     bl, 5
        je      .r
 %ifdef VLB_ONE
        push    bx                      ; levels 1-4: from SetupTab
        call    LvIx
        mov     al, [SetupTab+bx]
        pop     bx
.r:     ret
 %else
        push    bx
        mov     bh, 0
        mov     al, [PioSetup+bx]
        pop     bx
        mov     ah, 0
        call    Clk
        cmp     al, cl
        jae     .a
        mov     al, cl
.a:     cmp     al, ch
        jbe     .r
        mov     al, ch
.r:     ret
 %endif
%endif

%ifdef NEED_PLAN
 %define NEED_LVIX
%endif
%ifdef NEED_S
 %define NEED_LVIX
%endif
%ifdef VLB_ONE
 %ifdef NEED_LVIX
; LvIx: BX = (BL - 1) * 4 + the bus clock's place (25, 33, 40, 50 MHz)
; for level BL 1-4
LvIx:   mov     bh, 0
        dec     bx
        shl     bx, 1
        shl     bx, 1
        push    ax
        mov     ax, bp
        cmp     al, 25
        jbe     .r
        inc     bx
        cmp     al, 33
        jbe     .r
        inc     bx
        cmp     al, 40
        jbe     .r
        inc     bx
.r:     pop     ax
        ret
 %endif
 %ifdef NEED_S14
SetupTab: SETUPS  1, 4
 %endif
 %ifdef NEED_S25
SetupTab: SETUPS  2, 5
 %endif
%endif

; Index/data pairs. DX = index port; AL = index, AH = value. DX kept.
%ifdef NEED_W1
W1:     out     dx, al                  ; data at DX+1
        inc     dx
        mov     al, ah
        out     dx, al
        dec     dx
        ret
%endif

%ifdef NEED_W1D
W1D:    out     dx, al                  ; data at DX+1, with delays
        call    Delay
        inc     dx
        mov     al, ah
        out     dx, al
        call    Delay
        dec     dx
        ret
%endif

%ifdef NEED_R1D
R1D:    out     dx, al
        call    Delay
        inc     dx
        in      al, dx
        call    Delay
        dec     dx
        ret
%endif

%ifdef NEED_W4
W4:     out     dx, al                  ; data at DX+4, with delays
        call    Delay
        add     dx, 4
        mov     al, ah
        out     dx, al
        call    Delay
        sub     dx, 4
        ret
%endif

%ifdef NEED_R4
R4:     out     dx, al
        call    Delay
        add     dx, 4
        in      al, dx
        sub     dx, 4
        ret
%endif

; QDI ID nibble in AL: ZF set for C0h (QD6500), A0h or 50h (QD6580)
%ifndef VLB_NO_QDI
 %define NEED_QDIID
%endif
%ifndef VLB_NO_2015PL
 %define NEED_QDIID
%endif
%ifdef NEED_QDIID
QdiId:  and     al, 0F0h
        cmp     al, 0C0h
        je      .r
        cmp     al, 0A0h
        je      .r
        cmp     al, 50h
.r:     ret
%endif

; =====================================================================
; QDI Vision QD6500 / QD6580: config register at base+1, base 30h or B0h.
; Read only. Info: the config byte. Port: the base.
; =====================================================================
%ifndef VLB_NO_QDI
Probe_Qdi:
        mov     dx, 31h
        call    .try
        jnc     .r
        mov     dl, 0B1h
.try:   in      al, dx
        mov     ah, al
        call    QdiId
        jne     RetFail
        test    ah, 2                   ; bit 1 set = base B0h
        jz      .b30
        cmp     dl, 0B1h
        jmp     short .chk
.b30:   cmp     dl, 31h
.chk:   jne     RetFail
        dec     dx
        clc
.r:     ret

Set_Qdi:
        mov     cl, ch
        and     cl, 0C0h
        cmp     cl, 0C0h
        jne     .q6580
        test    bh, 10h                 ; QD6500: the primary only, and only
        jnz     .off                    ; when config bit 0 straps it there
        test    ch, 1
        jz      .off
        mov     si, LimQd6500s          ; QD6500, Linux qd6500_compute_timing
        test    ch, 4
        jz      .p
        mov     si, LimQd6500f
.p:     call    Plan
        push    dx
        mov     dx, 0F09h
        test    ch, 4
        jnz     .k
        mov     dx, 1208h
.k:     sub     dh, al                  ; (15 or 18) - recovery
        sub     dl, ah                  ; (9 or 8) - active
        mov     ax, dx
        call    Nib
        or      al, 8
        pop     dx
        out     dx, al
        ret
.q6580: push    dx                      ; QD6580: (15 - r) << 4 | (17 - a)
        mov     dx, 0F11h
        sub     dh, al
        sub     dl, ah
        mov     ax, dx
        call    Nib
        pop     dx
        test    bh, 10h
        jnz     .sec
        out     dx, al                  ; base: the primary (drive 0 with JP5)
        mov     ah, al
        add     dx, 3
        in      al, dx                  ; control bit 0 (JP5): one channel, and
        dec     dx                      ; base+2 times its drive 1; else base+2
        test    al, 1                   ; is the secondary's: left to its own call
        jz      .ctl
        mov     al, ah
        out     dx, al                  ; base+2: the primary's drive 1
.ctl:   inc     dx
        mov     al, 0DFh                ; control: read ahead and posted writes on
        out     dx, al
        ret
.sec:   mov     ah, al
        add     dx, 3
        in      al, dx                  ; control bit 0 (JP5): the secondary is off
        test    al, 1                   ; and base+2 times the primary's drive 1
        jnz     .off
        dec     dx
        mov     al, ah
        out     dx, al                  ; base+2: both secondary drives
        ret
.off:   xor     bp, bp                  ; not this channel: VLB_SetPio's CF set
        ret
LimQd6500f: RANGES 2, 9, 1, 15
LimQd6500s: RANGES 1, 8, 3, 18
%endif

; =====================================================================
; Appian ADI/2 (AIC-25VL01): ID echo at 0AD4h, 34h or 0B4h. Info: the
; chip ID. Port: the base (index base+4, data base+8).
; =====================================================================
%ifndef VLB_NO_ADI2
Probe_Adi2:
        mov     si, .bases
.base:  lodsw
        test    ax, ax
        jz      RetFail
        xchg    dx, ax
        cmp     dx, 34h                 ; skip 34h where 35h only aliases the PIC
        jne     .scan
        in      al, 35h
        mov     ah, al
        in      al, 21h
        cmp     al, ah
        jne     .scan
        in      al, 0B5h
        mov     ah, al
        in      al, 0A1h
        cmp     al, ah
        je      .base
.scan:  in      al, dx
        mov     bl, al                  ; the old value
        mov     ah, 30h
.v:     mov     al, ah
        out     dx, al
        call    Delay
        in      al, dx
        cmp     al, ah
        jne     .nv
        mov     al, ah                  ; it echoes v: the next must not echo
        inc     ax
        out     dx, al
        call    Delay
        in      al, dx
        dec     ax
        cmp     al, ah
        jne     .hit
        jmp     short .rest             ; a plain latch
.nv:    inc     ah
        cmp     ah, 3Ch
        jb      .v
.rest:  mov     al, bl
        out     dx, al
        call    Delay
        jmp     short .base
.hit:   mov     al, bl
        out     dx, al
        call    Delay
        clc
        ret
.bases: dw      0AD4h, 34h, 0B4h, 0

Set_Adi2:                               ; (a << 4) | r to drive 0/1 read/write
        call    Nib
        mov     bh, al
        in      al, dx
        push    ax
        mov     si, .regs
.l:     lodsb
        test    al, al
        jz      .pf
        mov     ah, bh
        call    AdiW
        jmp     short .l
.pf:    mov     al, 6                   ; read ahead on: regs 6 and 11 bit 7
        call    .ra
        mov     al, 11
        call    .ra
        pop     ax
        out     dx, al
        jmp     Delay
.ra:    mov     cl, al
        call    AdiR
        or      al, 80h
        mov     ah, al
        mov     al, cl
        jmp     short AdiW
.regs:  db      3, 4, 8, 9, 0

AdiSel: push    ax                      ; the chip's ID to the ID port
        mov     al, ch
        out     dx, al
        call    Delay
        pop     ax
        add     dx, 4
        ret
AdiW:   call    AdiSel
        call    W4
        sub     dx, 4
        ret
AdiR:   call    AdiSel
        call    R4
        sub     dx, 4
        ret
%endif

; =====================================================================
; VIA VT83C461: 03h to F0B4h opens index F0B8h / data F0BCh; reg 07h
; written FFh reads 03h. Port: F0B4h.
; =====================================================================
%ifndef VLB_NO_VIA
Probe_Via:
        mov     dx, 0F0B4h
        mov     al, 3
        out     dx, al
        mov     dl, 0B8h
        mov     al, 7
        out     dx, al
        mov     dl, 0BCh
        in      al, dx
        mov     ah, al
        mov     al, 0FFh
        out     dx, al
        in      al, dx
        cmp     al, 3
        jne     RetFail                 ; as the driver: no close
        mov     al, ah
        out     dx, al
        mov     dl, 0B4h
        mov     al, 4
        out     dx, al
        clc
        ret

Set_Via:                                ; (a-1) << 4 | (r-1) to 03h, 04h, 08h, 09h
        dec     ah
        dec     al
        call    Nib
        mov     ah, al
        mov     dx, 0F0B4h
        mov     al, 3
        out     dx, al
        mov     dl, 0B8h
        mov     si, .regs
        mov     cx, 4
.l:     lodsb
        call    W4
        loop    .l
        mov     dl, 0B4h
        mov     al, 4
        out     dx, al
        ret
.regs:  db      3, 4, 8, 9
%endif

; =====================================================================
; VIA VT82C496G: index A8h / data A9h, two reads of E1h as delay;
; reg 00h upper nibble 7h or 9h.
; =====================================================================
%ifndef VLB_NO_VIA496
Probe_Via496:
        xor     al, al
        out     0A8h, al
        in      al, 0E1h
        in      al, 0E1h
        in      al, 0A9h
        mov     ah, al
        in      al, 0A8h
        and     al, ah
        cmp     al, 0FFh                ; both FFh: nothing there
        je      RetFail
        mov     al, ah
        and     al, 0F0h
        cmp     al, 70h
        je      .ok
        cmp     al, 90h
        jne     RetFail
.ok:    clc
        ret

Set_Via496:                             ; (a-1) << 4 | (r-1) to 73h, 74h, 78h, 79h
        dec     ah
        dec     al
        call    Nib
        mov     ah, al
        mov     si, .regs
        mov     cx, 4
.l:     lodsb
        out     0A8h, al
        in      al, 0E1h
        in      al, 0E1h
        mov     al, ah
        out     0A9h, al
        loop    .l
        ret
.regs:  db      73h, 74h, 78h, 79h
%endif

; =====================================================================
; CMD 640 on VL-bus: index base+8, data base+0Ch, base 170h or 70h.
; Reg 50h bit 5 matches the base, revision 1-3, reg 5Bh echoes BDh.
; Port: the base.
; =====================================================================
%ifndef VLB_NO_CMD
Probe_Cmd:
        mov     dx, 170h
        call    .try
        jnc     .r
        mov     dx, 70h
.try:   mov     al, 50h
        call    CmdR
        cmp     al, 0FFh
        je      RetFail
        test    al, al
        jz      RetFail
        mov     ah, al
        test    al, 20h
        jz      .b170
        cmp     dx, 70h
        jmp     short .chk
.b170:  cmp     dx, 170h
.chk:   jne     RetFail
        test    ah, 3
        jz      RetFail
        mov     al, 5Bh
        call    CmdR
        mov     bl, al                  ; old value
        mov     ax, 0BD5Bh
        call    CmdW
        mov     al, 5Bh
        call    CmdR
        mov     bh, al
        mov     ah, bl
        mov     al, 5Bh
        call    CmdW
        cmp     bh, 0BDh
        jne     RetFail
.r:     ret                             ; CF clear from the compare

CmdR:   or      dl, 8
        call    R4
        and     dl, 0F0h
        ret
CmdW:   or      dl, 8
        call    W4
        and     dl, 0F0h
        ret

Set_Cmd:
        dec     al                      ; (a << 4) | (r - 1)
        call    Nib
        mov     bh, al
        mov     cx, 0502h               ; address setup 2-5 clocks
        call    SetupClk
        sub     al, 2
        push    bx
        mov     bl, al
        mov     bh, 0
        mov     cl, [CmdSc+bx]
        pop     bx
        or      dl, 8
        mov     al, 51h                 ; read ahead on: bits 6, 7 clear
        call    R4
        and     al, 3Fh
        mov     ah, al
        mov     al, 51h
        call    W4
        mov     al, 53h                 ; ARTTIM0
        call    .art
        mov     al, 55h                 ; ARTTIM1
        call    .art
        mov     ah, bh
        mov     al, 54h                 ; DRWTIM0
        call    W4
        mov     ah, bh
        mov     al, 56h                 ; DRWTIM1
        jmp     W4
.art:   mov     ch, al
        call    R4
        and     al, 3Fh
        or      al, cl
        mov     ah, al
        mov     al, ch
        jmp     W4
CmdSc:  db      40h, 80h, 00h, 0C0h     ; 2, 3, 4, 5 clocks
%endif

; =====================================================================
; Dataworld ADD2: 100h-1C0h step 40h, 85h unlock, reg 0Ah = 'A'.
; Port: the base.
; =====================================================================
%ifndef VLB_NO_ADD2
Probe_Add2:
        mov     dx, 100h
.l:     mov     ah, 0Ah
        call    Add2R
        cmp     al, 41h
        je      .hit
        add     dx, 40h
        cmp     dx, 200h
        jb      .l
        stc
        ret
.hit:   mov     ah, 17h                 ; as the driver: reg 17h, then 0Fh
        call    Add2R
        mov     al, 0Fh
        out     dx, al
        clc
        ret

Add2R:  mov     al, 85h
        out     dx, al
        inc     dx
        mov     al, ah
        out     dx, al
        dec     dx
        mov     al, 85h
        out     dx, al
        inc     dx
        in      al, dx
        dec     dx
        ret

Set_Add2:                               ; (r-1) << 4 | (a-1) to 80h-83h
        dec     ah
        dec     al
        xchg    ah, al
        call    Nib
        mov     ah, al
        mov     cl, 80h
.l:     mov     al, cl
        call    W1
        inc     cx
        cmp     cl, 84h
        jb      .l
        mov     ax, 0087h               ; 87h = 00h: read ahead, 32-bit off
                                        ; (bit 4, 32-bit, must stay clear: it
                                        ; left a CF card password-locked)
        call    W1
        mov     al, 6
        out     dx, al
        ret
%endif

; =====================================================================
; UMC UM8672F: 5Ah to 108h unlocks, index D5h at 108h, ID A0h or A2h at
; 109h; A5h locks. Then the driver's second try.
; =====================================================================
%ifndef VLB_NO_UMC
Probe_Umc:
        mov     dx, 108h
        pushf
        cli
        mov     al, 5Ah
        out     dx, al
        call    Delay
        mov     al, 0D5h
        call    R1D
        mov     ah, al
        mov     al, 0D5h
        out     dx, al
        popf
        call    Delay
        mov     al, 0A5h
        out     dx, al
        call    .id
        jnc     .r
        pushf                           ; second try
        cli
        mov     al, 5Ah
        out     dx, al
        mov     cx, 511
        mov     al, 0D5h
.l:     out     dx, al
        inc     dx
        out     dx, al
        dec     dx
        loop    .l
        out     dx, al
        inc     dx
        in      al, dx
        dec     dx
        mov     ah, al
        mov     al, 0A5h
        out     dx, al
        popf
.id:    mov     al, ah
        and     al, 0FDh
        sub     al, 0A0h
        cmp     al, 1                   ; CF set only for 0
        cmc
.r:     ret

Set_Umc:                                ; Linux's umc8672 table, per level
        mov     al, bl
        mov     ah, 3
        mul     ah
        add     ax, UmcTab
        xchg    si, ax
        xor     cx, cx                  ; CH = register offset, CL = DCh rotate:
        test    bh, 10h                 ; 0 for the primary; for the secondary
        jz      .p                      ; D7h, D2h/D3h/DAh/DBh, DCh's high nibble
        mov     cx, 0204h
.p:     mov     dx, 108h
        pushf
        cli
        mov     al, 5Ah
        out     dx, al
        call    Delay
        jcxz    .on
        mov     al, 0D4h                ; D4h bit 2: the secondary is on
        call    R1D
        test    al, 4
        jz      .off
.on:    lodsb
        mov     ah, al
        mov     al, ch
        shr     al, 1
        add     al, 0D6h                ; D6h, or D7h for the secondary
        call    W1D
        mov     al, 0DCh
        call    R1D
        rol     al, cl                  ; this channel's nibble low
        and     al, 0F0h
        mov     ah, al
        lodsb
        or      ah, al
        rol     ah, cl
        mov     al, 0DCh
        call    W1D
        lodsb
        mov     ah, al
        mov     al, 0D0h
        or      al, ch
        call    W1D
        mov     al, 0D1h
        or      al, ch
        call    W1D
        mov     al, 0D8h
        or      al, ch
        call    W1D
        mov     al, 0D9h
        or      al, ch
        call    W1D
        jmp     short .x
.off:   xor     bp, bp                  ; VLB_SetPio's CF set
.x:     mov     al, 0A5h
        out     dx, al
        popf
        ret
; per level: D6h value, DCh low bits, D0h/D1h/D8h/D9h timing
; (Linux speeds 0, 3, 7, 10, 11; level 5 = 11 with the driver's DCh 0)
UmcTab: db      0FFh, 0Fh, 0FFh
        db       22h, 0Ah,  58h
        db       11h, 0Ah,  22h
        db       11h, 05h,  10h
        db       11h, 05h,  00h
        db       11h, 00h,  00h
%endif

; =====================================================================
; Holtek HT-6560A / HT-6560B: four rounds of out 3E6h,0 / in 3E6h.
; Info: bit 1 = 6560B, bit 0 = 6560A pattern.
; =====================================================================
%ifndef VLB_NO_HOLTEK
Probe_Holtek:
        mov     dx, 3E6h
        in      al, dx
        mov     bl, al
        cmp     al, 0FFh
        je      RetFail
        mov     bh, 3                   ; bit 0 = A, bit 1 = B, until ruled out
        mov     cx, 4
.r:     xor     al, al
        out     dx, al
        in      al, dx
        xor     ah, ah
        test    al, al
        jnz     .nz
        or      ah, 1                   ; read 00h
.nz:    not     al
        test    al, 3Fh
        jnz     .nt
        or      ah, 2                   ; bits 0-5 all set
.nt:    cmp     cx, 1                   ; rounds 1-3 must not, round 4 must
        jne     .x
        xor     ah, 3
.x:     not     ah
        and     bh, ah
        loop    .r
        cmp     bh, 2
        jne     .notb
        pushf                           ; 6560B: config 3Ch, timing EFh, as the driver
        cli
        in      al, dx
        in      al, dx
        in      al, dx
        in      al, dx
        mov     al, 3Ch
        out     dx, al
        mov     dx, 1F6h
        mov     al, 0EFh
.tim:   out     dx, al
        inc     dx
        in      al, dx
        popf
        dec     dx
        mov     al, 0A0h                ; the master selected again
        out     dx, al
        jmp     short .res
.notb:  cmp     bh, 1
        jne     .old
        pushf                           ; 6560A: it now takes the next 3E6h write
        cli                             ; as config and the next 1F6h write as
        mov     al, 07h                 ; timing. Config 07h, timing FFh, then
        out     dx, al                  ; 1F7h, as HTIDE 1.80 (2F74h)
        mov     dx, 1F6h
        mov     al, 0FFh
        jmp     short .tim
.old:   mov     al, bl                  ; the old value back
        out     dx, al
.res:   mov     ah, bh
        cmp     bh, 1                   ; CF set only when neither matched
        ret

Set_Holtek:
        test    ch, 2
        jnz     .b
        mov     si, LimHt6560a
        call    Plan
.b:     xchg    ah, al                  ; (r & 15) << 4 | a
        call    Nib
        mov     ah, al
        mov     cl, 3Ch                 ; 6560B config: FIFO, prefetch
        test    ch, 2
        jnz     .c
        mov     cl, 05h                 ; 6560A config: primary, prefetch on
.c:     mov     dx, 3E6h
        pushf
        cli
        in      al, dx
        in      al, dx
        in      al, dx
        in      al, dx
        mov     al, cl
        out     dx, al
        mov     dx, 1F6h
        mov     al, ah
        out     dx, al
        inc     dx
        in      al, dx
        popf
        dec     dx
        mov     al, 0A0h
        out     dx, al
        ret
LimHt6560a: RANGES 2, 15, 4, 17
%endif

; =====================================================================
; Lion3+: config window at 1F0h (index) / 1F1h (data), opened by reads
; of 1F3h, 1F2h, 3F6h x2, 1F2h x2; 1F5h closes it.
; =====================================================================
%ifndef VLB_NO_LION3
LionEnter:
        pushf
        pop     bx                      ; BX = flags, for LionExit
        cli
        mov     dx, 1F3h
        in      al, dx
        dec     dx
        in      al, dx
        mov     dx, 3F6h
        in      al, dx
        in      al, dx
        mov     dx, 1F2h
        in      al, dx
        in      al, dx
        mov     dl, 0F0h
        ret
LionExit:
        mov     dl, 0F5h
        in      al, dx
        push    bx
        popf
        ret
LionR:  out     dx, al
        inc     dx
        in      al, dx
        dec     dx
        ret

Probe_Lion3:
        call    LionEnter
        mov     al, 2
        call    LionR
        mov     cl, al
        mov     al, 3
        call    LionR
        mov     ch, al                  ; CX = old regs 2, 3
        mov     ax, 0AA02h
        call    W1
        mov     ax, 5503h
        call    W1
        mov     al, 2
        call    LionR
        mov     ah, al
        mov     al, 3
        call    LionR
        xchg    ah, al
        mov     si, ax                  ; SI = what 2, 3 read
        mov     al, 5
        call    LionR
        mov     di, ax                  ; DI = reg 5
        cmp     si, 55AAh
        jne     .x
        mov     ah, cl                  ; it echoes: the old values back
        mov     al, 2
        call    W1
        mov     ah, ch
        mov     al, 3
        call    W1
.x:     call    LionExit
        cmp     si, 55AAh
        jne     RetFail
        mov     ax, di
        and     al, 0E0h
        cmp     al, 60h
        jne     RetFail
        ret

Set_Lion3:                              ; (16-a) << 4 | (16-r) to regs 0, 1;
        mov     cx, 1010h               ; the secondary (BH bit 4): to regs 2, 3
        sub     ch, ah                  ; (taken as its drives', as LION3.SYS
        sub     cl, al                  ; loads them), and the second port
        mov     ax, cx                  ; turned on (reg 6 bit 7, as IDEPORT2.SYS
        call    Nib                     ; does) unless something else answers
        mov     ah, al                  ; at 170h
        mov     dx, 177h
        in      al, dx
        mov     cl, al                  ; CL = 170h's status before
        mov     ch, bh                  ; CH bit 4: the secondary
        push    bx
        call    LionEnter
        test    ch, 10h
        mov     ch, 0                   ; regs 0, 1
        jz      .w
        push    ax
        mov     al, 6
        call    LionR
        test    al, 80h
        jnz     .on
        inc     cl                      ; off: 170h must float (FFh)
        jnz     .off
        or      al, 80h
        mov     ah, al
        mov     al, 6
        call    W1
.on:    pop     ax
        mov     ch, 2                   ; regs 2, 3
.w:     mov     al, ch
        call    W1
        mov     al, ch
        inc     ax
        call    W1
.x:     call    LionExit
        pop     bx
        ret
.off:   pop     ax
        xor     bp, bp                  ; left off: VLB_SetPio's CF set
        jmp     short .x
%endif

; =====================================================================
; SiS VL-IDE: 1F3h and four 1F2h reads back to back, F3h to 1F2h reads
; back D3h.
; =====================================================================
%ifndef VLB_NO_SIS
SisUnlock:                              ; with interrupts off; ZF set when unlocked
        inc     dx
        in      al, dx
        dec     dx
        in      al, dx
        in      al, dx
        in      al, dx
        in      al, dx
        mov     al, 0F3h
        out     dx, al
        in      al, dx
        cmp     al, 0D3h
        ret

Probe_Sis:
        mov     dx, 1F2h
        in      al, dx
        mov     bl, al
        pushf
        cli
        call    SisUnlock
        lahf                            ; ZF through popf
        popf
        sahf
        mov     al, bl
        out     dx, al
        jne     RetFail
        ret

Set_Sis:                                ; the vendor driver's sequence
        mov     ch, bh                  ; CH = this channel's flags
        mov     bh, 0
        mov     ah, [SisWs+bx]          ; this channel's wait states
        mov     bx, di                  ; the other channel's level and flags
        mov     al, 7                   ; not known: the slowest
        cmp     bl, 5
        ja      .o
        mov     al, bh
        and     al, 3
        or      ch, al                  ; PIO 3 on either channel
        mov     bh, 0
        mov     al, [SisWs+bx]
.o:     test    ch, 10h
        jnz     .s
        xchg    al, ah                  ; the primary: low nibble
.s:     call    Nib                     ; AL = secondary << 4 | primary
        mov     cl, al
        and     ch, 3
        jz      .p
        mov     ch, 2                   ; a drive with PIO 3
.p:     mov     dx, 1F2h
        in      al, dx
        mov     ah, al
        pushf
        cli
        call    SisUnlock
        jne     .x
        in      al, dx
        mov     al, cl
        out     dx, al                  ; 1. wait states
        in      al, dx
        in      al, dx
        mov     al, 0B5h
        out     dx, al                  ; 2.
        in      al, dx
        in      al, dx
        or      al, ch
        out     dx, al                  ; 3. as read, + PIO 3 bit
        in      al, dx
        in      al, dx
        in      al, dx
        out     dx, al                  ; 4. as read
.x:     popf
        mov     al, ah
        out     dx, al
        ret
SisWs:  db      7, 4, 3, 2, 1, 0        ; wait states per level, 0 fastest
%endif

; =====================================================================
; OPTi 82C611 / 82C611A: config mode through the task file.
; =====================================================================
%ifndef VLB_NO_OPTI
Probe_Opti:
        mov     dx, 1F2h
        in      al, dx
        mov     bl, al
        inc     dx
        in      al, dx
        mov     bh, al                  ; BX = old 1F2h, 1F3h
        mov     al, 0C0h
        out     dx, al
        call    Delay
        dec     dx
        mov     al, 3Ch
        out     dx, al
        call    Delay
        inc     dx
        in      al, dx
        cmp     al, 0C0h                ; 1F3h must hold C0h: a task file
        jne     .fail
        pushf
        cli
        mov     dx, 1F1h
        in      ax, dx
        in      ax, dx
        inc     dx
        mov     al, 3                   ; config mode
        out     dx, al
        inc     dx
        in      al, dx
        mov     cl, al
        dec     dx
        mov     al, 83h                 ; leave config mode
        out     dx, al
        popf
        call    Delay
        inc     dx
        in      al, dx
        mov     ch, al
        cmp     cl, 0C0h
        je      .fail
        cmp     cl, 3
        je      .fail
        cmp     ch, 0C0h
        jne     .fail
        clc
        jmp     short .rest
.fail:  stc
.rest:  mov     dx, 1F2h                ; old values back (keeps CF)
        mov     al, bl
        out     dx, al
        inc     dx
        mov     al, bh
        out     dx, al
        ret

Set_Opti:                               ; OPTi 82C611A data book 4.11
        dec     ah                      ; (a-1) << 4 | (r-2)
        sub     al, 2
        call    Nib
        mov     bh, al
        mov     cx, 0401h               ; address setup 1-4 clocks
        call    SetupClk
        dec     ax
        mov     cl, 4
        shl     al, cl
        mov     cl, al
        pushf
        cli
        mov     dx, 1F1h
        in      ax, dx
        in      ax, dx
        inc     dx
        mov     al, 3                   ; config mode
        out     dx, al
        mov     dl, 0F6h
        in      al, dx
        and     al, 4Eh
        or      al, cl
        or      al, 40h                 ; read prefetch on
        mov     cl, al
        out     dx, al                  ; register A
        call    .tt
        mov     al, cl
        or      al, 1                   ; register B
        out     dx, al
        call    .tt
        mov     al, cl
        out     dx, al
        mov     dl, 0F3h
        in      al, dx
        and     al, 13h
        or      al, 84h                 ; REGTIM0 + REGTIM2
        test    bl, bl
        jnz     .w
        and     al, 0EFh                ; level 0: 2 wait states for reads
.w:     out     dx, al
        dec     dx
        mov     al, 83h                 ; leave config mode
        out     dx, al
        popf
        mov     dl, 0F6h
        mov     al, 0A0h
        out     dx, al
        ret
.tt:    mov     dl, 0F0h                ; read and write timing
        mov     al, bh
        out     dx, al
        inc     dx
        out     dx, al
        mov     dl, 0F6h
        ret
%endif

; =====================================================================
; Promise PDC20230-C / PDC20630: config mode unlock on the task file.
; Info: bit 0 = PDC20630 (1F8h index echo).
; =====================================================================
%ifndef VLB_NO_PROMISE
PromiseUnlock:                          ; CF clear when in config mode; DX = 1F2h
        mov     dx, 1F5h
        in      al, dx
        mov     dl, 0F2h
        in      al, dx
        or      al, 80h
        out     dx, al
        pushf
        cli
        in      al, dx
        mov     ah, al
        mov     dx, 3F6h
        in      al, dx
        in      al, dx
        mov     dx, 1F2h
        in      al, dx
        in      al, dx
        in      al, dx
        popf
        test    ah, 80h                 ; the write took
        jz      .f
        test    al, 80h                 ; and bit 7 now reads clear
        jnz     .f
        clc
        ret
.f:     stc
        ret

PromiseSave:                            ; pushes 1F2h, 1F3h, 1F4h under the return address
        pop     di
        mov     dx, 1F2h
        in      al, dx
        push    ax
        inc     dx
        in      al, dx
        push    ax
        inc     dx
        in      al, dx
        push    ax
        jmp     di

PromiseRest:                            ; pops them back (keeps CF)
        pop     di
        mov     dx, 1F4h
        pop     ax
        out     dx, al
        dec     dx
        pop     ax
        out     dx, al
        dec     dx
        pop     ax
        out     dx, al
        jmp     di

Probe_Promise:
        call    PromiseSave
        xor     cx, cx
        call    PromiseUnlock
        jc      .no
        mov     dl, 0F4h                ; 1F4h bit 3 on: the 20630's 1F8h pair
        in      al, dx
        or      al, 8
        out     dx, al
        inc     dx
        in      al, dx                  ; leave config mode
        mov     dl, 0F8h
        mov     al, 5
        out     dx, al
        in      al, dx
        mov     ah, al
        mov     al, 2
        out     dx, al
        in      al, dx
        and     al, 7
        cmp     al, 2
        jne     .o
        cmp     ah, 0FFh
        je      .o
        and     ah, 7
        cmp     ah, 5
        jne     .o
        inc     cx                      ; PDC20630
.o:     call    PromiseUnlock           ; the pair off again
        jc      .r
        mov     dl, 0F4h
        in      al, dx
        and     al, 0F7h
        out     dx, al
        inc     dx
        in      al, dx
.r:     call    PromiseRest
        mov     ah, cl
        clc
        ret
.no:    and     al, 7Fh                 ; bit 7 back off
        out     dx, al
        call    PromiseRest
        stc
        ret

Set_Promise:                            ; config-mode 1F3h speed 0-7, both drives
        call    PromiseSave
        call    PromiseUnlock
        jc      .f
        push    bx
        mov     bh, 0
        mov     al, [PrSpeed+bx]
        pop     bx
        mov     ah, 9                   ; (s << 3) | s
        mul     ah
        cmp     bp, 34
        ja      .fb
        or      al, 40h                 ; bus 33 MHz or slower
.fb:    mov     ah, al
        inc     dx
        in      al, dx
        and     al, 80h
        or      al, ah
        out     dx, al
        call    Delay
        dec     dx                      ; 1F2h: bit 0, and bit 6 (maximum speed)
        mov     ah, 1
        cmp     bl, 5
        je      .m
        test    ch, 1
        jnz     .n
        cmp     bl, 2
        jb      .n
.m:     or      ah, 40h
.n:     in      al, dx
        and     al, 0BFh
        or      al, ah
        out     dx, al
        call    Delay
        xor     ah, ah                  ; 1F4h bits 6, 7: fast mode for PIO 3 drives
        cmp     bl, 3
        jb      .o
        mov     ah, bh
        and     ah, 3
        mov     cl, 6
        shl     ah, cl
.o:     mov     dl, 0F4h
        in      al, dx
        and     al, 3Fh
        or      al, ah
        out     dx, al
        call    Delay
        inc     dx
        in      al, dx                  ; leave config mode
        jmp     .x
.f:     and     al, 7Fh
        out     dx, al
.x:     call    PromiseRest             ; a call: it pops its return address
        ret                             ; first (a jmp here ran off into a
                                        ; saved port byte and reset the board)
PrSpeed: db     0, 4, 7, 7, 7, 7
%endif

; =====================================================================
; Opus VIC-X: index/data at 26h, 2Ah, 2Eh or 34h, card 0-7. These ports
; can be copies of the 8259, so each access runs with interrupts off and
; the 8259 is set up again afterwards, as the driver does.
; Info: the card number. Port: the index port.
; =====================================================================
%ifndef VLB_NO_VIC
VicRd:                                  ; AL = reg -> AL; keeps BX
        push    bx
        pushf
        mov     bl, al
        cli
        in      al, 21h
        mov     bh, al
        mov     al, bl
        out     dx, al
        inc     dx
        in      al, dx
        dec     dx
        mov     bl, al
        call    VicEnd
        mov     al, bl
        popf
        pop     bx
        ret
VicWr:                                  ; AL = reg, AH = value; keeps BX
        push    bx
        pushf
        cli
        mov     bl, al
        in      al, 21h
        mov     bh, al
        mov     al, bl
        call    W1
        call    VicEnd
        popf
        pop     bx
        ret
VicEnd: mov     al, 0FFh                ; the 8259 as the BIOS sets it, BH = mask
        out     21h, al
        mov     al, 11h
        out     20h, al
        mov     al, 8
        out     21h, al
        mov     al, 4
        out     21h, al
        mov     al, 1
        out     21h, al
        mov     al, bh
        out     21h, al
        ret

Probe_Vic:
        mov     si, .ports
.p:     lodsb
        test    al, al
        jz      RetFail
        cbw
        xchg    dx, ax
        mov     ch, 0                   ; card number
.n:     mov     al, 0Fh
        call    VicRd
        cmp     al, 9
        jne     .unl
        mov     al, 1                   ; open: reg 01h nibbles equal,
        call    VicRd
        mov     ah, al
        mov     cl, 4
        ror     al, cl
        cmp     al, ah
        jne     .next
        mov     al, 2                   ; and reg 02h bits 7-5 = card
        call    VicRd
        mov     cl, 5
        shr     al, cl
        cmp     al, ch
        jne     .next
        jmp     short .chk
.unl:   pushf                           ; unlock: 50h + n, then 58h + n
        cli
        in      al, 21h
        mov     bh, al
        mov     al, ch
        or      al, 50h
        out     dx, al
        or      al, 8
        out     dx, al
        call    VicEnd
        popf
.chk:   mov     al, 0Fh                 ; reg 0Fh = 08h-0Fh, read-only
        call    .id
        jne     .next
        mov     ax, 0FF0Fh
        call    VicWr
        mov     al, 0Fh
        call    .id
        jne     .next
        mov     al, 1                   ; reg 01h read/write
        call    VicRd
        mov     bl, al
        mov     ax, 0FF01h
        call    VicWr
        mov     al, 1
        call    VicRd
        mov     cl, al
        mov     ax, 0001h
        call    VicWr
        mov     al, 1
        call    VicRd
        mov     ah, bl                  ; the old value back
        push    ax
        mov     al, 1
        call    VicWr
        pop     ax
        cmp     cl, 0FFh
        jne     .next
        test    al, al
        jnz     .next
        mov     ah, ch
        clc
        ret
.next:  inc     ch
        cmp     ch, 8
        jb      .n
        jmp     .p
.id:    call    VicRd
        and     al, 0F8h
        cmp     al, 8
        ret
.ports: db      26h, 2Ah, 2Eh, 34h, 0

Set_Vic:                                ; (a << 4) | r to 04h, 05h
        call    Nib
        mov     ah, al
        mov     al, 4
        push    ax
        call    VicWr
        pop     ax
        mov     al, 5
        jmp     VicWr
%endif

; =====================================================================
; Winbond W83759(A)F: bases 4B0h-FFB0h, then 430h-FF30h; 63h-60h written
; to base read back at base+0Ch. Info: reg 80h (bit 7 = software timing).
; Port: the base (index base+4, data base+8).
; =====================================================================
%ifndef VLB_NO_WINBOND
Probe_Winbond:
        mov     bx, 0B0h
.lo:    mov     dx, bx
        add     dh, 4
.b:     mov     ah, 63h
.v:     mov     al, ah
        out     dx, al
        call    Delay
        add     dx, 0Ch
        in      al, dx
        sub     dx, 0Ch
        cmp     al, ah
        je      .hit
        dec     ah
        cmp     ah, 60h
        jae     .v
        inc     dh
        jnz     .b
        cmp     bl, 30h
        je      RetFail
        mov     bl, 30h
        jmp     short .lo
.hit:   add     dx, 4
        mov     al, 80h
        call    R4
        sub     dx, 4
        mov     ah, al
        clc
        ret

Set_Winbond:                            ; the vendor driver's init, VLBPIO's timing
        test    ch, 80h                 ; strapped as a W83759: jumpers set it
        jz      .r
        cmp     bl, 1                   ; levels 1-4: 3 + 3 at the least
        jb      .v
        cmp     bl, 4
        ja      .v
        cmp     ah, 3
        jae     .a
        mov     ah, 3
.a:     cmp     al, 3
        jae     .v
        mov     al, 3
.v:     dec     ah                      ; ((a-1) << 4) | (r+1)
        inc     ax
        call    Nib
        mov     ch, al
        mov     cl, 73h                 ; 81h bits kept (bit 6 = bus over 33 MHz)
        cmp     bp, 34
        ja      .k
        mov     cl, 33h
.k:     add     dx, 4
        mov     al, 81h
        call    R4
        and     al, cl
        or      al, 0Ch
        mov     ah, al
        mov     al, 81h
        call    W4
        mov     al, 83h
        call    R4
        or      al, 0F2h
        mov     ah, al
        mov     al, 83h
        call    W4
        mov     ax, 0FD85h
        call    W4
        mov     ax, 8086h
        call    W4
        mov     bx, 0D88h               ; the primary's drives: timing to 88h,
.d:     mov     ah, ch                  ; 8Ah, and 0Dh to 89h, 8Bh: register
        mov     al, bl                  ; timing, IORDY on, DMA, prefetch and
        call    W4                      ; posted writes off
        inc     bx
        mov     ax, bx
        call    W4
        inc     bx
        cmp     bl, 8Ch
        jb      .d
        mov     ax, 0F8Dh               ; the secondary's: register timing at
        call    W4                      ; 8Ch/8Eh (00h at power-on: 17 + 15
        mov     al, 8Fh                 ; clocks), IORDY, prefetch and posted
        call    W4                      ; writes off. Left on the straps with
                                        ; IORDY on, its reads hung the PC on
                                        ; Douglar's card, and nothing here
                                        ; times its drives
        mov     al, 81h                 ; software timing, not the jumpers
        call    R4
        or      cl, 8Ch
        or      al, 8Ch
        and     al, cl
        mov     ah, al
        mov     al, 81h
        jmp     W4
.r:     ret
%endif

; =====================================================================
; ATronics 2015PL / DTC 803: index E0h / data E4h, then B0h / B4h, reads
; of 3F6h between; register 01h echoes 55h and AAh. Port: index port.
; =====================================================================
%ifndef VLB_NO_2015PL
PlSel:                                  ; BX = index port, AL = index -> DX = data port
        push    ax
        mov     dx, 3F6h
        in      al, dx
        pop     ax
        mov     dx, bx
        out     dx, al
        mov     dx, 3F6h
        in      al, dx
        lea     dx, [bx+4]
        ret
PlW:    call    PlSel                   ; AL = index, AH = value
        mov     al, ah
        out     dx, al
        ret
PlPair: mov     al, 1
        call    PlSel
        in      al, dx
        mov     cl, al                  ; old value
        mov     ax, 5501h
        call    PlW
        mov     al, 1
        call    PlSel
        in      al, dx
        mov     ch, al
        mov     ax, 0AA01h
        call    PlW
        mov     al, 1
        call    PlSel
        in      al, dx
        push    ax
        mov     ah, cl
        mov     al, 1
        call    PlW
        pop     ax
        cmp     ch, 55h
        jne     RetFail
        cmp     al, 0AAh
        jne     RetFail
        ret

Probe_2015pl:
        mov     bx, 0E0h
        call    PlPair
        jnc     .ok
        in      al, 0B1h                ; B0h is a QDI's timing port: leave it be
        call    QdiId
        je      RetFail
        mov     bl, 0B0h
        call    PlPair
        jc      .r
.ok:    mov     dx, bx
.r:     ret

Set_2015pl:                             ; the vendor driver's tables
        xor     ax, ax                  ; AL = table: 0 default, 1 PIO 3, 2 PIO 4
        cmp     bl, 3
        jb      .t
        inc     ax
        cmp     bl, 4
        jb      .t
        inc     ax
.t:     cmp     bp, 27                  ; AH = bus: 25, 33, 40, 50 MHz
        jbe     .b
        inc     ah
        cmp     bp, 36
        jbe     .b
        inc     ah
        cmp     bp, 45
        jbe     .b
        inc     ah
.b:     cmp     bl, 5                   ; level 5: the next slower bus's PIO 4
        jne     .i
        cmp     ah, 1
        je      .d
        cmp     ah, 3
        jne     .i
.d:     dec     ah
.i:     shl     al, 1
        shl     al, 1
        add     al, ah
        shl     al, 1
        mov     ah, 0
        xchg    si, ax
        mov     ax, [PlTab+si]          ; AL = reg 0, AH = reg 1
        or      al, 20h
%ifndef PL2_DEBUG                       ; BIOS debug build: IORDY never on (does
        cmp     bl, 3                   ; an empty drive position hang the bus
        jb      .w                      ; with it on?)
        test    bh, 4                   ; PIO 3/4 tables: IORDY if every drive has it
        jz      .w
        or      al, 80h
%endif
.w:     mov     cx, ax                  ; CL = reg 0, CH = reg 1
        mov     al, 0                   ; the primary's: 00h, 01h
        test    bh, 10h
        mov     bx, dx
        jz      .pw
        mov     al, 4                   ; register 04h bit 5: the secondary is on
        call    PlSel                   ; (not set here: with it set at POST and
        in      al, dx                  ; a drive on the second connector,
        test    al, 20h                 ; Douglar's board stopped at E1h)
        jnz     .s
%ifdef PL2_DEBUG                        ; BIOS debug build only: the turn-on
        mov     ah, al                  ; as in 76805f59, unless something else
        mov     dx, 177h                ; answers at 170h, with POST codes E5h
        in      al, dx                  ; before the write and E6h after it
        inc     al
        jnz     .off
        mov     al, 0E5h
        out     80h, al
        or      ah, 20h
        mov     al, 4
        call    PlW
        mov     al, 0E6h
        out     80h, al
        jmp     short .s
.off:
%endif
        xor     bp, bp                  ; off: VLB_SetPio's CF set
        ret
.s:     mov     al, 2                   ; the secondary's: 02h, 03h
.pw:    mov     ah, cl
        push    ax
        call    PlW
        pop     ax
        inc     ax
        mov     ah, ch
        jmp     PlW
PlTab:  db      04h, 0Ch, 07h, 11h, 0Dh, 1Dh, 0Dh, 1Dh  ; default
        db      00h, 04h, 03h, 08h, 02h, 06h, 03h, 08h  ; PIO 3
        db      00h, 04h, 01h, 05h, 01h, 05h, 03h, 07h  ; PIO 4
%endif

; =====================================================================
; SiS 85C407 (Micronics MIC491): chipset regs 50h-5Ah at 22h/23h must
; differ; out 9Ch,7Fh opens 102h-106h, 104h holds 69h, 67h or 63h.
; =====================================================================
%ifndef VLB_NO_SIS407
Probe_Sis407:
        mov     ah, 50h
        mov     bl, 0                   ; BL = a register differed
.l:     pushf
        cli
        mov     al, ah
        out     22h, al
        call    Delay
        in      al, 23h
        popf
        cmp     ah, 50h
        jne     .c
        mov     bh, al
.c:     cmp     al, bh
        je      .s
        inc     bx
.s:     inc     ah
        cmp     ah, 5Bh
        jb      .l
        test    bl, bl
        jz      RetFail
        pushf
        cli
        mov     al, 7Fh
        out     9Ch, al
        call    Delay
        mov     dx, 102h
.r:     in      al, dx
        call    Delay
        cmp     dl, 4
        jne     .n
        mov     ah, al                  ; 104h
.n:     inc     dx
        cmp     dl, 7
        jb      .r
        mov     al, 0FFh
        out     9Ch, al
        popf
        mov     al, ah
        cmp     al, 69h
        je      .ok
        cmp     al, 67h
        je      .ok
        cmp     al, 63h
        jne     RetFail
.ok:    clc
        ret

Set_Sis407:                             ; the BIOS Setup's Normal / Medium / Fast
        push    bx
        mov     bh, 0
        mov     ah, [S407Tab+bx]
        pop     bx
        pushf
        cli
        mov     al, 7Fh
        out     9Ch, al
        call    Delay
        mov     dx, 104h
        mov     al, ah
        out     dx, al
        call    Delay
        in      al, dx
        call    Delay
        mov     al, 0FFh
        out     9Ch, al
        popf
        ret
S407Tab: db     69h, 69h, 67h, 63h, 63h, 63h
%endif

%ifdef VLB_NAMES
; Names for a setup screen or the boot messages, in ChipTable's order
%macro NAME 2
 %ifndef VLB_NO_%1
        dw      Nm_%1
 %endif
%endmacro
%macro NAMESTR 2
 %ifndef VLB_NO_%1
Nm_%1:  db      %2, 0
 %endif
%endmacro
%macro NAMES 1
        %1      QDI,     "QDI QD6500/6580"
        %1      ADI2,    "Appian ADI/2"
        %1      VIA,     "VIA VT83C461"
        %1      VIA496,  "VIA VT82C496G"
        %1      CMD,     "CMD 640"
        %1      ADD2,    "Dataworld ADD2"
        %1      UMC,     "UMC UM8672F"
        %1      HOLTEK,  "Holtek HT-6560"
        %1      LION3,   "Lion3+"
        %1      SIS,     "SiS VL-IDE"
        %1      OPTI,    "OPTi 82C611"
        %1      PROMISE, "Promise PDC20x30"
        %1      VIC,     "Opus VIC-X"
        %1      WINBOND, "Winbond W83759A"
        %1      2015PL,  "ATronics 2015PL"
        %1      SIS407,  "SiS 85C407"
%endmacro
NameTable:
        NAMES   NAME
        NAMES   NAMESTR
%endif

RetFail:
        stc
        ret

VLB_End:
