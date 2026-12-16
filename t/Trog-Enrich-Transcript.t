#!/usr/bin/env perl
use 5.040;
use re '/aasx';
use warnings FATAL => 'all';

use Test::More;

use FindBin::libs;

require_ok('Trog::Enrich::Transcript') or BAIL_OUT("Can't find SUT");

subtest 'cues' => sub {
    my $vtt = join(
        "\n",
        'WEBVTT - the header can have text',
        '',
        'NOTE a note is not a cue',
        '',
        'intro',
        '00:00:01.000 --> 00:00:04.000 align:start',
        'The first cue',
        'goes on a second line.',
        '',
        '01:02:03.250 --> 01:02:05.000',
        '<v Ann>Tom &amp; Jerry &lt;3</v>',
        '',
        '00:00:09.000 --> 00:00:10.000',
        '<i></i>',
        '',
        '0:00:11.000 --> 00:00:12.000',
        'An hour of one digit.',
        '',
    );
    my @cues = Trog::Enrich::Transcript::cues($vtt);
    is_deeply(
        \@cues,
        [
            { seconds => 1,    at => '0:01',    text => 'The first cue goes on a second line.' },
            { seconds => 3723, at => '1:02:03', text => 'Tom & Jerry <3' },
            { seconds => 11,   at => '0:11',    text => 'An hour of one digit.' },
        ],
        'each cue, with its start, and its text plain, and no header, note, identifier or empty cue'
    ) or diag explain \@cues;

    is_deeply( [ Trog::Enrich::Transcript::cues("WEBVTT\r\n\r\n00:00:02.000 --> 00:00:03.000\r\nWindows\r\n") ], [ { seconds => 2, at => '0:02', text => 'Windows' } ], 'lines that end in CRLF' );
    is_deeply( [ Trog::Enrich::Transcript::cues("WEBVTT\n\n00:00:02 --> 00:00:03\nNo milliseconds\n") ],         [],                                                    'a timing with no milliseconds is not a cue' );
    is_deeply( [ Trog::Enrich::Transcript::cues(undef) ],                                                        [],                                                    'no captions are no cues' );
    is_deeply( [ Trog::Enrich::Transcript::cues('') ],                                                           [],                                                    'and so is empty text' );
};

subtest 'enrich' => sub {
    is_deeply( { Trog::Enrich::Transcript::enrich( { vtt => "WEBVTT\n\n00:00:02.000 --> 00:00:03.000\nHi\n" }, {} ) }, { cues => [ { seconds => 2, at => '0:02', text => 'Hi' } ] }, 'the post gets its cues' );
    is_deeply( { Trog::Enrich::Transcript::enrich( {},                                                         {} ) }, { cues => [] },                                               'a post with no captions gets none' );
};

done_testing();
