#!/usr/bin/env perl
use 5.040;
use re '/aasx';
use warnings FATAL => 'all';

use Test::More;
use Cwd();
use File::Path();
use File::Temp();
use IPC::Run3();
use Path::Tiny();
use JSON::MaybeXS();

use FindBin::libs;

our $REPO   = Cwd::getcwd();
our $OLDCWD = $REPO;
our $ROOT   = File::Temp::tempdir( 'tcms-transcode-existing-XXXXXX', TMPDIR => 1, CLEANUP => 0 );

END {
    chdir($OLDCWD)                 if $OLDCWD;
    File::Path::remove_tree($ROOT) if $ROOT && -d $ROOT;
}

File::Path::make_path( "$ROOT/data", "$ROOT/www/assets/private" );
chdir($ROOT) or die $!;

require_ok('Trog::Jobs') or BAIL_OUT("Can't find SUT");

my $mp4 = pack( 'N a4 a4 N a8 x64', 24, 'ftyp', 'isom', 512, 'isomiso2' );
Path::Tiny::path('www/assets/one.mp4')->spew_raw($mp4);
Path::Tiny::path('www/assets/private/two.mp4')->spew_raw($mp4);
Path::Tiny::path('www/assets/done.mp4')->spew_raw($mp4);
Path::Tiny::path('www/assets/done.av1.mp4')->spew_raw('x');
Path::Tiny::path('www/assets/done.h264.mp4')->spew_raw('x');
Path::Tiny::path('www/assets/note.txt')->spew_raw("words\n");

my sub run (@args) {
    my $out;
    IPC::Run3::run3( [ $^X, "-I$REPO/lib", "$REPO/bin/tcms-transcode-existing", @args ], \undef, \$out, \$out );
    return $out;
}

my $before = { map { local ($_) = $_; $_->stringify => $_->slurp_raw } grep { local ($_) = $_; $_->is_file } Path::Tiny::path('www/assets')->children, Path::Tiny::path('www/assets/private')->children };

my $dry = run('--dry-run');
like( $dry, qr/Would\squeue\s\/assets\/one[.]mp4/, 'a dry run names a video that it would queue' );
is( scalar( @{ Trog::Jobs::list_jobs(10) } ), 0, '...and queues nothing' );

my $out = run();
like( $out, qr/2\svideo\(s\)\squeued/, 'it queues the two videos that have no transcodes' );
my @jobs = @{ Trog::Jobs::list_jobs(10) };
is_deeply( [ sort map { $_->{args}[0] } @jobs ], [ '/assets/one.mp4', '/assets/private/two.mp4' ], 'one job for each, for the right files' );
is_deeply( [ map { $_->{task} } @jobs ],         [ ('transcode') x 2 ],                            '...of the transcode task' );

my $after = { map { local ($_) = $_; $_->stringify => $_->slurp_raw } grep { local ($_) = $_; $_->is_file } Path::Tiny::path('www/assets')->children, Path::Tiny::path('www/assets/private')->children };
is_deeply( $after, $before, 'no file was added, changed or removed' );

subtest 'transcribe' => sub {
    like( run('--transcribe'), qr/(?-x:cannot transcribe)/, 'an install with no helper says so, and queues nothing' );
    is( scalar( @{ Trog::Jobs::list_jobs(10) } ), 2, '...so the queue holds only the transcodes' );

    # The helper, and a flat file datastore whose posts hold two of the videos.
    File::Path::make_path(qw{data/whisper/bin data/files config schema share});
    symlink( $^X, 'data/whisper/bin/python' ) or die $!;
    Path::Tiny::path('share/transcribe.py')->spew_utf8('');
    Path::Tiny::path('share/default.cfg')->spew_utf8("[general]\n    data_model=FlatFile\n");
    Path::Tiny::path('config/main.cfg')->spew_utf8("[general]\ndata_model=FlatFile\n");
    foreach my $schema (qw{flatfile.schema auth.schema auth.schema.v1.update.sql log.schema}) {
        Path::Tiny::path("$REPO/schema/$schema")->copy("schema/$schema");
    }
    my %post = ( form => 'file.tx', visibility => 'public', tags => ['public'], created => 1, version => 0, user => 'nobody' );
    my %one  = ( %post, id => 'p-one', title => 'One', href => '/assets/one.mp4' );
    my %two  = ( %post, id => 'p-two', title => 'Two', href => '/assets/private/two.mp4', transcript => 'kept' );
    Path::Tiny::path('data/files/p-one')->spew_utf8( JSON::MaybeXS::encode_json( [ \%one ] ) );
    Path::Tiny::path('data/files/p-two')->spew_utf8( JSON::MaybeXS::encode_json( [ \%two ] ) );

    my $plan = run( '--transcribe', '--dry-run' );
    like( $plan, qr{(?-x:Would queue the transcription of /assets/one.mp4)}, 'a video whose post has no transcript would get one' ) or diag($plan);
    unlike( $plan, qr{two[.]mp4},  '...and not a video whose post has one' );
    unlike( $plan, qr{done[.]mp4}, '...nor a video that no post holds' );

    my $said = run('--transcribe');
    like( $said, qr/(?-x:1 video\(s\) queued)/, 'it queues the one' ) or diag($said);
    my @transcribe = grep { $_->{task} eq 'transcribe' } @{ Trog::Jobs::list_jobs(10) };
    is_deeply( [ map { $_->{args}[0] } @transcribe ], ['/assets/one.mp4'], '...as a transcription of that video' );
};

done_testing();
