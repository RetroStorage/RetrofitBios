#!/usr/bin/perl
# mkdisk.pl - make or check a drvtest disk image (86Box raw .img, 16 heads, 63 spt)
#
#   perl mkdisk.pl make  <image> <cylinders> [drvtest.bin]
#   perl mkdisk.pl check <image>
#
# make: a sparse file of cylinders*16*63 sectors. drvtest.bin goes at sector 0;
# the window LBA B-32..B+31 around each boundary that fits, and the last 64
# sectors, get "VLBSTAMP" + the LBA as a qword, 63 times.
# check: after drvtest ran, each window must hold its stamps, except B+4,
# which drvtest overwrites with "VLBWRITE" + LBA. Prints one line per window.
use strict;
use warnings;

my @bounds = (1032192, 8257536, 16450560, 66060288, 268435456);
my $WIN = 32;

sub sector {
	my ($magic, $lba) = @_;
	return $magic . pack('VV', $lba & 0xFFFFFFFF, int($lba / 2**32)) x 63;
}

sub windows {
	my ($total) = @_;
	my @w = map { [$_, $_ - $WIN] } grep { $_ + $WIN <= $total } @bounds;
	push @w, ['end', $total - 2 * $WIN];
	return @w;
}

my $cmd = shift // '';
if ($cmd eq 'make') {
	my ($img, $cyls, $bin) = @ARGV;
	die "usage: mkdisk.pl make <image> <cylinders> [drvtest.bin]\n" unless $cyls;
	$bin //= 'drvtest.bin';
	my $total = $cyls * 16 * 63;
	die "$img exists; delete it first\n" if -e $img;

	open my $f, '>:raw', $img or die "$img: $!\n";
	close $f;
	my $win = $img;
	if ($^O eq 'msys' || $^O eq 'cygwin') {	# fsutil needs a Windows path
		chomp($win = `cygpath -w "$img"`);
	}
	$win =~ s{/}{\\}g;
	system('fsutil', 'sparse', 'setflag', $win) == 0
		or warn "fsutil sparse setflag failed: the image won't be sparse\n";

	open $f, '+<:raw', $img or die "$img: $!\n";
	open my $b, '<:raw', $bin or die "$bin: $!\n";
	local $/;
	my $code = <$b>;
	print $f $code;
	for my $w (windows($total)) {
		seek $f, $w->[1] * 512, 0 or die "seek: $!\n";
		print $f sector('VLBSTAMP', $w->[1] + $_) for 0 .. 2 * $WIN - 1;
	}
	close $f or die "$img: $!\n";	# the last window ends the file
	die "size is wrong\n" unless -s $img == $total * 512;
	printf "%s: %d cylinders, %d sectors (%.1f GB), %d windows\n",
		$img, $cyls, $total, $total * 512 / 1e9, scalar windows($total);
	print "86Box: hdd_01_parameters = 63, 16, $cyls, 0, ide\n";
}
elsif ($cmd eq 'check') {
	my ($img) = @ARGV;
	die "usage: mkdisk.pl check <image>\n" unless $img;
	my $total = (-s $img) / 512;
	open my $f, '<:raw', $img or die "$img: $!\n";
	my $fails = 0;
	for my $w (windows($total)) {
		my ($name, $first) = @$w;
		my @bad;
		my $written = 'not written';
		for my $i (0 .. 2 * $WIN - 1) {
			my $lba = $first + $i;
			seek $f, $lba * 512, 0;
			read $f, my $s, 512;
			if ($name ne 'end' && $lba == $name + 4) {
				if ($s eq sector('VLBWRITE', $lba)) { $written = 'written'; next }
			}
			push @bad, $lba unless $s eq sector('VLBSTAMP', $lba);
		}
		$fails += @bad;
		printf "%-10s %s%s\n", $name, @bad ? 'BAD at ' . join(',', @bad) : 'stamps OK',
			$name eq 'end' ? '' : ", B+4 $written";
	}
	print $fails ? "FAIL\n" : "PASS\n";
	exit($fails ? 1 : 0);
}
else {
	die "usage: mkdisk.pl make <image> <cylinders> [drvtest.bin]\n" .
		"       mkdisk.pl check <image>\n";
}
