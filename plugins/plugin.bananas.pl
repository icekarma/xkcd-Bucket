# BUCKET PLUGIN

use strict;
use warnings;

use BucketBase qw/say config talking/;

sub signals {
    return (qw/on_public/);
}

sub settings {
    return ( bananas_chance => [ p => 0.02 ] );
}

sub route {
    my ( $package, $sig, $data ) = @_;

    if (    talking( $data->{chl} ) == -1
        and config("bananas_chance")
        and rand(100) < config("bananas_chance") )
    {
        say( $data->{chl} => "Bananas!" );
    }

    return 0;
}
