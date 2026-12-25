# RetrofitBios

Tools that modify an old system BIOS so it handles VL-bus IDE cards and big drives. They turn **MR BIOS 1.60 for OPTi 495 boards** (image `OPTI4BH`) into the **VLB Edition**: MR BIOS's setup and POST, with its hard disk code replaced.

**MR BIOS itself is not included.** You need your own copy of the 64 KB image, MD5 `b90eeb5b060557a7d8d5c95e27437a6d`. The tools check it and stop if it is a different version.

**Status: beta.** It runs on one OPTi 495 board (Am5x86-133) with VL-bus IDE cards, and in 86Box. Nothing else has been tried.

**Expect things to change.** The long-term aim is a general toolset for retrofitting many different BIOSes. Only this one works today. Folders, file names, build steps and settings may all change without notice, so if you build on this, note the commit you used.

## What the VLB Edition adds

- **Its own INT 13h for hard disks:** drives over 8.4 GB (EBIOS) and over 128 GiB (LBA48), block mode and 32-bit transfers. Translation is Auto, CHS, revised ECHS or LBA, set for each drive.
- **VL-bus IDE setup at POST:** it finds the controller chip and sets its PIO timing for the measured bus clock. It then compares slow and fast reads of the drives, and falls back to the slowest timing if they differ.
- **A Storage setup page** in place of the Floppy and Fixed-Disk pages. Press `?` on it to detect the controller and drives.
- **A summary before the boot:** memory, cache, floppies, option ROMs, the controller and each drive.
- **POST codes** for each step of the drive detection.

It needs a 386 or later.

**Chips it sets up:** QDI QD6500 and QD6580, Appian ADI/2, VIA VT83C461, CMD 640, Dataworld ADD2, UMC UM8672F, Holtek HT-6560A and HT-6560B, Lion3+, SiS VL-IDE, OPTi 82C611, Promise PDC20230C and PDC20630, Winbond W83759A, ATronics 2015PL. Any other IDE controller works in Legacy mode, with no timing set.

**What it drops:** the hard disk Format utility, the 47 drive types, and floppies 2 and 3.

## Screenshots

These are from 86Box, with an ATronics 2015PL card and two emulated drives.

**The Storage page**, after `?` has found the drives:

![Storage setup page: floppies, IDE controller settings and a table of four drives](screenshots/storage.png)

**The Summary page**, with the controller, PIO, prefetch and 32-bit settings added:

![Summary setup page](screenshots/summary.png)

**The summary before the boot.** The last two lines come from the test disk, not the BIOS:

![Boot summary: memory, cache, floppies, ROMs, IDE controller and drives](screenshots/boot-summary.png)

## Make the image

**With the DOS patcher,** on a 386 or later, or in DOSBox:

1. Put your MR BIOS image next to [`deploy/VLBPATCH.COM`](deploy/VLBPATCH.COM), named `OPTI4BH.BIN`.
2. Run `VLBPATCH`. It writes `OPTI4VLB.BIN` and checks it.

**From source,** with [NASM](https://www.nasm.us/) 2.16, Perl and Bash (Git Bash on Windows):

1. Put your MR BIOS image at `sources/mrbios-opti4bh-1.60/origional/opti4bh.BIN`.
2. Run `bash bios/overlay/build.sh`. If NASM isn't in `C:\Program Files\NASM`, name it: `NASM=nasm bash bios/overlay/build.sh`.

The result is `bios/overlay/OPTI4BH-VLB.BIN`, the same image the patcher makes.

## Put it on the board

**A wrong BIOS can stop a board from starting. Keep your original chip.**

1. Program the image into a 64 KB chip (27C512 or compatible) with an EPROM programmer.
2. On the first boot CMOS may read as bad. Enter setup with DEL, check the Storage page and save with F10.
3. The controller starts as VLB Autodetect, and the drives as Auto.

If the board doesn't start, put the original chip back.

## What's here

| Path | What |
|---|---|
| [`deploy/`](deploy) | The built DOS programs: `VLBPATCH.COM` makes the image, `DRVTEST.EXE` checks INT 13h on big drives (**it writes to the drive**) |
| [`bios/overlay/`](bios/overlay) | `build.sh` builds the image. `overlay.pl` lays the new code over MR BIOS, checking every place it lands |
| [`bios/i13/`](bios/i13) | The INT 13h hard disk handler |
| [`bios/page/`](bios/page) | The Storage page, the POST hooks, the safety test and the boot summary |
| [`bios/tools/`](bios/tools) | `trace.pl` follows the code in any 64 KB BIOS image, `release/` builds the patcher, [`drivetest/`](bios/tools/drivetest/README.md) is the source of DRVTEST |
| [`vlbasm/vlbide.asm`](vlbasm/vlbide.asm) | VL-bus IDE chip detection and PIO timing |
| [`bios/README.md`](bios/README.md) | How it works: what is cut from MR BIOS, the CMOS map, setup page format, POST codes |

The DOS tools that set and test the same controllers, and the notes on each chip, are in [RetroStorage/VLBPIO](https://github.com/RetroStorage/VLBPIO).

## Licence

- **The BIOS code and its build tools** (`bios/`) are under the GNU GPL, version 2 or later: see [bios/COPYING.txt](bios/COPYING.txt). `trace.pl` and `drivetest/` are not: they are CC0.
- **`vlbide.asm`, the documentation and everything else** are CC0 1.0, public domain: see [LICENSE](LICENSE).
- **MR BIOS** is copyright Microid Research and is under neither licence. See [bios/LICENSE.txt](bios/LICENSE.txt).
