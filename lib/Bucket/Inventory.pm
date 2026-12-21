package Bucket::Inventory;

use strict;
use warnings;
use Exporter qw(import);
use Bucket::Util qw(make_list);

our @EXPORT_OK = qw(inventory_list get_item put_item);

sub inventory_list {
    my ($inv) = @_;
    return "nothing" unless ref $inv eq 'ARRAY' and @$inv;
    return make_list(@$inv);
}

sub get_item {
    my ( $inv, $give, $log_cb ) = @_;
    return undef unless ref $inv eq 'ARRAY' and @$inv;

    my $idx = int( rand(@$inv) );
    if ($give) {
        $log_cb->("Dropping $inv->[$idx]") if ref $log_cb eq 'CODE';
        return splice( @$inv, $idx, 1 );
    }
    return $inv->[$idx];
}

# put_item is called either when someone hands Bucket a new item ($crafted = 0)
# or when a new item is crafted ($crafted = 1). Handed items respect
# $max_size, dropping up to $drop_rate items when full. Crafted items may push
# the inventory up to 2 * $max_size before dropping.
# Return values:
#  -1        - duplicate item
#   1        - item accepted
#  (2, @drop) - items dropped; handed items were also accepted.
sub put_item {
    my ( $inv, $item, $crafted, $max_size, $drop_rate, $log_cb ) = @_;

    my $dup = 0;
    foreach my $inv_item (@$inv) {
        if ( lc $inv_item eq lc $item ) {
            $dup = 1;
            last;
        }
    }

    return -1 if $dup;

    if (   ( $crafted and @$inv >= 2 * $max_size )
        or ( not $crafted and @$inv >= $max_size ) )
    {
        my $remaining = $drop_rate;
        my @drop;
        while ( @$inv >= $max_size and $remaining-- > 0 ) {
            push @drop, get_item( $inv, 1, $log_cb );
        }

        unless ($crafted) {
            push @$inv, $item;
        }

        return ( 2, @drop );
    }

    push @$inv, $item;
    return 1;
}

1;
