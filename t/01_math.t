#!/usr/bin/perl
use strict;
use warnings;
use Test::More;
use Math::BigFloat;

use Bucket::Math qw(eval_math is_valid_math_tokens);

# Token pre-validator tests
ok( is_valid_math_tokens("2 + 3 * 4"),    "basic arithmetic tokens valid" );
ok( is_valid_math_tokens("0xff + 0X1_0"), "hex literals with underscores valid" );
ok( is_valid_math_tokens("1e-3 + 2.5e+2"), "scientific notation with sign valid" );
ok( is_valid_math_tokens(".5 * 4"),       "leading-dot decimal valid" );
ok( !is_valid_math_tokens("0x0.exec(0)"), "rejects 0x0.exec(0) RCE payload" );
ok( !is_valid_math_tokens("0x0..999999"), "rejects 0x0.. range DoS payload" );
ok( !is_valid_math_tokens("dead + beef"), "rejects unprefixed hex words" );

my @cases = (
    [ "2 + 3 * 4",          "14" ],
    [ "(2 + 3) * 4",        "20" ],
    [ "-2**2",              "-4" ],
    [ "(-2)**2",            "4" ],
    [ "2**3**2",            "512" ],
    [ "2**-3",              "0.125" ],
    [ "0xff + 1",           "256" ],
    [ "0X1_00 + 1_000",     "1256" ],
    [ "1e-3 + 2",           "2.001" ],
    [ "10 % 3",             "1" ],
    [ "+5 - -3",            "8" ],
    [ "1e500 ** 0",         "1" ],
    [ "2 ** 100",           "1267650600228229401496703205376" ],
);

for my $mode ( "Math::BigFloat", "" ) {
    my $label = $mode || "native";
    for my $c (@cases) {
        next if $mode eq "" && ( $c->[0] =~ /1e500/ || $c->[0] =~ /2 \*\* 100/ );
        my $got = eval_math( $c->[0], $mode );
        is( "$got", $c->[1], "[$label] $c->[0] == $c->[1]" );
    }

    my @bad = (
        "0x0.exec(0)",
        "0x0..999999999",
        "9**9**9",
        "1/0",
        "1%0",
        "0**-1",
        "(-2)**0.5",
        "1e999999999",
        "(" x 40 . "1" . ")" x 40,
        "1+" x 250 . "1",
        "(1 + 2",
        "1 + 2)",
        "",
    );
    for my $expr (@bad) {
        eval { eval_math( $expr, $mode ) };
        ok( $@, "[$label] rejects unsafe/invalid expression: " . substr( $expr, 0, 24 ) );
    }
}

done_testing();
