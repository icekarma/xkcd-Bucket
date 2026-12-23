#!/usr/bin/perl
use strict;
use warnings;
use FindBin;
use lib "$FindBin::Bin/../lib";
use Test::More;

use Billygoat::Rules qw(
  RE CHANNEL ACTION TIMEOUT MESSAGE COMPILED CHANCE RANGE CONTINUE
  normalize_action
  parse_add_args
  format_rule
  ban_mask
  build_channel_regexes
  prepare_config_for_save
);

# --- normalize_action ---
is( normalize_action(undef),      'knockout', 'undef action defaults to knockout' );
is( normalize_action('kb'),       'kickban',  'kb -> kickban' );
is( normalize_action('KB'),       'kickban',  'KB -> kickban (case-insensitive)' );
is( normalize_action('ko'),       'knockout', 'ko -> knockout' );
is( normalize_action('kn'),       'knockout', 'kn -> knockout' );
is( normalize_action('knockout'), 'knockout', 'knockout -> knockout' );
is( normalize_action('shush'),    'shutup',   'shush -> shutup' );
is( normalize_action('shutup'),   'shutup',   'shutup -> shutup' );
is( normalize_action('k'),        'kick',     'k -> kick' );
is( normalize_action('s'),        'say',      's -> say' );
is( normalize_action('d'),        'do',       'd -> do' );
is( normalize_action('spam'),     'spam',     'spam -> spam' );
is( normalize_action('CUSTOM'),   'custom',   'unknown action lowercased' );

# --- parse_add_args ---
{
    my %a = parse_add_args(
        '-channels "#xkcd #xkcd-signal" -action ko -timeout 5m-2h -msg "no spam" -prob 12.5% -continue foo.*bar'
    );
    is( $a{channel},  '#xkcd #xkcd-signal', 'quoted multi-channel parsed' );
    is( $a{action},   'knockout',           'ko action parsed as knockout' );
    is( $a{timeout},  300,                  '5m timeout -> 300s' );
    is( $a{range},    7200,                 '2h range -> 7200s' );
    is( $a{message},  'no spam',            'quoted message parsed' );
    is( $a{chance},   '12.5',               'decimal probability parsed' );
    is( $a{continue}, 1,                    '-continue sets flag to 1' );
    is( $a{re},       'foo.*bar',           'remaining regex preserved' );
}

{
    my %a = parse_add_args('-c:#test -a:kb -t:30-1d -m:bye -cont badword');
    is( $a{channel},  '#test',   'colon syntax channel parsed' );
    is( $a{action},   'kickban', 'colon syntax kb -> kickban' );
    is( $a{timeout},  30,        'unitless timeout parsed in seconds' );
    is( $a{range},    86400,     '1d range -> 86400s' );
    is( $a{message},  'bye',     'unquoted message parsed' );
    is( $a{continue}, 1,         '-cont sets flag to 1' );
    is( $a{re},       'badword', 'regex preserved with colon flags' );
}

{
    my %a = parse_add_args(undef);
    is( $a{re}, '', 'undef arg returns empty regex without warning' );
}

# --- format_rule ---
{
    my $rule = [ 'spam+', '#xkcd', 'knockout', 60, 'nope', undef, 50, 120, 1 ];
    is(
        format_rule( 3, $rule ),
        '3. chl:#xkcd act:knockout time:60-120 msg:"nope" prob:50% -cont re:/spam+/',
        'format_rule formats full rule cleanly'
    );

    my $simple = [ 'hi', '*', 'say', 0, 'hello', undef, 100, undef, undef ];
    is(
        format_rule( 1, $simple ),
        '1. chl:* act:say msg:"hello" re:/hi/',
        'format_rule omits default timeout/prob/continue'
    );
}

# --- ban_mask ---
is(
    ban_mask('bob!~user@192.0.2.42'),
    '*!~user@192.0.2.*',
    'IPv4 masks last octet'
);
is(
    ban_mask('bob!user@hide-33D50916.dsl.rcsntx.swbell.net'),
    '*!user@*.dsl.rcsntx.swbell.net',
    '3+ label hostname masks leftmost label'
);
is(
    ban_mask('bob!user@87B136C.2F31D6F.E582708A.IP'),
    '*!user@*.2F31D6F.E582708A.IP',
    'cloak masks leftmost label'
);
is(
    ban_mask('bob!user@example.com'),
    '*!user@example.com',
    '2-label host left unmasked'
);
is(
    ban_mask('bob!user@localhost'),
    '*!user@localhost',
    'single-label host left unmasked'
);

# --- build_channel_regexes ---
{
    my @errors;
    my $rules = [
        [ 'foo',     '#XKCD #Other', 'kick', 0, '', undef, 100, undef, undef ],
        [ '[unclosed', '#xkcd',      'kick', 0, '', undef, 100, undef, undef ],
        [ 'bar|baz', '*',            'say',  0, '', undef, 100, undef, undef ],
    ];

    my $chan_re = build_channel_regexes(
        $rules,
        sub { push @errors, [@_] }
    );

    is( scalar(@errors), 1, 'invalid regex triggers on_error once' );
    is( $errors[0][0], '[unclosed', 'on_error receives failing pattern' );
    ok( defined $rules->[0][COMPILED], 'valid rule 0 compiled' );
    ok( !defined $rules->[1][COMPILED], 'invalid rule 1 has undef COMPILED' );
    ok( defined $rules->[2][COMPILED], 'valid rule 2 compiled' );

    ok( exists $chan_re->{'#xkcd'},  'multi-channel rule indexed under #xkcd (lowercased)' );
    ok( exists $chan_re->{'#other'}, 'multi-channel rule indexed under #other (lowercased)' );
    ok( exists $chan_re->{'*'},      'wildcard rule indexed under *' );

    unlike( '',       $chan_re->{'#xkcd'}, 'master regex does not have leading | matching empty string' );
    unlike( 'quux',   $chan_re->{'#xkcd'}, 'master regex does not match unrelated string' );
    like(   'FOO',    $chan_re->{'#xkcd'}, 'master regex matches case-insensitively' );
    like(   'FOO',    $rules->[0][COMPILED], 'individual compiled regex matches case-insensitively' );
    unlike( 'hello',  $chan_re->{'*'},     'wildcard master regex does not match unrelated string' );
    like(   'BAZ',    $chan_re->{'*'},     'wildcard master regex matches alternation cleanly' );

    my $empty = build_channel_regexes( [] );
    is_deeply( $empty, {}, 'empty rule list produces empty hash' );
}

# --- prepare_config_for_save ---
{
    my $cfg = {
        nick    => 'Billygoat',
        re_list => [
            [ 'hello', '#xkcd', 'say', 0, 'hi', undef, 100, undef, undef ],
        ],
    };
    $cfg->{re} = build_channel_regexes( $cfg->{re_list} );
    ok( defined $cfg->{re}{'#xkcd'},          'live config has compiled channel regex' );
    ok( defined $cfg->{re_list}[0][COMPILED], 'live rule has compiled regex' );

    my $saved = prepare_config_for_save($cfg);
    ok( !exists $saved->{re},                   'saved copy strips top-level re' );
    ok( !defined $saved->{re_list}[0][COMPILED], 'saved copy clears COMPILED slot' );
    is( $saved->{re_list}[0][RE], 'hello',      'saved copy preserves rule pattern' );

    # Ensure live config was NOT mutated
    ok( defined $cfg->{re}{'#xkcd'},          'live config re still intact after prepare_config_for_save' );
    ok( defined $cfg->{re_list}[0][COMPILED], 'live rule COMPILED still intact after prepare_config_for_save' );
}

# --- Structural checks on billygoat.pl ---
{
    my $script = "$FindBin::Bin/../billygoat.pl";
    open my $fh, '<', $script or die "Cannot open $script: $!";
    my @lines = <$fh>;
    close $fh;

    unlike( $lines[0], qr/-w\b/, 'shebang does not use global -w flag' );
    ok( ( grep { /^\s*use warnings;/ } @lines ), 'billygoat.pl enables lexical use warnings' );
    ok( ( grep { /FindBin::Bin\/\.\.\/lib/ } @lines ), 'billygoat.pl adds ../lib for ~billygoat/bin layout' );

    my @legacy_amps;
    for my $i ( 0 .. $#lines ) {
        my $line = $lines[$i];
        next if $line =~ /^\s*#/;
        if ( $line =~ /(?<!\\)&[A-Za-z_]\w*/ ) {
            push @legacy_amps, sprintf( 'line %d: %s', $i + 1, $line );
        }
    }
    is_deeply( \@legacy_amps, [], 'zero legacy &sub calls in billygoat.pl' );

    my $after_run = 0;
    my @post_run_decls;
    for my $i ( 0 .. $#lines ) {
        my $line = $lines[$i];
        if ( $line =~ /^\s*POE::Kernel->run\s*;/ ) {
            $after_run = 1;
            next;
        }
        next unless $after_run;
        if ( $line =~ /^(?:my|our)\s+[\$\@\%]/ ) {
            push @post_run_decls, sprintf( 'line %d: %s', $i + 1, $line );
        }
    }
    ok( $after_run, 'found POE::Kernel->run; in billygoat.pl' );
    is_deeply( \@post_run_decls, [], 'no top-level my/our declarations after POE::Kernel->run;' );
}

done_testing();
