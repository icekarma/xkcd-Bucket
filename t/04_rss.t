#!/usr/bin/perl
use strict;
use warnings;
use Test::More;

# Provide minimal shims if optional CPAN modules aren't installed in test env
BEGIN {
    unless ( eval { require HTML::Entities; 1 } ) {
        $INC{'HTML/Entities.pm'} = 't/mock';
        no strict 'refs';
        *{'HTML::Entities::decode_entities'} = sub {
            my ($s) = @_;
            $s =~ s/&amp;/&/g;
            $s =~ s/&lt;/</g;
            $s =~ s/&gt;/>/g;
            return $s;
        };
    }
    unless ( eval { require XML::LibXML; 1 } || eval { require XML::Simple; 1 } ) {
        $INC{'XML/Simple.pm'} = 't/mock';
        no strict 'refs';
        *{'XML::Simple::XMLin'} = sub {
            my ($rss) = @_;
            my @items;
            while ( $rss =~ m{<item>(.*?)</item>}gs ) {
                my $block = $1;
                my ($desc) = $block =~ m{<description>(.*?)</description>}s;
                my ($link) = $block =~ m{<feedburner:origLink>(.*?)</feedburner:origLink>}s;
                my ($std)  = $block =~ m{<link>(.*?)</link>}s;
                push @items, {
                    description           => $desc,
                    'feedburner:origLink' => $link,
                    link                  => $std,
                };
            }
            return { channel => { item => \@items } };
        };
    }
}

use Bucket::RSS qw(parse_rss);

my $rss = q{<?xml version="1.0"?>
<rss version="2.0" xmlns:feedburner="http://rssnamespace.org/feedburner/ext/1.0">
  <channel>
    <item>
      <description>Hello &amp; world! MLIA trailing</description>
      <feedburner:origLink>https://example.com/1</feedburner:origLink>
    </item>
  </channel>
</rss>};

my ( $story, $link ) = parse_rss( $rss, 'https://example.com/rss', qr/\s*MLIA.*/, 'feedburner:origLink' );
is( $story, 'Hello & world!',      'decodes entities and strips processing regex' );
is( $link,  'https://example.com/1', 'extracts namespaced attribution tag' );

# Twitter @-reply filtered
my $tw = q{<?xml version="1.0"?><rss version="2.0"><channel><item><description>@alice hi</description><link>https://x/1</link></item></channel></rss>};
is_deeply( [ parse_rss( $tw, 'https://twitter.com/feed', undef, 'link' ) ], [], 'filters twitter @-replies' );

# Truncated [...] filtered
my $trunc = q{<?xml version="1.0"?><rss version="2.0"><channel><item><description>Some text [...]</description><link>https://x/2</link></item></channel></rss>};
is_deeply( [ parse_rss( $trunc, 'https://example.com/feed', undef, 'link' ) ], [], 'filters [...] truncated items' );

# Over-400-char story filtered
my $long_text = 'a' x 405;
my $long = qq{<?xml version="1.0"?><rss version="2.0"><channel><item><description>$long_text</description><link>https://x/3</link></item></channel></rss>};
is_deeply( [ parse_rss( $long, 'https://example.com/feed', undef, 'link' ) ], [], 'filters stories > 400 chars' );

# Empty input
is_deeply( [ parse_rss( '', 'https://example.com/feed', undef, 'link' ) ], [], 'handles empty RSS safely' );

done_testing();
