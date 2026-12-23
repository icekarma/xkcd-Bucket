package Billygoat::Rules;

use strict;
use warnings;
use Exporter qw(import);

use constant {
    RE       => 0,
    CHANNEL  => 1,
    ACTION   => 2,
    TIMEOUT  => 3,
    MESSAGE  => 4,
    COMPILED => 5,
    CHANCE   => 6,
    RANGE    => 7,
    CONTINUE => 8,
};

our @EXPORT_OK = qw(
  RE CHANNEL ACTION TIMEOUT MESSAGE COMPILED CHANCE RANGE CONTINUE
  normalize_action
  parse_add_args
  format_rule
  ban_mask
  build_channel_regexes
  prepare_config_for_save
);

my %ACTION_MAP = (
    kb       => "kickban",
    kickban  => "kickban",
    ko       => "knockout",
    kn       => "knockout",
    knockout => "knockout",
    shush    => "shutup",
    shutup   => "shutup",
    k        => "kick",
    kick     => "kick",
    s        => "say",
    say      => "say",
    spam     => "spam",
    d        => "do",
    do       => "do",
);

sub normalize_action {
    my ($act) = @_;
    return "knockout" unless defined $act;
    return $ACTION_MAP{ lc $act } || lc $act;
}

sub parse_add_args {
    my $arg = shift;
    $arg = '' unless defined $arg;
    my %args;

    if ( $arg =~ s/(?:-?channels?|-?chls?|-c)(?: +|:)("[^"]+"|\S+)(?:\s+|$)//i )
    {
        $args{channel} = $1;
        $args{channel} =~ s/^"|"$//g;
    }

    if (
        $arg =~ s/(?:-?action|-a) (?:\s+|:)
                       (?:(kickban|kb)|
                          (knockout|kn|ko)|
                          (shutup|shush)|
                          (kick|k)|
                          (say|s)|
                          (spam)|
                          (do|d)
                          )\b\s*//ix
      )
    {
        $args{action} =
            $1 ? "kickban"
          : $2 ? "knockout"
          : $3 ? "shutup"
          : $4 ? "kick"
          : $5 ? "say"
          : $6 ? "spam"
          :      "do";
    }

    if (
        $arg =~ s/(?:-?timeout|-time|-t) # flag
                   (?:\s+|:)              # space or :
                   (\d+) ([smhd])?        # time spec
                   (?:- (\d+) ([smhd])?)? # range spec
                   \b\s*                  # trailing spaces
                 //ix
      )
    {
        $args{timeout} = $1;
        my $u1 = defined $2 ? lc $2 : '';
        if ( $u1 eq 'm' ) {
            $args{timeout} *= 60;
        } elsif ( $u1 eq 'h' ) {
            $args{timeout} *= 3600;
        } elsif ( $u1 eq 'd' ) {
            $args{timeout} *= 86400;
        }

        if ( defined $3 ) {
            $args{range} = $3;
            my $u2 = defined $4 ? lc $4 : '';
            if ( $u2 eq 'm' ) {
                $args{range} *= 60;
            } elsif ( $u2 eq 'h' ) {
                $args{range} *= 3600;
            } elsif ( $u2 eq 'd' ) {
                $args{range} *= 86400;
            }
        }
    }

    if ( $arg =~ s/(?:-?msg|-?message|-?say|-[sm])(?: +|:)("[^"]+"|\S+)\s*//i )
    {
        $args{message} = $1;
        $args{message} =~ s/^"|"$//g;
    }

    if ( $arg =~ s/-?(?:probability|prob)(?: +|:)(\d+(?:\.\d+)?)%?\s*//i ) {
        $args{chance} = $1;
    }

    if ( $arg =~ s/-?(?:continue|cont)\b\s*//i ) {
        $args{continue} = 1;
    }

    # whatever we have left is our RE
    $args{re} = $arg;

    return %args;
}

sub format_rule {
    my ( $num, $rule ) = @_;

    return sprintf(
        "%d. chl:%s act:%s%s%s%s%s re:/%s/",
        $num,
        $rule->[CHANNEL],
        $rule->[ACTION],
        (
            $rule->[TIMEOUT]
            ? (
                $rule->[RANGE]
                ? " time:$rule->[TIMEOUT]-$rule->[RANGE]"
                : " time:$rule->[TIMEOUT]"
              )
            : ""
        ),
        ( $rule->[MESSAGE] ? " msg:\"$rule->[MESSAGE]\"" : "" ),
        (
                  $rule->[CHANCE]
              and $rule->[CHANCE] != 100 ? " prob:$rule->[CHANCE]%" : ""
        ),
        ( $rule->[CONTINUE] ? " -cont" : "" ),
        $rule->[RE]
    );
}

sub ban_mask {
    my ($userhost) = @_;
    my $mask = $userhost;
    $mask =~ s/^.*!/*!/;
    if ( $mask =~ /^(\*![^@]+@)(\d+\.\d+\.\d+)\.\d+$/ ) {
        return "$1$2.*";
    }
    if ( $mask =~ /^(\*![^@]+@)[^.]+\.([^.]+\..+)$/ ) {
        return "$1*.$2";
    }
    return $mask;
}

sub build_channel_regexes {
    my ( $re_list, $on_error ) = @_;
    my %by_chan;

    foreach my $re ( @{ $re_list || [] } ) {
        my $compiled = eval { qr/$re->[RE]/i };
        if ($@) {
            $on_error->( $re->[RE], $@ ) if ref $on_error eq 'CODE';
            $re->[COMPILED] = undef;
            next;
        }
        $re->[COMPILED] = $compiled;
        for my $chan ( split ' ', ( $re->[CHANNEL] || '*' ) ) {
            push @{ $by_chan{ lc $chan } }, "(?:$re->[RE])";
        }
    }

    my %chan_re;
    foreach my $chan ( keys %by_chan ) {
        my $combined = join "|", @{ $by_chan{$chan} };
        $chan_re{$chan} = qr/$combined/i;
    }

    return \%chan_re;
}

sub prepare_config_for_save {
    my ($config) = @_;
    my %to_save = %$config;
    delete $to_save{re};
    if ( ref $to_save{re_list} eq 'ARRAY' ) {
        $to_save{re_list} = [
            map {
                my @copy = @$_;
                $copy[COMPILED] = undef if @copy > COMPILED;
                \@copy;
            } @{ $to_save{re_list} }
        ];
    }
    return \%to_save;
}

1;
