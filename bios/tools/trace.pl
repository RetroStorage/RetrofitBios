#!/usr/bin/perl
# trace.pl - recursive-descent pass over a 64 KB system BIOS image (F000h).
#
# ndisasm decodes linearly, so data in the middle of the image throws its
# instruction boundaries off. This runs ndisasm again and again with sync
# points (-s) at every address reached so far by control flow, until no new
# address turns up. From each reached address it follows the listing
# forward (the fall-through path) until an unconditional transfer.
#
#   perl trace.pl IMAGE.BIN [entries.txt] > out.lst
#
# entries.txt: extra hex addresses (one per line, # comments), for code that
# is only reached through tables or pointers.
#
# Output: the final listing, with each line marked in column 1:
#   'C' code reached by flow, ' ' not reached (data or unknown code).
# A summary goes to STDERR: code bytes, ranges, and the indirect transfers
# that need a table decoded by hand.
use strict;
use warnings;

my ($img, $entf) = @ARGV;
die "usage: trace.pl IMAGE.BIN [entries.txt]\n" unless $img;
my $ndisasm = $ENV{NDISASM} // "/c/Program Files/NASM/ndisasm.exe";

my %seed = map { $_ => 1 } (0xFFF0);
open my $imgf, "<:raw", $img or die "$img: $!"; my $image = do { local $/; <$imgf> }; close $imgf;
sub word_at { unpack "v", substr($image, $_[0] & 0xFFFF, 2) }
# entries.txt lines: "ADDR" = code entry; "T BASE COUNT" = table of COUNT near code pointers at BASE
if ($entf) {
    open my $e, "<", $entf or die "$entf: $!";
    while (<$e>) {
        s/#.*//;
        if (/^\s*T\s+([0-9A-Fa-f]+)\s+([0-9A-Fa-f]+)/) { $seed{ word_at(hex($1) + 2*$_) } = 1 for 0 .. hex($2) - 1; next }
        for my $h (/([0-9A-Fa-f]+)/g) { $seed{hex $h} = 1 }
    }
}

my (%code, %lines, @order, %indirect);
my %sync = %seed;
for (my $pass = 1; ; $pass++) {
    my $args = join ' ', map { sprintf "-s 0x%X", $_ } sort { $a <=> $b } keys %sync;
    my @out = `"$ndisasm" -b 16 $args "$img"`;
    die "ndisasm failed\n" if $?;
    %lines = (); @order = ();
    for (@out) {
        next unless /^([0-9A-F]{8})\s+([0-9A-F]+)\s+(.*?)\s*$/;
        my $a = hex $1; next if $a > 0xFFFF;
        $lines{$a} = [$2, $3]; push @order, $a;
    }
    my %next; for my $i (0 .. $#order - 1) { $next{$order[$i]} = $order[$i + 1] }

    %code = (); %indirect = ();
    my @work = sort { $a <=> $b } keys %sync;
    my %new;
    while (defined(my $a = shift @work)) {
        while (defined $a && exists $lines{$a} && !$code{$a}) {
            $code{$a} = 1;
            my ($hex, $ins) = @{ $lines{$a} };
            my $stop = 0;
            my $tgt;
            if ($ins =~ /^(?:jmp|call)\s+0xf000:0x([0-9a-f]+)$/i) { $tgt = hex $1 }
            elsif ($ins =~ /^(?:jmp|call|j\w+|loop\w*|jcxz)\s+(?:short\s+|near\s+)?0x([0-9a-f]+)$/i) { $tgt = hex $1 }
            elsif ($ins =~ /^(?:jmp|call)\s+(?:word\s+|far\s+|dword\s+)?(.*)$/i && $ins !~ /0x[0-9a-f]+:/i) {
                $indirect{$a} = $ins;
            }
            # ROM-stack call: "mov sp,X" with X just past this code; the word at X is the return address
            if ($ins =~ /^mov sp,0x([0-9a-f]+)$/i) { my $x = hex $1; $tgt = word_at($x) if $x > $a && $x - $a < 32 }
            if (defined $tgt) {
                unless ($sync{$tgt}) { $new{$tgt} = 1 }
                push @work, $tgt;
            }
            $stop = 1 if $ins =~ /^(?:jmp|ret|retf|iret|iretd|hlt\b)/i && $ins !~ /^jmp\s+short\s+\$\+2/;
            $stop = 1 if $ins =~ /^db\b/;
            last if $stop;
            $a = $next{$a};
            if (defined $a && !$sync{$a} && !$code{$a}) { }   # plain fall-through
        }
    }
    # a fall-through address that ndisasm had to resync away from would be lost;
    # every reached line already starts an instruction, so add them all as syncs
    my $added = grep { !$sync{$_} } keys %new;
    $sync{$_} = 1 for keys %new;
    print STDERR "pass $pass: ", scalar(keys %code), " code lines, $added new targets\n";
    last unless $added;
    last if $pass > 60;
}

my $bytes = 0; my @ranges; my ($rs, $re);
for my $a (@order) {
    my $len = length($lines{$a}[0]) / 2;
    if ($code{$a}) {
        $bytes += $len;
        if (defined $re && $a == $re) { $re = $a + $len }
        else { push @ranges, [$rs, $re] if defined $rs; ($rs, $re) = ($a, $a + $len) }
    }
}
push @ranges, [$rs, $re] if defined $rs;
for my $a (@order) {
    printf "%s%04X  %-16s %s\n", ($code{$a} ? 'C' : ' '), $a, $lines{$a}[0], $lines{$a}[1];
}
printf STDERR "code: %d bytes in %d ranges\n", $bytes, scalar @ranges;
print STDERR "indirect transfers (need tables decoded):\n";
printf STDERR "  %04X  %s\n", $_, $indirect{$_} for sort { $a <=> $b } keys %indirect;
