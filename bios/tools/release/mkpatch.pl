#!/usr/bin/perl
# mkpatch.pl - the patch data for VLBPATCH.COM: only the bytes the new image
# changes, so the patch holds none of MR BIOS's own bytes.
#   perl mkpatch.pl ORIGINAL.BIN NEW.BIN OUT.DAT
# OUT.DAT:	"VLBP", CRC-32 of ORIGINAL, CRC-32 of NEW (dwords), then records
#			(word offset, word length, the new bytes), then word 0, word 0.
#   perl mkpatch.pl --apply ORIGINAL.BIN PATCH.DAT OUT.BIN
# applies it the way VLBPATCH.COM does (a check of the data).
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

my @table = map {
	my $c = $_;
	$c = $c & 1 ? ($c >> 1) ^ 0xEDB88320 : $c >> 1 for 1 .. 8;
	$c
} 0 .. 255;
sub crc32 {
	my $c = 0xFFFFFFFF;
	$c = ($c >> 8) ^ $table[($c ^ $_) & 0xFF] for unpack 'C*', $_[0];
	return $c ^ 0xFFFFFFFF;
}
sub slurp {
	open my $f, '<:raw', $_[0] or die "$_[0]: $!\n";
	local $/;
	my $d = <$f>;
	return $d;
}
sub spew {
	open my $f, '>:raw', $_[0] or die "$_[0]: $!\n";
	print $f $_[1];
	close $f or die "$_[0]: $!\n";
}

if (($ARGV[0] // '') eq '--apply') {
	my (undef, $orig, $pat, $out) = @ARGV;
	my $b = slurp($orig);
	my $p = slurp($pat);
	die "not 64 KB\n" unless length $b == 65536;
	my ($sig, $c1, $c2) = unpack 'a4VV', $p;
	die "not a patch\n" unless $sig eq 'VLBP';
	die sprintf("wrong original: CRC %08X, want %08X\n", crc32($b), $c1) unless crc32($b) == $c1;
	my $i = 12;
	while (1) {
		my ($off, $len) = unpack 'vv', substr($p, $i, 4);
		$i += 4;
		last unless $len;
		substr($b, $off, $len) = substr($p, $i, $len);
		$i += $len;
	}
	die "result CRC wrong\n" unless crc32($b) == $c2;
	spew($out, $b);
	print "applied: $out\n";
	exit;
}

my ($orig, $new, $out) = @ARGV;
die "usage: mkpatch.pl ORIGINAL.BIN NEW.BIN OUT.DAT\n" unless $out;
my $a = slurp($orig);
my $b = slurp($new);
die "both must be 64 KB\n" unless length $a == 65536 && length $b == 65536;
my $p = pack 'a4VV', 'VLBP', crc32($a), crc32($b);
my ($runs, $bytes) = (0, 0);
my $i = 0;
while ($i < 65536) {
	if (substr($a, $i, 1) eq substr($b, $i, 1)) { $i++; next }
	my $start = $i;
	$i++ while $i < 65536 && substr($a, $i, 1) ne substr($b, $i, 1);
	$p .= pack('vv', $start, $i - $start) . substr($b, $start, $i - $start);
	$runs++;
	$bytes += $i - $start;
}
$p .= pack 'vv', 0, 0;
spew($out, $p);
printf "%s: %d bytes in %d runs, %d bytes; CRC %08X -> %08X\n",
	$out, $bytes, $runs, length $p, crc32($a), crc32($b);
