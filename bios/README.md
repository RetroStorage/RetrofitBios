# How the VLB Edition works

It lays new code over MR BIOS 1.60 (`OPTI4BH`), in the space of the disk code it removes. Everything stays in one 64 KB ROM at `F000h`. All addresses here are offsets in that segment.

## The build

`bash bios/overlay/build.sh`:

1. Makes `overlay/gen/vlbide.asm` from `vlbasm/vlbide.asm`: 386 code, split into sections that fit the gaps.
2. Assembles `overlay/overlay.asm`, which includes everything else. Each section has its ROM address.
3. Runs `overlay/overlay.pl`, which:
   - checks each `;VERIFY` line in `page/hooks.asm` against your image, so a patch only lands on the code it was written for;
   - fills the cut ranges with 00h, so no old code is left to jump into;
   - checks that every section fits one cut range and that none overlap;
   - sets the byte at `FFFFh` so the 64 KB sum to 00h.

It prints where each section went and the bytes left in each range: 67 in all.

`bash bios/tools/release/release.sh` builds the image and then `deploy/VLBPATCH.COM`.

To modify it for another MR BIOS image, the cut ranges in `overlay.pl`, the patches in `page/hooks.asm` and the section addresses in `overlay.asm` all have to be found again. `tools/trace.pl` helps with that. It disassembles a 64 KB image by following the code from its entry points:

    perl bios/tools/trace.pl IMAGE.BIN sources/mrbios-opti4bh-1.60/symbols/entry-points.txt > out.lst

## What comes out of MR BIOS

No direct jump or call from outside enters these ranges, except the calls that `page/hooks.asm` patches. It lists each one, with what it called and what it calls now.

| Range | Bytes | What |
|---|---:|---|
| `231Ch`-`3281h` | 3,942 | Setup page 6, **Fixed-Disk**: the drive-type screen, "? Identify IDE", and the **Format** utility (`2E93h`-`3220h` use the Format strings) |
| `3282h`-`365Ch` | 987 | Setup page 5, **Floppy**: its record, item tables and code. Floppy A:, B: and Step-Rate moved to the Storage page; floppies 2 and 3 (the secondary adapter at 370h) are dropped. Its strings at `42A9h`-`45E2h` stay: the Summary page uses some of them |
| `CBEDh`-`D351h` | 1,893 | INT 13h fixed-disk handler: function table at `CBEDh`, the hard-disk path from `CC68h`. The INT 13h front end at `CC30h`-`CC67h`, which sends floppies to INT 40h, stays. Diskette tables begin at `D354h` |
| `73D8h`-`7AF4h` | 1,820 | POST disk code: drive detection and IDENTIFY, the BDA drive count (`40:75h`), the INT 13h vector (`74D5h`), the drive-type lookup (`76F9h`), and the 82C611 code (`78C7h`-`7AF4h`) |
| `071Ah`-`0BEAh` | 1,233 | Setup page 7, **VL-Bus IDE** (82C611 only), its strings, and "Press ? to view ATA Rating" |
| `E401h`-`E6D0h` | 720 | Drive types 1-45 (16 bytes each), read through `76F9h`. Types 46-47 (`E6D1h`-`E6F0h`) stay: when MR BIOS shadows itself (`AAA1h`) it copies the 32 bytes at `40:ACh` (the old user types) over them in the shadow copy, fixes the checksum and points INT 41h there. Code put there was overwritten |
| `3FA0h`-`40FFh` | ~350 | The Format and Identify screen scripts, used only from page 6 and page 7 |
| `451Ah`-`488Eh` | 885 | MR BIOS's text for the Floppy and Fixed-Disk pages and Format: Step-Rate help, the adapter legend, floppy type lists, "Fixed Disk 80 (C:)", Landing, Precomp, Translate, Xfer-Mode, the drive-type help. Every string start was searched for as a word across the image outside the cut ranges: the only hits are bytes inside other instructions. MR BIOS's dictionary (`8C5Dh`) reaches its words through pointer tables, which that search covers. Holds `.drvline` |
| `0160h`-`025Fh` | 256 | zeros after the copyright text. No code reads them: the only immediates in this range in traced code are `BP` beep patterns (`15Dh`, `17Dh`, `1DDh`) for the memory-error routine at `F9B8h` |
| **Total** | **~10,250** | |

## INT 13h (`i13/i13.asm`)

- **What it drives:** polled PIO with drive interrupts off, on the two standard channels, four drives.
- **Its drive table** goes into the shadow RAM at `F000h` during POST, so base memory stays 640K. With shadowing off it takes the top 1 KB of base memory instead.
- **Translation on Auto:** CHS up to 1024 cylinders, then LBA-assisted if the drive has LBA, else revised ECHS (at most 1024/240/63, 7.9 GB). Only LBA-assisted drives get the EBIOS calls (41h-48h).
- **32-bit transfers** run only where the safety test or a check on the drive passed.
- **AH=00h** resets the drives, sets the controller's timing again and repeats each drive's set-up, because some chips lose their timing on a reset.

## The safety test (`page/vlbglue.asm`)

It sets the chip to its slowest timing and reads IDENTIFY from each drive in 16 bits. Then it sets the new timing and reads again, 32-bit if that is on. If a drive stops answering or the data differs, the chip goes back to its slowest timing. If only the 32-bit read fails, the timing stays and 32-bit goes off. It runs at POST and when you leave the Storage page after a change. It never writes to a disk.

## CMOS

| CMOS | Holds |
|---|---|
| `1Eh`-`2Dh` | 4 bytes for each drive: primary master, primary slave, secondary master, secondary slave |
| `3Dh` bits 0-2 | PIO speed: 0 Auto, 1-6 = level 0-5. Bits 4-7 are MR BIOS's own |
| `3Eh` bits 0-4 | controller: 0 none found yet, 1-13 the chip found, 30 Disabled, 31 Legacy |
| `3Eh` bit 5 | 32-bit on |
| `3Eh` bit 6 | prefetch off |
| `3Eh` bit 7 | no controller found |

Each drive's bytes:

| Bits | Field |
|---|---|
| byte 0, bits 0-1 | Type: 0 Auto, 1 User, 2 None |
| byte 0, bits 2-3 | Translation: 0 Auto, 1 CHS, 2 ECHS, 3 LBA |
| byte 0, bits 4-7 | Block: 0 Auto, 1 off, 2-8 = 1, 2, 4 .. 64 sectors |
| bytes 1-3 | cylinders (bits 0-13), heads - 1 (bits 14-17), sectors (bits 18-23) |

All zeros means Auto everywhere.

## POST codes

The new code writes these to port 80h while MR BIOS's step `26h` runs. Where a step is per drive, the low digit is the drive: 0 primary master, 1 primary slave, 2 secondary master, 3 secondary slave.

| Code | Step |
|---|---|
| `E0h` | waiting for the primary master, then its reset |
| `E1h` | the chip probes |
| `E5h` | the secondary channel |
| `E2h` | the chip to its slowest timing |
| `A0h`-`A3h` | the safety test's IDENTIFY at the slowest timing |
| `E3h` | the new timing |
| `B0h`-`B3h` | the safety test's IDENTIFY at the new timing |
| `C0h`-`C3h` | INT 13h's IDENTIFY |
| `D0h`-`D3h` | INT 13h sets the drive up |
| `E4h` | the drive table into shadow RAM |
| `EFh` | done |

Waits for a drive time out: about a second each, and up to 30 at `E0h`. A code that stays longer is a hang.

## Setup pages and CMOS in MR BIOS 1.60

**CMOS copy.** MR BIOS works on a RAM copy of CMOS, at **`40:12Ch` + CMOS address**:
- **Load:** `E9B6h` reads `0Eh`-`3Fh` (50 bytes) to `40:13Ah`; `94D0h` reads `40h`-`4Dh` to `40:16Ch`.
- **Save on F10:**
  - `EA16h` writes `0Eh`-`3Fh` back. Before that it puts the standard checksum of `10h`-`2Dh` in `2Eh`/`2Fh` (high byte first) and a 5-bit checksum in `3Fh` bits 0-4. That checksum sums the bytes picked by a bit mask at `E9E6h`.
  - `9501h` writes `40h`-`4Dh`, with a checksum of `40h`-`4Bh` (seeded with `4D52h`, "MR") in `4Ch`/`4Dh`.
- **The rest:** CMOS `4Eh`-`7Fh` isn't used. The BIOS-default values sit in ROM at the same offsets: `951Fh` + (CMOS â `40h`) for the `40h` block; the table for `0Eh`-`3Fh` isn't found yet.

**The menu** is a table of 16 page pointers at `0260h`. At setup entry, `0306h` walks it and calls each page's "show" function; pages that return AL = 0 are left out of the menu bar. The pages: Summary `5D52h`, Energy `365Dh`, Clock `19A2h`, Video `6363h`, Keyboard `39B3h`, Floppy `3282h`, **Fixed-Disk `231Ch`**, **VL-Bus IDE `071Ah`**, Boot-Seq `0BEBh`, Ports `4EA7h`, Shadow `546Ch`, Cache `0DF8h`, Security `578Ch`, DMA `2133h`, Chipset `163Ch`, Info `3B9Bh`.

**A page record** (the DMA page, `2133h`, is the smallest whole example):

| Offset | DMA page | What |
|---|---|---|
| +0 | `0000h` | "show" function, returns AL â  0 to be in the menu; 0 = always |
| +2 | `4CEEh` | title string |
| +4 | `0000h` | work RAM for the page, in paragraphs. The framework zeroes it and passes its segment in DS |
| +6 | `2174h` | draw: titles and every field |
| +8 | `2167h` (a `ret`) | called for the current page on F10, before the CMOS save, and at entry in some modes |
| +0Ah | `21C9h` | the page's own key loop, when the user enters it |
| +0Ch... | | the page's data: field descriptors (5 bytes: screen position word, value column, label string), tables |

The framework calls a handler with `call [cs:bx+si]` (`04CCh`), with BX = the page record and SI = 6, 8 or `0Ah`.

**Helpers the pages use** (their exact register use is still partly inferred, from the DMA page):

| Routine | Does |
|---|---|
| `8D79h` | print a string: SI = string, DX = row/column, AH = style bits |
| `8DC2h` | draw a box: DX = corner, BX = size |
| `524Ah` | call CX field-draw routines from a table at CS:SI |
| `5231h` | draw one field: SI = descriptor, BX:CX = value string, DL = current value, DH = BIOS default. A `*` marks a value that differs from the default |
| `5304h` | show a help line (SI = string) |
| `5373h` | wait for a key and jump through the page's key table at CS:SI: a count byte, then one handler per key pair of the fixed list at `5394h`: PgUp, Esc, Space/Backspace, +, â, Down, Up, Right... |

The DMA page edits its CMOS byte (`48h`, `[174h]`) in the RAM copy directly, and its +8 handler does nothing: the framework's F10 save writes it. The Storage page does the same.

## Licence

This document is CC0 1.0, public domain (https://creativecommons.org/publicdomain/zero/1.0/). [LICENSE.txt](LICENSE.txt) covers the code.
