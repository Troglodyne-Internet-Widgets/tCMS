#!/usr/bin/env perl
use 5.040;
use re '/aasx';
use warnings FATAL => 'all';

use Test::More;
use Test::MockModule qw{strict};
use Test::Fatal      qw{exception};
use Cwd();
use File::Path();
use File::Temp();
use Path::Tiny();
use JSON::MaybeXS();

use FindBin::libs;

# Every path in tCMS is relative to the root of an install, so the tests stand in
# a root of their own, before the code under test is loaded.
our $ROOT   = File::Temp::tempdir( 'tcms-jobs-transcribe-XXXXXX', TMPDIR => 1, CLEANUP => 0 );
our $OLDCWD = Cwd::getcwd();

END {
    chdir($OLDCWD)                 if $OLDCWD;
    File::Path::remove_tree($ROOT) if $ROOT && -d $ROOT;
}

File::Path::make_path( "$ROOT/data", "$ROOT/share", "$ROOT/www/assets/private" );
chdir($ROOT) or die $!;

require_ok('Trog::Jobs::Transcribe') or BAIL_OUT("Can't find SUT");

my sub asset ($name) {
    Path::Tiny::path("www/assets/$name")->spew_raw('not really a video');
    return "/assets/$name";
}

# A configuration of the values given, as Config::Simple gives them: a value
# with a comma in it comes back as a list.
our %settings;
my $config = Test::MockModule->new('Trog::Config');
$config->redefine( get => sub { return bless( {}, 'FakeConfig' ) } );
{
    no warnings 'once';
    *FakeConfig::param = sub ( $, $key ) { my $v = $settings{$key}; return ref $v ? @$v : $v };
}

my $vtt = "WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nHello.\n";

subtest 'installed' => sub {
    ok( !Trog::Jobs::Transcribe::installed(), 'with no python in data/whisper, this install cannot transcribe' );
    is( Trog::Jobs::enqueue_transcribe('/assets/v.mp4'), undef, '...so nothing is queued' );

    no warnings 'once';
    local $Trog::Jobs::Transcribe::python = $^X;
    Path::Tiny::path('share/transcribe.py')->spew_utf8('');
    ok( Trog::Jobs::Transcribe::installed(), 'with the python and the helper, it can' );
    unlink('share/transcribe.py');
};

subtest 'setting' => sub {
    %settings = ( 'transcribe.prompt' => [qw{Troglodyne Dist::Zilla CPAN}], 'transcribe.model' => 'small', 'transcribe.language' => undef );
    is( Trog::Jobs::Transcribe::setting('prompt'),   'Troglodyne, Dist::Zilla, CPAN', 'a value that Config::Simple split at its commas is joined again' );
    is( Trog::Jobs::Transcribe::setting('model'),    'small',                         'a plain value is itself' );
    is( Trog::Jobs::Transcribe::setting('language'), '',                              'and no value is the empty string' );
};

subtest 'command' => sub {
    %settings = ( 'transcribe.model' => '', 'transcribe.language' => '', 'transcribe.prompt' => '' );
    is_deeply(
        [ Trog::Jobs::Transcribe::command('/assets/a b.mp4') ],
        [ qw{data/whisper/bin/python share/transcribe.py --model large-v3-turbo --models data/models}, 'www/assets/a b.mp4' ],
        'with nothing configured, the default model detects the language, with no prompt'
    );

    %settings = ( 'transcribe.model' => 'small', 'transcribe.language' => 'de', 'transcribe.prompt' => [qw{Trog CPAN}] );
    is_deeply(
        [ Trog::Jobs::Transcribe::command('/assets/v.mp4') ],
        [ qw{data/whisper/bin/python share/transcribe.py --model small --models data/models --language de --prompt}, 'Trog, CPAN', 'www/assets/v.mp4' ],
        'the model, the language and the prompt of the configuration, each one argument'
    );
    like( exception { Trog::Jobs::Transcribe::command('/assets/../config/main.cfg') }, qr/(?-x:Not an asset path)/, 'a path outside the assets is refused' );
};

subtest 'transcribe' => sub {
    my $href = asset('t.mp4');
    my $out;
    my @ran;
    my $tool = Test::MockModule->new('Trog::Jobs::Task');
    $tool->redefine( run_tool => sub ( $limit, @cmd ) { push( @ran, [ $limit, @cmd ] ); return $out } );

    $out = JSON::MaybeXS::encode_json( { language => 'en', vtt => $vtt } );
    is_deeply( Trog::Jobs::Transcribe::transcribe($href), { language => 'en', vtt => $vtt }, 'it gives the language and the captions that the helper printed' );
    is( $ran[0][0],  21600,              '...and the helper runs with the limit' );
    is( $ran[0][-1], 'www/assets/t.mp4', '...on the file of the video' );

    $out = 'Traceback (most recent call last):';
    like( exception { Trog::Jobs::Transcribe::transcribe($href) }, qr/(?-x:printed no captions)/, 'output that is not the JSON of the helper fails' );
    $out = JSON::MaybeXS::encode_json( { language => 'en' } );
    like( exception { Trog::Jobs::Transcribe::transcribe($href) }, qr/(?-x:printed no captions)/, '...and so does JSON with no captions' );

    @ran = ();
    like( exception { Trog::Jobs::Transcribe::transcribe('/assets/missing.mp4') }, qr/(?-x:video is missing)/, 'a missing video fails' );
    is( scalar(@ran), 0, '...without running the helper' );
};

# The posts of the data model, and what was added to it, by the order added.
our ( @stored, @added );
{
    no warnings 'once';
    *FakeData::get = sub {
        return map {
            { %$_ }
        } @stored;
    };
    *FakeData::add = sub ( $, $post ) { $post->{id} //= 'new-' . scalar(@added); push( @added, {%$post} ); return 0 };
}
my $data = Test::MockModule->new('Trog::Data');
$data->redefine( new => sub { return bless( {}, 'FakeData' ) } );

subtest 'save_transcript' => sub {
    @stored = (
        { id => 'v-1', form => 'file.tx', title => 'Talk',   href => '/assets/v.mp4',     visibility => 'private', acls => ['club'], user => 'ann' },
        { id => 'v-2', form => 'file.tx', title => 'Edited', href => '/assets/v.mp4',     visibility => 'public',  transcript => 'kept' },
        { id => 'v-3', form => 'file.tx', title => 'Other',  href => '/assets/other.mp4', visibility => 'public' },
    );
    @added = ();

    is_deeply( [ Trog::Jobs::Transcribe::save_transcript( '/assets/v.mp4', { language => 'en', vtt => $vtt } ) ], [ 1, 2 ], 'one of the two posts of the file gets a transcript' );
    is( scalar(@added), 2, '...which is one new post, and a new version of the video' );

    my ( $transcript, $video ) = @added;
    is( $transcript->{form},       'transcript.tx',    'the new post is a transcript' );
    is( $transcript->{title},      'Transcript: Talk', '...named for its video' );
    is( $transcript->{vtt},        $vtt,               '...with the captions' );
    is( $transcript->{language},   'en',               '...and their language' );
    is( $transcript->{visibility}, 'private',          '...and it has the visibility of the video' );
    is_deeply( $transcript->{acls}, ['club'], '...and its acls, so the readers of the video can read the captions' );
    is( $transcript->{user},  'ann',             '...and the same author' );
    is( $video->{id},         'v-1',             'the video is saved again' );
    is( $video->{transcript}, $transcript->{id}, '...naming its transcript' );

    @stored = ();
    is_deeply( [ Trog::Jobs::Transcribe::save_transcript( '/assets/v.mp4', { language => 'en', vtt => $vtt } ) ], [ 0, 0 ], 'with no post of the file, nothing is saved' );
};

subtest 'the task records the outcome in the job' => sub {
    my $href = asset('task.mp4');

    # A job may run in a child of this process, so the runs are counted in a file.
    my $runs = Path::Tiny::path('data/runs');
    my $tool = Test::MockModule->new('Trog::Jobs::Task');
    $tool->redefine( run_tool => sub ( $limit, @cmd ) { $runs->append('x'); return JSON::MaybeXS::encode_json( { language => 'en', vtt => $vtt } ) } );
    my $queue = Test::MockModule->new('Trog::Jobs::Transcribe');
    $queue->redefine( installed => sub { return 1 } );

    my $minion = Trog::Jobs::register_tasks( Trog::Jobs::minion() );

    # The upload queues the job before it stores the post.
    @stored = ();
    @added  = ();
    my $id = Trog::Jobs::enqueue_transcribe($href);
    $minion->perform_jobs;
    my $job = $minion->job($id);
    is( $job->info->{state},   'inactive', 'with no post to save yet, the job waits to run again' );
    is( $job->info->{retries}, 1,          '...and counts the try' );
    is( $runs->slurp,          'x',        '...having transcribed once' );

    @stored = ( { id => 'v-9', form => 'file.tx', title => 'Late', href => $href, visibility => 'public' } );
    $job->retry( { delay => 0 } );
    $minion->perform_jobs;
    is( $minion->job($id)->info->{state},            'finished', 'when the post is there, it finishes' );
    is( $minion->job($id)->info->{result}{posts},    1,          '...and says how many posts it gave a transcript' );
    is( $minion->job($id)->info->{result}{language}, 'en',       '...and the language' );
    is( $runs->slurp,                                'x',        '...and it did not transcribe again' );

    $tool->redefine( run_tool => sub ( $limit, @cmd ) { die "python exited with status 1\nno model\n" } );
    my $bad = Trog::Jobs::enqueue_transcribe($href);
    $minion->perform_jobs;
    my $failed = $minion->job($bad)->info;
    is( $failed->{state}, 'failed', 'a job that could not transcribe fails' );
    like( $failed->{result}, qr/(?-x:no model)/, '...and its result is the reason' );
};

done_testing();
