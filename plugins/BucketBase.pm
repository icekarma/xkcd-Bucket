#!/usr/bin/perl

package BucketBase;

use strict;
use warnings;
require Exporter;
our @ISA = qw(Exporter);

# utility functions exposed from the main bucket code
my @repeated =
  qw/Log Report say say_long do lookup config save talking cached_reply sql s commify/;
our @EXPORT_OK = ( @repeated, qw(yield post signals commands settings route) );

# make the following subs available for plugins
foreach my $subname (@repeated) {
    no strict 'refs';
    *{$subname} = sub {
        return &{"main::$subname"}(@_);
    };
}

sub yield {
    $::irc->yield(@_);
}

sub post {
    POE::Kernel->post(@_);
}

sub signals {
    return ();
}

sub commands {
    return ();
}

sub settings {
    return ();
}

sub route {
    my ( $package, $sig, $data, $config ) = @_;

    ::Log( "Route not implemented in " . (caller)[1] );
}

1;
