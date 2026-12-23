package Bucket::Math;

use strict;
use warnings;
use Exporter qw(import);

our @EXPORT_OK = qw(eval_math is_valid_math_tokens);

sub is_valid_math_tokens {
    my ($exp) = @_;
    return 0 unless defined $exp and length $exp;

    foreach my $num (
        $exp =~ /([0-9_.]+[eE][+-][0-9_]+|[xX0-9a-fA-F_.]+)/g )
    {
        next
          if $num =~
          /^(?:0[xX][0-9a-fA-F_]+|[0-9_]+(?:\.[0-9_]*)?(?:[eE][+-]?[0-9_]+)?|\.[0-9_]+(?:[eE][+-]?[0-9_]+)?)$/;
        return 0;
    }
    return 1;
}

sub eval_math {
    my ( $exp, $math ) = @_;

    die "Expression too long\n" if length($exp) > 256;

    my @tokens;
    my $pos = 0;
    my $len = length($exp);
    while ( $pos < $len ) {
        my $rest = substr( $exp, $pos );
        if ( $rest =~ /^\s+/g ) {
            $pos += $+[0];
        } elsif ( $rest =~ /^\*\*/ ) {
            push @tokens, [ 'OP', '**' ];
            $pos += 2;
        } elsif ( $rest =~ /^([+\-*\/%()])/ ) {
            push @tokens, [ ( $1 eq '(' || $1 eq ')' ? $1 : 'OP' ), $1 ];
            $pos += 1;
        } elsif ( $rest =~ /^(0[xX][0-9a-fA-F](?:_?[0-9a-fA-F])*)/ ) {
            my $raw = $1;
            $pos += length($raw);
            die "Invalid number\n"
              if $pos < $len and substr( $exp, $pos, 1 ) =~ /[0-9a-fA-FxX_.]/;
            ( my $clean = $raw ) =~ s/_//g;
            die "Number too large\n" if length($clean) > 66;
            my $val =
              $math
              ? $math->new($clean)
              : hex( substr( $clean, 2 ) );
            push @tokens, [ 'NUM', $val ];
        } elsif (
            $rest =~
            /^((?:\d(?:_?\d)*(?:\.(?:\d(?:_?\d)*)?)?|\.\d(?:_?\d)*)(?:[eE][+-]?\d(?:_?\d)*)?)/
          )
        {
            my $raw = $1;
            $pos += length($raw);
            die "Invalid number\n"
              if $pos < $len and substr( $exp, $pos, 1 ) =~ /[0-9a-fA-FxX_.]/;
            ( my $clean = $raw ) =~ s/_//g;
            if ( $clean =~ /[eE]([+-]?\d+)$/ ) {
                die "Number too large\n" if abs($1) > 1000;
            }
            my $val = $math ? $math->new($clean) : ( 0 + $clean );
            push @tokens, [ 'NUM', $val ];
        } else {
            die "Syntax error\n";
        }
    }

    die "Empty expression\n" unless @tokens;

    my $idx       = 0;
    my $depth     = 0;
    my $ops       = 0;
    my $max_depth = 32;
    my $max_ops   = 200;

    my $check_num = sub {
        my ($v) = @_;
        if ( ref $v and $v->can('is_nan') ) {
            die "Math domain error\n" if $v->is_nan();
            die "Number too large\n"  if $v->is_inf();
            my $exp_part = $v->exponent();
            die "Number too large\n"
              if defined $exp_part and abs($exp_part) > 2000;
        } else {
            die "Math domain error\n" if $v =~ /nan/i;
            die "Number too large\n"
              if $v =~ /inf/i or abs($v) > 1e300;
        }
        return $v;
    };

    my ( $parse_add, $parse_mul, $parse_unary, $parse_power, $parse_primary );

    $parse_primary = sub {
        die "Unexpected end of expression\n" if $idx >= @tokens;
        my $tok = $tokens[$idx];
        if ( $tok->[0] eq 'NUM' ) {
            $idx++;
            return $check_num->( $math ? $tok->[1]->copy() : $tok->[1] );
        }
        if ( $tok->[0] eq '(' ) {
            $idx++;
            die "Expression nested too deeply\n" if ++$depth > $max_depth;
            my $val = $parse_add->();
            die "Unbalanced parentheses\n"
              if $idx >= @tokens or $tokens[$idx][0] ne ')';
            $idx++;
            $depth--;
            return $val;
        }
        die "Syntax error\n";
    };

    $parse_power = sub {
        my $base = $parse_primary->();
        if ( $idx < @tokens
            and $tokens[$idx][0] eq 'OP'
            and $tokens[$idx][1] eq '**' )
        {
            $idx++;
            die "Expression too complex\n" if ++$ops > $max_ops;
            my $rhs     = $parse_unary->();
            my $abs_rhs = abs( 0 + "$rhs" );
            die "Number too large\n" if $abs_rhs > 1000;
            if ( $base == 0 and $rhs < 0 ) {
                die "Illegal division by zero\n";
            }
            if ( $abs_rhs > 1 ) {
                if ( ref $base and $base->can('exponent') ) {
                    my $be = $base->exponent();
                    die "Number too large\n"
                      if defined $be and abs($be) * $abs_rhs > 1000;
                }
                my $abs_base = abs( 0 + "$base" );
                if ( $abs_base > 1 ) {
                    my $est_digits = $abs_rhs * ( log($abs_base) / log(10) );
                    die "Number too large\n" if $est_digits > 1000;
                }
            }
            my $res =
              $math
              ? ( $base->copy()->bpow($rhs) )
              : ( $base**$rhs );
            return $check_num->($res);
        }
        return $base;
    };

    $parse_unary = sub {
        die "Unexpected end of expression\n" if $idx >= @tokens;
        if ( $tokens[$idx][0] eq 'OP'
            and ( $tokens[$idx][1] eq '+' or $tokens[$idx][1] eq '-' ) )
        {
            my $op = $tokens[$idx++][1];
            die "Expression too complex\n" if ++$ops > $max_ops;
            my $val = $parse_unary->();
            return $op eq '-' ? -$val : $val;
        }
        return $parse_power->();
    };

    $parse_mul = sub {
        my $lhs = $parse_unary->();
        while ( $idx < @tokens
            and $tokens[$idx][0] eq 'OP'
            and (  $tokens[$idx][1] eq '*'
                or $tokens[$idx][1] eq '/'
                or $tokens[$idx][1] eq '%' ) )
        {
            my $op = $tokens[$idx++][1];
            die "Expression too complex\n" if ++$ops > $max_ops;
            my $rhs = $parse_unary->();
            if ( $op eq '*' ) {
                $lhs = $check_num->( $lhs * $rhs );
            } elsif ( $op eq '/' ) {
                die "Illegal division by zero\n" if $rhs == 0;
                $lhs = $check_num->( $lhs / $rhs );
            } else {
                die "Illegal division by zero\n" if $rhs == 0;
                $lhs = $check_num->( $lhs % $rhs );
            }
        }
        return $lhs;
    };

    $parse_add = sub {
        my $lhs = $parse_mul->();
        while ( $idx < @tokens
            and $tokens[$idx][0] eq 'OP'
            and ( $tokens[$idx][1] eq '+' or $tokens[$idx][1] eq '-' ) )
        {
            my $op = $tokens[$idx++][1];
            die "Expression too complex\n" if ++$ops > $max_ops;
            my $rhs = $parse_mul->();
            $lhs = $check_num->( $op eq '+' ? $lhs + $rhs : $lhs - $rhs );
        }
        return $lhs;
    };

    my $result = eval { $parse_add->() };
    my $err    = $@;
    undef $_
      for ( $parse_add, $parse_mul, $parse_unary, $parse_power, $parse_primary );
    die $err if $err;
    die "Syntax error\n" if $idx < @tokens;
    return $result;
}

1;
