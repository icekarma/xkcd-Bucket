# BUCKET PLUGIN

use strict;
use warnings;

use BucketBase qw/do config talking/;

sub signals {
    return (qw/on_public/);
}

sub settings {
    return ( meow_chance => [ p => 0.005 ] );
}

sub route {
    my ( $package, $sig, $data ) = @_;

    if (    talking( $data->{chl} ) == -1
        and config("meow_chance")
        and rand(100) < config("meow_chance") )
    {
        BucketBase::do( $data->{chl} => "meows." );
    }

    return 0;
}
