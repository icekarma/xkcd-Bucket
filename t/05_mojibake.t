#!/usr/bin/perl
use strict;
use warnings;
use utf8;
use Test::More;
use Encode qw(encode);

BEGIN {
    unless ( eval { require YAML; 1 } ) {
        $INC{'YAML.pm'} = 't/mock';
        no strict 'refs';
        *{'YAML::import'} = sub { };
    }
}

require './fix_mojibake.pl';

sub mojibake_once {
    my ($utf8_bytes) = @_;
    return encode( 'UTF-8', decode_mysql_latin1($utf8_bytes) );
}

# Pure ASCII
{
    my ( $cat, $fix, $layers ) = classify_bytes("Hello, world! 123");
    is( $cat, 'ascii', 'pure ASCII classified as ascii' );
    ok( !defined $fix, 'pure ASCII produces no fix' );
}

# Clean UTF-8 must NOT be touched
my @samples = (
    "caf\x{e9}",
    "em\x{2014}dash",
    "ellip\x{2026}",
    "\x{201c}quotes\x{201d}",
    "\x{c1}rbol",                   # UTF-8 C3 81 -> tests MySQL latin1 0x81 hole
    "\x{65e5}\x{672c}\x{8a9e}",
    "party \x{1f389}",
);

for my $s (@samples) {
    my $orig = encode( 'UTF-8', $s );
    my ( $c, $f ) = classify_bytes($orig);
    is( $c, 'clean_utf8', "clean UTF-8 untouched" );
    ok( !defined $f, "clean UTF-8 yields undef fix" );

    my $dbl = mojibake_once($orig);
    my ( $c2, $f2, $l2 ) = classify_bytes($dbl);
    is( $c2, 'double_utf8', "double-encoded UTF-8 detected" );
    is( $l2, 1,             "double-encoded layer count == 1" );
    is( $f2, $orig,         "double-encoded restores exact original UTF-8 bytes" );
}

# Triple-encoded UTF-8
{
    my $orig = encode( 'UTF-8', "caf\x{e9} \x{2014} xkcd" );
    my $trip = mojibake_once( mojibake_once($orig) );
    my ( $c, $f, $l ) = classify_bytes($trip);
    is( $c, 'multi_utf8', 'triple-encoded detected as multi_utf8' );
    is( $l, 2,            'triple-encoded layer count == 2' );
    is( $f, $orig,        'triple-encoded restores exact original UTF-8' );
}

# Partially fixed mixed row
{
    my $clean_part = encode( 'UTF-8', "caf\x{e9} and " );
    my $bad_part   = mojibake_once( encode( 'UTF-8', "\x{2014}test\x{2026}" ) );
    my $expected   = encode( 'UTF-8', "caf\x{e9} and \x{2014}test\x{2026}" );
    my ( $c, $f )  = classify_bytes( $clean_part . $bad_part );
    is( $c, 'mixed_utf8', 'mixed row classified as mixed_utf8' );
    is( $f, $expected,    'mixed row repairs only mojibake span' );
}

# Raw legacy cp1252
{
    my $raw_cp   = "caf\xe9 \x97 hi";
    my $expected = encode( 'UTF-8', "caf\x{e9} \x{2014} hi" );
    my ( $c, $f ) = classify_bytes($raw_cp);
    is( $c, 'raw_cp1252', 'legacy cp1252 classified as raw_cp1252' );
    is( $f, $expected,    'legacy cp1252 converted to UTF-8' );
}

# Ambiguous U+FFFD
{
    my $bad = encode( 'UTF-8', "broken \x{fffd} text" );
    my ( $c, $f ) = classify_bytes($bad);
    is( $c, 'ambiguous', 'U+FFFD classified as ambiguous' );
    ok( !defined $f, 'ambiguous row has no auto-fix' );
}

done_testing();
