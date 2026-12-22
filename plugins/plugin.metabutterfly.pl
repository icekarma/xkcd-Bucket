# BUCKET PLUGIN
# (Real Programmers Don't Write Perl)

use strict;
use warnings;

use BucketBase qw/say talking/;

sub signals {
    return (qw/on_public/);
}

sub route {
    my ( $package, $sig, $data ) = @_;

    if (    talking( $data->{chl} ) == -1
        and $data->{msg} =~ /^real programmers/i )
    {
        say( $data->{chl} => "Real programmers cite http://xkcd.com/378/"
            . " and leave it at that." );
    }

    return 0;
}
