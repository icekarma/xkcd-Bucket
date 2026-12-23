# BUCKET PLUGIN

use strict;
use warnings;

use BucketBase qw/cached_reply Log/;

sub signals {
    return (qw/empty_lookup/);
}

sub route {
    my ( $package, $sig, $data ) = @_;

    if (    $sig eq 'empty_lookup'
        and defined $data->{orig}
        and $data->{orig} =~ /^say (.*)/i )
    {
        if ( $data->{addressed} ) {
            cached_reply( $data->{chl}, $data->{who}, "", "don't know" );
        }
        Log "$data->{who} tried to trigger 'say' in $data->{chl}; ignoring.";
        return 1;
    }

    return 0;
}
