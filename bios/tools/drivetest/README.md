# drivetest

A boot-time check that the BIOS's INT 13h (I13) reads and writes the right
sectors on big drives, across each place where the addressing changes.

| Boundary | LBA | Why |
|---|---|---|
| 528 MB | 1,032,192 | 1024/16/63: the end of untranslated CHS |
| 4.2 GB | 8,257,536 | 1024/128/63 |
| 8.4 GB | 16,450,560 | 1024/255/63: the end of CHS |
| 32 GB | 66,060,288 | 65536/16/63 |
| 128 GiB | 268,435,456 | 2^28: the end of LBA28, LBA48 from here |
| Last | total − 1 | and a read one past it must fail |

The sectors around each boundary (B−32 to B+31) and the last 64 sectors hold a
stamp: `VLBSTAMP`, then the sector's own LBA as a qword, 63 times. So a read
that lands on the wrong sector shows up, and the program says which LBA held
the wrong data.

For each boundary that fits the drive it prints one line:

- **ext**: an EBIOS read (AH=42h) of 16 sectors from B−8, across the boundary.
- **chs**: CHS reads (AH=02h) of B−1 and B, using AH=08h's geometry; `n/a` past
  the end of CHS. With no EBIOS (Mode CHS or ECHS) only this runs, on the
  stamps already there (it can't write them by CHS).
- **write**: an EBIOS write (AH=43h) of `VLBWRITE` + LBA to B+4, read back by
  EBIOS (and CHS where it reaches), with B+3 and B+5 still their own stamps.

It ends with `PASS` or `FAIL`. It always tests drive 80h, whether it booted
from that drive or from a floppy.

## Files

| File | What |
|---|---|
| drvtest.asm | the program, two builds (NASM) |
| DRVTEST.EXE | the DOS program, for real drives (built: `deploy/DRVTEST.EXE`): `nasm -f bin -DDOS -o DRVTEST.EXE drvtest.asm` |
| drvtest.bin | 4 KB boot sectors for the 86Box images (mkdisk.pl puts it at sector 0): `nasm -f bin -o drvtest.bin drvtest.asm` |
| mkdisk.pl | makes and checks stamped 86Box images |

## In 86Box

```
perl mkdisk.pl make disk.img 77504
```

This makes a sparse image (cylinders × 16 × 63 sectors) with the program at
sector 0, stamped, and prints the `hdd_01_parameters` line for 86box.cfg.
Boot the VM; the result is on screen. After, check the image from the host:

```
perl mkdisk.pl check disk.img
```

Each window must still hold its stamps, and B+4 must say `written`.

86Box's IDE disks stop at LBA28, so the 128 GiB edge needs a real drive.

## On a real drive

**This writes to the drive.** Use a drive with nothing on it you want.

1. Copy DRVTEST.EXE to a DOS boot floppy, boot it with
   the drive as primary master (80h), and run `DRVTEST`.
2. It tests drive 80h through the BIOS (INT 13h), not through DOS, so the
   drive doesn't need a DOS partition. Don't load a disk cache first.
3. With no stamps on the drive yet, it asks
   `No stamps found. Write them...? Y/N`. **Y** writes 64 sectors around
   each boundary that fits and the last 64 sectors, then runs the test. Any
   other key stops.
4. Runs after that find the stamps and test straight away. Each run rewrites
   B+4.

A drive over 137 GB covers every boundary, including the LBA48 one at 128 GiB.

The DOS program appends what it printed to `DRVTEST.TXT` in the current
directory (the boot floppy), one run after another, and exits with
ERRORLEVEL 0 on PASS, 1 otherwise. The boot build writes the same log to LBA
8-15 of the drive instead.

## Licence

Written in 2026 by Douglar. To the extent possible under law, the author
has dedicated all copyright and related rights in this document to the
public domain worldwide, under CC0 1.0
(https://creativecommons.org/publicdomain/zero/1.0/). It is distributed
without any warranty.
