#!/usr/bin/perl
use strict;
use warnings;
use Test::More;

open my $fh, '<', 'bucket.pl' or die "Can't open bucket.pl: $!";
local $/;
my $src = <$fh>;
close $fh;
$src =~ s/\r\n/\n/g;

# 1. No top-level lexical/package initializations after POE::Kernel->run
my ( $before_run, $after_run ) = split /^POE::Kernel->run;\n/m, $src, 2;
ok( defined $after_run, "found POE::Kernel->run;" );

my @after_decls = ( $after_run =~ /^(?:my|our)\s+\S+.*$/mg );
is_deeply( \@after_decls, [],
    "no top-level my/our initializations appear after POE::Kernel->run;" );

# 2. %DB_HANDLERS is initialized BEFORE POE::Kernel->run and every target sub exists
like( $before_run, qr/^my %DB_HANDLERS = \(/m,
    "%DB_HANDLERS is initialized before POE::Kernel->run;" );

my ($map_body) = $before_run =~ /^my %DB_HANDLERS = \((.*?)\n\);/ms;
ok( defined $map_body, "extracted %DB_HANDLERS entries" );

my %handlers;
while ( $map_body =~ /^\s*(\w+)\s*=>\s*\\&(\w+),/mg ) {
    $handlers{$1} = $2;
}
ok( scalar( keys %handlers ) >= 30,
    "at least 30 DB handlers registered (" . scalar( keys %handlers ) . ")" );

for my $cmd ( sort keys %handlers ) {
    my $subname = $handlers{$cmd};
    like( $src, qr/^sub \Q$subname\E\b/m,
        "DB handler '$cmd' -> sub $subname exists" );
}

done_testing();
