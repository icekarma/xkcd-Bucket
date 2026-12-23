#!/usr/bin/perl
use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);

use Bucket::Util qw(
  trim make_list plural_s commify decommify round_time set_case
  sample_ids resolve_file_output_path sanitize_dump_filename count_tidbit_vars
);

# trim
is( trim("hello?!"),    "hello",   "trim strips trailing punctuation" );
is( trim("..."),        "...",     "trim preserves all-punctuation strings" );
is( trim('a\+b'),       "a+b",     "trim unescapes backslashes" );

# make_list
is( make_list(),                  "[none]",         "make_list empty" );
is( make_list("a"),               "a",              "make_list 1" );
is( make_list("a", "b"),          "a and b",        "make_list 2" );
is( make_list("a", "b", "c"),     "a, b, and c",    "make_list 3" );

# plural_s
is( plural_s(0), "s", "plural_s(0)" );
is( plural_s(1), "",  "plural_s(1)" );
is( plural_s(2), "s", "plural_s(2)" );

# commify / decommify
is( commify(149932),       "149,932",       "commify 6 digits" );
is( commify(217274489),    "217,274,489",   "commify 9 digits" );
is( decommify("a, b,  c"), "a b c",         "decommify collapses commas/spaces" );

# round_time
is_deeply( [ round_time(45) ],     [ 45, "seconds" ], "round_time seconds" );
is_deeply( [ round_time(120) ],    [ 2,  "minutes" ], "round_time minutes" );
is_deeply( [ round_time(7200) ],   [ 2,  "hours" ],   "round_time hours" );
is_deeply( [ round_time(172800) ], [ 2,  "days" ],    "round_time days" );

# set_case
is( set_case( '$noun', 'cat' ),         "cat",       "set_case lower" );
is( set_case( '$Noun', 'big cat' ),     "Big Cat",   "set_case title" );
is( set_case( '$NOUN', 'big cat' ),     "BIG CAT",   "set_case upper" );
is( set_case( '$NOUN', 'iPhone' ),      "iPhone",    "set_case leaves mixed-case value untouched" );

# sample_ids
is_deeply( [ sample_ids( [], 5 ) ], [], "sample_ids empty" );
my @small = sample_ids( [ map { { id => $_ } } 1 .. 5 ], 20 );
is( scalar(@small), 5, "sample_ids caps at available rows" );
my @large = sample_ids( [ map { { id => $_ } } 1 .. 500 ], 20 );
is( scalar(@large), 20, "sample_ids returns exact limit" );
my %uniq = map { $_ => 1 } @large;
is( scalar( keys %uniq ), 20, "sample_ids returns distinct IDs" );

# sanitize_dump_filename
my $safe = sanitize_dump_filename( 'literal', '../../etc/passwd' );
unlike( $safe, qr{/|\.\.}, "sanitize_dump_filename strips slashes and .." );
like( $safe, qr/^literal_[A-Za-z0-9._-]+\.txt$/, "sanitize_dump_filename format" );

# count_tidbit_vars
is( count_tidbit_vars('$a $b ${c}'),       3, "count_tidbit_vars counts bare and braced vars" );
is( count_tidbit_vars('\$a $b $c'),        2, "count_tidbit_vars ignores escaped \$" );
is( count_tidbit_vars('plain text $100'),  0, "count_tidbit_vars ignores dollar amounts" );

# resolve_file_output_path
my $base    = tempdir( CLEANUP => 1 );
my $allowed = "$base/ipc";
my $subdir  = "$allowed/sub";
my $evil    = "$base/ipc-evil";
mkdir $allowed or die $!;
mkdir $subdir  or die $!;
mkdir $evil    or die $!;

is( resolve_file_output_path( "$allowed/out.txt", "", "" ),
    undef, "rejects file write when file_input disabled" );
ok( defined resolve_file_output_path( "$allowed/out.txt", "$allowed/in.txt", "" ),
    "allows file in dirname(file_input)" );
ok( defined resolve_file_output_path( "$subdir/out.txt", "$allowed/in.txt", "" ),
    "allows file in subdirectory of allowed dir" );
is( resolve_file_output_path( "$evil/out.txt", "$allowed/in.txt", "" ),
    undef, "rejects sibling directory sharing prefix" );
is( resolve_file_output_path( "$allowed/../ipc-evil/out.txt", "$allowed/in.txt", "" ),
    undef, "rejects .. traversal" );
is( resolve_file_output_path( "$allowed/", "$allowed/in.txt", "" ),
    undef, "rejects trailing slash" );
is( resolve_file_output_path( $subdir, "$allowed/in.txt", "" ),
    undef, "rejects directory target" );
is( resolve_file_output_path( "$allowed/out\0.txt", "$allowed/in.txt", "" ),
    undef, "rejects NUL byte" );
ok( defined resolve_file_output_path( "$allowed/out.txt", "$base/in.txt", $allowed ),
    "allows file under explicit file_output_dir" );
is( resolve_file_output_path( "$base/out.txt", "$base/in.txt", $allowed ),
    undef, "rejects file outside explicit file_output_dir" );
is( resolve_file_output_path( "$allowed/out.txt", "$base/in.txt", "/" ),
    undef, "rejects root / as file_output_dir" );

done_testing();
