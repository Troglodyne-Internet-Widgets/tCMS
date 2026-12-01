#!/usr/bin/env perl
use 5.040;
use re '/aasx';
use warnings FATAL => 'all';

use Test::More;
use Test::Fatal qw{exception};

use FindBin::libs;

require_ok('Trog::DataModule') or BAIL_OUT("Can't find SUT");

subtest 'filter, with a search' => sub {
    my %stored = ( version => 0, created => 1, tags => ['public'] );
    my @posts  = (
        { %stored, id => 'titled',   title => 'A Spec Title', data => 'body' },
        { %stored, id => 'untitled', data  => 'a spec body' },
        { %stored, id => 'slides',   title => 'Deck',  data => [ 'first slide', 'a spec slide' ] },
        { %stored, id => 'other',    title => 'Other', data => 'nothing here' },
    );
    my $search = sub ($like) {
        my @found;
        my $err = exception { @found = Trog::DataModule::filter( undef, { like => $like, acls => ['admin'] }, @posts ) };
        return ( $err, [ map { $_->{id} } @found ] );
    };

    my ( $err, $found ) = $search->('spec');
    is( $err, undef, 'a post with no title does not stop the search' );
    is_deeply( $found, [qw{titled untitled slides}], 'which finds a title, a body, and a slide of a body that is a list' );

    ( $err, $found ) = $search->('ARRAY');
    is_deeply( $found, [], 'and never the address of that list' );
};

subtest 'process, and the content types of what a post points at' => sub {
    my $link = Trog::DataModule::process(
        {
            id         => 'link',
            visibility => 'public',
            href       => 'https://test.test/spec',
            video_href => 'https://test.test/clip.mp4',
            audio_href => '//test.test/listen?id=1',
        }
    );
    is( $link->{content_type},       'text/html', 'a link to a page of another host is a page, as no file here is read for it' );
    is( $link->{video_content_type}, 'video/mp4', 'a URL of another host gets the type of its extension' );
    is( $link->{audio_content_type}, undef,       'and a URL with no scheme but a host, and no extension, gets none' );

    my $page = Trog::DataModule::process( { id => 'page', visibility => 'public', href => '/series', video_href => '/bogus/watch?v=a.mp4' } );
    is( $page->{content_type},       'text/html', 'a page of this site is a page, and no file is read for it' );
    is( $page->{video_content_type}, undef,       'and the query of a URL is not its extension' );

    my $local = Trog::DataModule::process( { id => 'gone', visibility => 'public', href => '/assets/bogus-gone.mp4' } );
    is( $local->{content_type}, 'video/mp4', 'a local file of a known extension needs no read' );

    my $gone = exception { Trog::DataModule::process( { id => 'gone', visibility => 'public', href => '/assets/bogus%20gone.qqqzz' } ) };
    like( $gone, qr{(?-x:Cannot read www//assets/bogus gone[.]qqqzz)}, 'a local file that is not there, of an extension nobody knows, stops the save, and names the decoded file' );
    like( $gone, qr/(?-x:No such file or directory)/,                  '...and the reason' );
};

done_testing();
