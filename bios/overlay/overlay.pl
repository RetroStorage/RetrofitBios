#!/usr/bin/perl
# overlay.pl - lays overlay.bin's sections over the MR BIOS image.
#   perl overlay.pl ORIGINAL.BIN overlay.bin overlay.map hooks.asm OUT.BIN
#
# Every section must land where it's allowed to:
#   - .patch_* sections inside the bytes a ";VERIFY addr bytes" line in
#     hooks.asm names, and those bytes must be what the original has;
#   - every other section inside one cut range (below), which is filled
#     with 00h first, so nothing of the old code is left to jump into.
# Then the byte at FFFFh is set so the 64 KB sum to 00h.
#
# Copyright (C) 2026 Douglar. Part of the OPTi 495 VLB BIOS.
#
# This program is free software; you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation; either version 2 of the License, or
# (at your option) any later version. It comes WITHOUT ANY WARRANTY;
# see the GNU General Public License (COPYING) for details.
use strict;
use warnings;

my ($orig, $bin, $map, $hooks, $out) = @ARGV;
die "usage: overlay.pl ORIGINAL.BIN overlay.bin overlay.map hooks.asm OUT.BIN\n" unless $out;

# The ranges cut from MR BIOS (../README.md, "What comes out of MR BIOS").
# .hooks stops one short of 40FFh only so the end of its gap stays clear.
my @cut = (
  [0x0160, 0x025F],	# zeros: unused now (spare)
  [0x071A, 0x0BEA],	# page 7, VL-Bus IDE
  [0x231C, 0x365C],	# Fixed-Disk page and Format, then the Floppy page (3282h)
  [0x3FA0, 0x40FF],	# Format scripts
  [0x451A, 0x488E],	# Floppy page and Fixed-Disk page text (unreferenced: checked 2026-12-05)
  [0x73D8, 0x7AF4],	# POST disk code
  [0xCBED, 0xD351],	# INT 13h hard disk
  [0xE401, 0xE6D0],	# drive-type table, types 1-45: at shadowing (AAA1h) MR BIOS writes
			# 40:ACh (old user types 46, 47) over E6D1h-E6F0h and points INT 41h there
);
my $CHECKSUM = 0xFFFF;

sub slurp { open my $f, '<:raw', $_[0] or die "$_[0]: $!\n"; local $/; my $d = <$f>; $d }
my $img = slurp($orig);
my $new = slurp($bin);
die "$orig: not 64 KB\n" unless length($img) == 0x10000;

# ;VERIFY lines
my %verify;
open my $h, '<', $hooks or die "$hooks: $!\n";
while (<$h>) {
  next unless /^;VERIFY\s+([0-9A-Fa-f]+)\s+([0-9A-Fa-f]+)/;
  my ($a, $want) = (hex $1, uc $2);
  my $have = uc unpack('H*', substr($img, $a, length($want) / 2));
  die sprintf("VERIFY %04X: the image has %s, not %s\n", $a, $have, $want) unless $have eq $want;
  $verify{$a} = length($want) / 2;
}

# Sections from the NASM map:  Vstart  Start  Stop  Length  Class  Name
my @sec;
open my $m, '<', $map or die "$map: $!\n";
my $in = 0;
while (<$m>) {
  $in = 1, next if /^Vstart\s+Start\s+Stop\s+Length\s+Class\s+Name/;
  $in = 0 if $in && /^\s*$/;
  next unless $in;
  my ($vstart, $start, $stop, $len, $class, $name) = split;
  push @sec, { name => $name, v => hex $vstart, f => hex $start, n => hex $len };
}
die "$map: no sections\n" unless @sec;

for my $c (@cut) { substr($img, $c->[0], $c->[1] - $c->[0] + 1) = "\0" x ($c->[1] - $c->[0] + 1) }

my %used;
for my $s (sort { $a->{v} <=> $b->{v} } @sec) {
  my ($v, $n) = ($s->{v}, $s->{n});
  next unless $n;
  my $end = $v + $n - 1;
  if ($s->{name} =~ /^\.patch_/) {
    die sprintf("%s at %04X: no ;VERIFY line there\n", $s->{name}, $v) unless $verify{$v};
    die sprintf("%s: %d bytes, ;VERIFY covers %d\n", $s->{name}, $n, $verify{$v}) if $n > $verify{$v};
  } else {
    my ($c) = grep { $v >= $_->[0] && $end <= $_->[1] } @cut;
    die sprintf("%s: %04X-%04X isn't inside a cut range\n", $s->{name}, $v, $end) unless $c;
    die sprintf("%s: reaches the checksum byte\n", $s->{name}) if $end >= $CHECKSUM;
  }
  for ($v .. $end) {
    die sprintf("%s overlaps %s at %04X\n", $s->{name}, $used{$_}, $_) if $used{$_};
    $used{$_} = $s->{name};
  }
  substr($img, $v, $n) = substr($new, $s->{f}, $n);
  printf "%-12s %04X-%04X %5d bytes\n", $s->{name}, $v, $end, $n;
}

# Free space left in each cut range
for my $c (@cut) {
  my $free = grep { !$used{$_} } $c->[0] .. $c->[1];
  printf "free         %04X-%04X %5d of %d\n", @$c, $free, $c->[1] - $c->[0] + 1;
}

substr($img, $CHECKSUM, 1) = "\0";
my $sum = 0;
$sum += $_ for unpack('C*', $img);
substr($img, $CHECKSUM, 1) = chr((-$sum) & 0xFF);
$sum = 0;
$sum += $_ for unpack('C*', $img);
die "checksum didn't come out 00h\n" if $sum & 0xFF;
printf "checksum     FFFFh = %02Xh, sum 00h\n", ord substr($img, $CHECKSUM, 1);

open my $o, '>:raw', $out or die "$out: $!\n";
print $o $img;
close $o;
print "wrote $out\n";
