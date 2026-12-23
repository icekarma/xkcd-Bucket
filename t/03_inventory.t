#!/usr/bin/perl
use strict;
use warnings;
use Test::More;

use Bucket::Inventory qw(inventory_list get_item put_item);

my @inv;
is( inventory_list( \@inv ), "nothing", "empty inventory returns 'nothing'" );
is( get_item( \@inv, 0 ), undef, "get_item on empty returns undef" );

# Handed items up to max_size=3
my ( $rc, @dropped );
( $rc, @dropped ) = put_item( \@inv, "a banana", 0, 3, 2 );
is( $rc, 1, "first item accepted" );
( $rc, @dropped ) = put_item( \@inv, "A Banana", 0, 3, 2 );
is( $rc, -1, "case-insensitive duplicate rejected" );
put_item( \@inv, "a wrench", 0, 3, 2 );
put_item( \@inv, "a hat",    0, 3, 2 );
is( scalar(@inv), 3, "inventory at max_size=3" );
is( inventory_list( \@inv ), "a banana, a wrench, and a hat", "inventory_list formats 3 items" );

# Handed item when full drops item(s) and accepts new item
( $rc, @dropped ) = put_item( \@inv, "a sword", 0, 3, 2 );
is( $rc, 2, "full handed item returns rc=2" );
is( scalar(@dropped), 1, "drops 1 item to get below max_size=3" );
ok( ( grep { $_ eq "a sword" } @inv ), "handed item added after dropping" );
is( scalar(@inv), 3, "inventory size stays at max_size=3" );

# Crafted items may push up to 2 * max_size (=6) before dropping
for my $i ( 1 .. 3 ) {
    ( $rc, @dropped ) = put_item( \@inv, "crafted $i", 1, 3, 2 );
    is( $rc, 1, "crafted item $i accepted above max_size" );
}
is( scalar(@inv), 6, "inventory reached 2*max_size=6" );

# Crafted item at hard limit drops up to drop_rate=2 and does NOT add crafted item
( $rc, @dropped ) = put_item( \@inv, "crafted overflow", 1, 3, 2 );
is( $rc, 2, "crafted overflow returns rc=2" );
is( scalar(@dropped), 2, "crafted overflow drops drop_rate=2 items" );
ok( !( grep { $_ eq "crafted overflow" } @inv ), "crafted overflow item not added" );
is( scalar(@inv), 4, "inventory reduced from 6 to 4" );

# get_item peek vs give
my $peek = get_item( \@inv, 0 );
ok( defined $peek, "peek returns an item" );
is( scalar(@inv), 4, "peek does not remove item" );
my @logs;
my $given = get_item( \@inv, 1, sub { push @logs, $_[0] } );
ok( defined $given, "give returns an item" );
is( scalar(@inv), 3, "give removes item from inventory" );
like( $logs[0], qr/^Dropping /, "give invokes log callback" );

done_testing();
