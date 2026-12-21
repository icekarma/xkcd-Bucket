#!/usr/bin/perl
use strict;
use warnings;
use Test::More;

# Regression tests for core bucket.pl command regexes

# 1. Edit and search delimiter backreference regexes
my $edit_re = qr{ (.*?)
                  \s+(?:=~|~=)\s+
                  s(\W)
                    ((?:(?!\2).)+)
                  \2
                    ((?:(?!\2).)*)
                  \2
                  ([gi]*)
                  \s* $ }x;

ok( "foo =~ s/a/b/i" =~ $edit_re, "edit slash delimiter matches" );
is_deeply( [ $1, $3, $4, $5 ], [ "foo", "a", "b", "i" ], "edit captures correct" );
ok( "foo =~ s|http://a|http://b|" =~ $edit_re, "edit pipe delimiter with slashes matches" );
is_deeply( [ $3, $4 ], [ "http://a", "http://b" ], "edit pipe captures correct" );
ok( "foo =~ s/a/b/c/" !~ $edit_re, "edit rejects unescaped extra delimiter" );

my $search_re = qr{ (.*?)
                    \s+(?:=~|~=)\s+
                    (\W)
                      ((?:(?!\2).)+)
                    \2 }x;
ok( "foo =~ /bar/ extra" =~ $search_re, "search delimiter matches" );
is_deeply( [ $1, $3 ], [ "foo", "bar" ], "search captures non-greedily up to delimiter" );

# 2. Item pickup regex with metacharacter nick
my $nick = "Bucket[1]";
my $item_re = qr/^(?:
    puts \s (\S.+) \s in \s (?:the \s)? \Q$nick\E(?=\W|$)
  | (?:gives|hands) \s \Q$nick\E \s (\S.+)
  | (?:gives|hands) \s (\S.+) \s to \s \Q$nick\E(?=\W|$)
)/ix;

for my $c (
    [ "puts a shiny coin in the Bucket[1]",   "a shiny coin" ],
    [ "puts a marble in Bucket[1]",           "a marble" ],
    [ "gives Bucket[1] a wrench",             "a wrench" ],
    [ "hands a rusty sword to Bucket[1]",     "a rusty sword" ],
) {
    ok( $c->[0] =~ $item_re, "item pickup matches: $c->[0]" );
    is( ( $1 || $2 || $3 ), $c->[1], "item pickup extracts: $c->[1]" );
}
ok( "hands a sword toBucket[1]" !~ $item_re, "item pickup requires space after 'to'" );

# 3. Gender regexes
my $g1 = qr/^(?:(I|[-\w]+) \s (?:am|is)|
                 I'm(?: \s an?)?) \s
               (
                 male          |
                 female        |
                 androgynous   |
                 inanimate     |
                 full \s name
               )\.?$/ix;
my $g2 = qr/^(I|[-\w]+) \s (am|is) \s an? \s (he|she|him|her|it)\.?$/ix;

ok( "I'm male" =~ $g1, "I'm male matches" );
ok( !defined($1) && lc($2) eq 'male', "I'm male target undef (defaults to who), gender male" );
ok( "I'm a female" =~ $g1, "I'm a female matches" );
ok( "I am full name" =~ $g1, "full name matches" );
ok( "I am random gender" !~ $g1, "unsupported random gender rejected" );
ok( "I am a He" =~ $g2 && lc($3) eq 'he', "pronoun form matches case-insensitively" );

# 4. Shut up duration regex including days (d)
my $shutup_re = qr/^(?:shut \s up | go \s away)
                   (?: \s for \s (\d+)([smhd])?|
                       \s for \s a \s (bit|moment|while|min(?:ute)?))?[.!]?$/xi;
ok( "shut up for 3d" =~ $shutup_re && $1 eq '3' && $2 eq 'd', "shut up accepts days (d)" );
ok( "go away for a while!" =~ $shutup_re && $3 eq 'while', "go away accepts word duration" );

# 5. Interrogative lookup captures trailing phrase ($more)
my $does_re = qr{ ^ \s* (how|what|whom?|where|why)
                        \s+ does
                        \s+ (\S+)
                        \s+ (\w+)
                        (?: \s+ (.*?) )?
                        [?\s]* $ }xi;
ok( "what does Alice like to eat?" =~ $does_re, "does-lookup with trailing phrase matches" );
is_deeply( [ $2, $3, $4 ], [ "Alice", "like", "to eat" ], "does-lookup captures \$more without '?'" );
ok( "what does Alice like?" =~ $does_re && !defined($4), "does-lookup without trailing phrase leaves \$more undef" );

done_testing();
