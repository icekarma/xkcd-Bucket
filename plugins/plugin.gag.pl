# BUCKET PLUGIN

use strict;
use warnings;

use BucketBase qw/do config lookup talking Report/;
my %gagged;
my %allow_fidget;

sub signals {
    return (qw/on_public say do onunload/);
}

sub settings {
    return (
        gagged_factoid => [ s => 'fidget' ],
        gagged_resist  => [ p => 1 ],
    );
}

sub commands {
    my $my_nick = config("nick") || "Bucket";
    return (
        {
            label     => 'gag',
            addressed => 0,
            operator  => 1,
            editable  => 0,
            re        => qr/^gags \Q$my_nick\E\W*$/i,
            callback  => \&shush,
        },
        {
            label     => 'release',
            addressed => 0,
            operator  => 1,
            editable  => 0,
            re        => qr/^releases \Q$my_nick\E\W*$/i,
            callback  => \&free,
        },
    );
}

sub route {
    my ( $package, $sig, $data ) = @_;

    if ( $sig eq 'onunload' ) {
        for my $chl ( keys %gagged ) {
            talking( $chl, -1 ) if delete $gagged{$chl};
        }
        %allow_fidget = ();
        return 0;
    }

    if ( $sig eq 'on_public' ) {
        my $my_nick = config("nick") || "Bucket";
        if (    $gagged{$data->{chl}}
            and $data->{op}
            and defined $data->{msg}
            and $data->{msg} =~ /^releases \Q$my_nick\E\W*$/i )
        {
            free($data);
            return 1;
        }

        if ( $gagged{$data->{chl}} and $data->{addressed} and $data->{op} ) {
            $gagged{$data->{chl}} = 0;
            delete $allow_fidget{$data->{chl}};
            talking( $data->{chl}, -1 );
            Report( "$data->{who} removed gag in $data->{chl} by addressing" );
            return 0;
        }

        if (    $gagged{$data->{chl}}
            and config("gagged_resist")
            and rand(100) < config("gagged_resist") )
        {
            $allow_fidget{$data->{chl}} = 1;
            lookup( chl => $data->{chl}, msg => config("gagged_factoid") );
        }

        return 0;
    }

    # stop all processing if we're gagged (except an intentional fidget reply).
    if ( $gagged{$data->{chl}} ) {
        return 0 if delete $allow_fidget{$data->{chl}};
        return -1;
    }

    return 0;
}

sub shush {
    my $bag = shift;

    BucketBase::do( $bag->{chl} => "is now gagged." );
    talking( $bag->{chl}, 0 );
    Report( "$bag->{who} gagged in $bag->{chl}" );
    $gagged{$bag->{chl}} = 1;
}

sub free {
    my $bag = shift;

    $gagged{$bag->{chl}} = 0;
    delete $allow_fidget{$bag->{chl}};
    BucketBase::do( $bag->{chl} => "is FREE!" );
    talking( $bag->{chl}, -1 );
    Report( "$bag->{who} removed gag in $bag->{chl}" );
}
