#!/usr/bin/env perl
use 5.040;
use re '/aasx';
use warnings FATAL => 'all';

use Test::More;

use FindBin::libs;

require_ok('Trog::Enrich::File') or BAIL_OUT("Can't find SUT");

my $vtt = "WEBVTT\n\n00:00:02.000 --> 00:00:03.000\nHi\n";

subtest 'enrich' => sub {
    my %extra = Trog::Enrich::File::enrich( { id => 'v-1', transcript_post => { vtt => $vtt, language => 'de' } }, {} );
    is_deeply(
        \%extra,
        { captions_href => '/video/v-1/captions.vtt', transcript_cues => [ { seconds => 2, at => '0:02', text => 'Hi' } ], transcript_language => 'de' },
        'a video with a transcript gets its captions and its cues'
    );

    %extra = Trog::Enrich::File::enrich( { id => 'v-1', transcript_post => { vtt => $vtt } }, { user => 'ann' } );
    is( $extra{captions_href},       '/secure/video/v-1/captions.vtt', 'a reader who is logged in gets them under /secure' );
    is( $extra{transcript_language}, '',                               'and a transcript with no language says none' );

    is_deeply( [ Trog::Enrich::File::enrich( { id => 'v-1' },                                           {} ) ], [], 'a video with no transcript gets nothing' );
    is_deeply( [ Trog::Enrich::File::enrich( { id => 'v-1', transcript_post => undef },                 {} ) ], [], 'nor one whose transcript the reader cannot see' );
    is_deeply( [ Trog::Enrich::File::enrich( { id => 'v-1', transcript_post => { vtt => "WEBVTT\n" } }, {} ) ], [], 'nor one whose transcript has no cues' );
    is_deeply( [ Trog::Enrich::File::enrich( { transcript_post => { vtt => $vtt } },                    {} ) ], [], 'nor a post with no id, which has no URL' );
};

done_testing();
