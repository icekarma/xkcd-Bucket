package Bucket::RSS;

use strict;
use warnings;
use HTML::Entities ();
use Exporter qw(import);

our @EXPORT_OK = qw(parse_rss);

sub parse_rss {
    my ( $rss, $url, $re, $tag ) = @_;
    return () unless defined $rss and length $rss;
    $url = '' unless defined $url;

    my @items;
    if ( eval { require XML::LibXML; 1 } ) {
        my $parser = XML::LibXML->new(
            no_network      => 1,
            expand_entities => 0,
            load_ext_dtd    => 0,
        );
        my $doc = $parser->load_xml( string => $rss );
        foreach my $node ( $doc->findnodes('//channel/item') ) {
            my ($desc_node) = $node->findnodes('./description');
            next unless $desc_node;
            my $desc = $desc_node->textContent;
            my $link;
            if ( defined $tag and length $tag ) {
                my ($tag_node) =
                  grep { $_->nodeName eq $tag } $node->childNodes;
                $link = $tag_node ? $tag_node->textContent : undef;
            }
            push @items, { description => $desc, link => $link };
        }
    } else {
        require XML::Simple;
        my $xml = XML::Simple::XMLin( $rss, ForceArray => ['item'] );
        if (    $xml
            and ref $xml->{channel} eq 'HASH'
            and ref $xml->{channel}{item} eq 'ARRAY' )
        {
            foreach my $item ( @{$xml->{channel}{item}} ) {
                next unless ref $item eq 'HASH' and defined $item->{description};
                my $desc = ref $item->{description} ? '' : $item->{description};
                my $link =
                  ( defined $tag
                      and defined $item->{$tag}
                      and not ref $item->{$tag} )
                  ? $item->{$tag}
                  : undef;
                push @items, { description => $desc, link => $link };
            }
        }
    }

    return () unless @items;

    for ( 1 .. 5 ) {
        my $story = $items[ rand @items ];
        my $desc  = HTML::Entities::decode_entities( $story->{description} );
        $desc =~ s/$re//isg if $re;
        next if $url =~ /twitter/ and $desc =~ /^@/;
        next if length $desc > 400;
        next if $desc =~ /\[\.\.\.\]/;

        return ( $desc, $story->{link} );
    }

    return ();
}

1;
