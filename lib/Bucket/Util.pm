package Bucket::Util;

use strict;
use warnings;
use Cwd qw(abs_path);
use File::Basename qw(dirname);
use Exporter qw(import);

our @EXPORT_OK = qw(
  trim
  make_list
  plural_s
  commify
  decommify
  round_time
  set_case
  sample_ids
  resolve_file_output_path
  sanitize_dump_filename
  count_tidbit_vars
);

sub trim {
    my ($msg) = @_;

    $msg =~ s/[^\w+]+$// if $msg !~ /^[^\w+]+$/;
    $msg =~ s/\\(.)/$1/g;

    return $msg;
}

sub make_list {
    my @list = @_;

    return "[none]" unless @list;
    return $list[0] if @list == 1;
    return join " and ", @list if @list == 2;
    my $last = $list[-1];
    return join( ", ", @list[ 0 .. $#list - 1 ] ) . ", and $last";
}

sub plural_s {
    return $_[0] == 1 ? "" : "s";
}

sub commify {
    my ($num) = @_;
    1 while ( $num =~ s/(\d)(\d\d\d)\b/$1,$2/ );
    return $num;
}

sub decommify {
    my ($string) = @_;

    $string =~ s/\s*,\s*/ /g;
    $string =~ s/\s\s+/ /g;

    return $string;
}

sub round_time {
    my ($dt) = @_;
    my $units = "second";

    if ( $dt > 60 ) {
        $dt /= 60;    # minutes
        $units = "minute";

        if ( $dt > 60 ) {
            $dt /= 60;    # hours
            $units = "hour";

            if ( $dt > 24 ) {
                $dt /= 24;    # days
                $units = "day";

                if ( $dt > 7 ) {
                    $dt /= 7;    # weeks
                    $units = "week";
                }
            }
        }
    }
    $dt = int($dt);

    $units .= plural_s($dt);

    return ( $dt, $units );
}

sub set_case {
    my ( $var, $value ) = @_;

    my $case;
    $var =~ s/\W+//g;
    if ( $var =~ /^[A-Z_]+$/ ) {
        $case = "U";
    } elsif ( $var =~ /^[A-Z][a-z_]+$/ ) {
        $case = "u";
    } else {
        $case = "l";
    }

    # values that already include capitals are never modified
    if ( $value =~ /[A-Z]/ or $case eq "l" ) {
        return $value;
    } elsif ( $case eq 'U' ) {
        return uc $value;
    } elsif ( $case eq 'u' ) {
        return join " ", map { ucfirst } split ' ', $value;
    }
    return $value;
}

sub sample_ids {
    my ( $rows, $limit ) = @_;
    return () unless ref $rows eq 'ARRAY' and @$rows and $limit > 0;
    my @ids = map { $_->{id} } @$rows;
    my $n   = @ids < $limit ? scalar(@ids) : $limit;
    for ( my $i = 0 ; $i < $n ; $i++ ) {
        my $j = $i + int( rand( @ids - $i ) );
        @ids[ $i, $j ] = @ids[ $j, $i ];
    }
    return @ids[ 0 .. $n - 1 ];
}

sub resolve_file_output_path {
    my ( $target, $file_input, $file_output_dir ) = @_;

    return undef unless defined $file_input and length $file_input;
    return undef unless defined $target and $target =~ m#^/#;
    return undef
      if $target =~ /\0/
      or $target =~ m{/$}
      or $target =~ m{(?:^|/)\.\.(?:/|$)};

    my $allowed_dir =
      ( defined $file_output_dir and length $file_output_dir )
      ? $file_output_dir
      : dirname($file_input);
    my $real_dir = abs_path($allowed_dir);
    return undef unless defined $real_dir and -d $real_dir;
    $real_dir =~ s{/$}{} unless $real_dir eq '/';
    return undef if $real_dir eq '/';

    my $parent = abs_path( dirname($target) );
    return undef unless defined $parent and -d $parent;
    $parent =~ s{/$}{} unless $parent eq '/';
    return undef
      unless $parent eq $real_dir
      or index( $parent, "$real_dir/" ) == 0;

    my $resolved = "$parent/" . substr( $target, rindex( $target, '/' ) + 1 );
    return undef if -l $resolved or -d $resolved;
    return $resolved;
}

sub sanitize_dump_filename {
    my ( $prefix, $name ) = @_;
    ( my $safe = $name ) =~ s/[^A-Za-z0-9._-]/_/g;
    $safe =~ s/\.\.+/_/g;
    $safe = substr( $safe, 0, 200 );
    return "${prefix}_${safe}.txt";
}

sub count_tidbit_vars {
    my ($tidbit) = @_;
    return 0 unless defined $tidbit;
    my @vars = ( $tidbit =~ /(?<!\\)\$(?:[a-zA-Z_]\w*|\{[a-zA-Z_]\w*\})/g );
    return scalar(@vars);
}

1;
