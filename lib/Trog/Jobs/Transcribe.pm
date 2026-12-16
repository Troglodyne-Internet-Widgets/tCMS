package Trog::Jobs::Transcribe;

# ABSTRACT: The transcription of an uploaded video into captions, in the worker of the queue

use 5.040;
use re '/aasx';
use warnings FATAL => 'all';

use JSON::MaybeXS();

use Trog::Config();
use Trog::Jobs();
use Trog::Jobs::Task();

=head1 DESCRIPTION

This is the task C<transcribe>, and what it runs.  Like the transcode, it runs
in the worker of the job queue, and never in a request.  A request queues it
with C<enqueue_transcribe> of L<Trog::Jobs>.

It runs F<share/transcribe.py> with the python of the virtual environment in
F<data/whisper>, which C<make -f Installer.mk prereq-whisper> makes.  The
helper runs the Whisper model that C<transcribe.model> of the configuration
names, and prints the captions as WebVTT.  The task saves them as a new
transcript post, and the video post names it in its field C<transcript>.

All the paths here are relative to the root of the tCMS install.

=cut

# Seconds that one transcription may run.  On a CPU, the turbo model takes
# about as long as the video plays, so this ends only a hung process.
our $timeout = 21600;

our $python = 'data/whisper/bin/python';
our $helper = 'share/transcribe.py';
our $models = 'data/models';

=head1 FUNCTIONS

=head2 installed() = BOOLEAN

Whether this install can transcribe: the python of F<data/whisper> and the
helper are there.

Returns Bool.

    return unless Trog::Jobs::Transcribe::installed();

=cut

sub installed {
    return -x $python && -f $helper;    ## no critic (ProhibitFiletest_rwxRWX, ProhibitFiletest_f) -- the worker runs the one and reads the other, so they must be a program and a file
}

=head2 setting($name) = STRING

The value of C<transcribe.$name> in the configuration, as one string.
Config::Simple splits a value at each comma, so a prompt with commas in it
comes back as a list, which this joins again.

=over 4

=item name - Str - C<model>, C<language> or C<prompt>

=back

Returns Str, the value, or the empty string when there is none.

    my $model = Trog::Jobs::Transcribe::setting('model');

=cut

sub setting ($name) {
    my @values = Trog::Config::get()->param("transcribe.$name");
    return join( ', ', grep { ( $_ // '' ) ne '' } map { ref eq 'ARRAY' ? @$_ : $_ } @values );
}

=head2 command($href) = LIST

The command line, as a list, that transcribes the video at $href with the
model, the language and the prompt of the configuration.  A list because no
shell reads it.

=over 4

=item href - Str - the C</assets/...> path of the video, not encoded

=back

Returns Array of Str, the python and its arguments.

Dies if $href is not an asset path, as asset_path() of L<Trog::Jobs> does.

    my @cmd = Trog::Jobs::Transcribe::command($href);

=cut

sub command ($href) {
    my $in       = Trog::Jobs::asset_path($href);
    my $model    = setting('model') || 'large-v3-turbo';
    my $language = setting('language');
    my $prompt   = setting('prompt');
    return ( $python, $helper, '--model', $model, '--models', $models, ( $language ? ( '--language', $language ) : () ), ( $prompt ? ( '--prompt', $prompt ) : () ), $in );
}

=head2 transcribe($href) = HASHREF

Run the helper on the video at $href.

=over 4

=item href - Str - the C</assets/...> path of the video, not encoded

=back

Returns HashRef, with C<language>, the code of the language of the speech, and
C<vtt>, the captions.

Dies with the reason if $href is not an asset path, if the video is missing,
if the helper fails, or if what it printed is not the JSON that it prints.

    my $result = Trog::Jobs::Transcribe::transcribe($href);

=cut

sub transcribe ($href) {
    my @command = command($href);
    die "The video is missing: $href\n" unless -e $command[-1];

    my $out    = Trog::Jobs::Task::run_tool( $timeout, @command );
    my $result = eval { JSON::MaybeXS::decode_json($out) };
    die "The transcription printed no captions\n" if ref $result ne 'HASH' || !defined $result->{vtt} || ref $result->{vtt};
    $result->{language} //= '';
    return $result;
}

=head2 save_transcript($href, $result) = LIST

Save the captions of $result as a new transcript post for each post of the
file of $href that has no transcript yet, and name it in that post.  The
posts are those that posts_of() of L<Trog::Jobs::Task> finds.  A post that has
a transcript keeps it, so that a transcript that a person edited is never
replaced.

A new transcript post gets the visibility and the acls of its video, so that
the readers of the video are the readers of its captions.  A later change to
the visibility of the video does not change it.

=over 4

=item href - Str - the C</assets/...> path of the video, not encoded

=item result - HashRef - what transcribe() gives

=back

Returns a list of two Int: how many video posts got a transcript, and how many
posts of the file there are.

    my ( $saved, $found ) = Trog::Jobs::Transcribe::save_transcript( $href, $result );

=cut

sub save_transcript ( $href, $result ) {
    require Trog::Data;    # Not at load: the data models load this module.
    my $data = Trog::Data->new( Trog::Config::get() );

    my @videos = Trog::Jobs::Task::posts_of( $data, $href );
    my $saved  = 0;
    foreach my $video (@videos) {
        next if $video->{transcript};

        my $transcript = {
            form       => 'transcript.tx',
            title      => "Transcript: " . ( $video->{title} // $href ),
            vtt        => $result->{vtt},
            language   => $result->{language},
            visibility => $video->{visibility},
            acls       => [ @{ $video->{acls} // [] } ],
            tags       => [],
            ( defined $video->{user} ? ( user => $video->{user} ) : () ),
        };
        $data->add($transcript);

        $video->{transcript} = $transcript->{id};
        $data->add($video);
        $saved++;
    }
    return ( $saved, scalar(@videos) );
}

=head2 transcribe_task($job, $href)

The task C<transcribe>.  Makes the captions of $href with transcribe(), and
saves them with save_transcript().  When no post holds $href yet, it retries
the job in a minute, up to five times, as the transcode does.  The captions
wait in the notes of the job, so that a retry does not transcribe again.  The result of
the job has C<language> and C<posts>, how many video posts got a transcript.
When the transcription fails, the job fails with the reason.

=over 4

=item job - Minion::Job - the job

=item href - Str - the C</assets/...> path of the video

=back

Returns Bool, what L<Minion::Job/fail>, L<Minion::Job/retry> or
L<Minion::Job/finish> returns.

Minion calls it as

    Trog::Jobs::Transcribe::transcribe_task( $job, $href );

=cut

sub transcribe_task ( $job, $href ) {
    my $result = $job->info->{notes}{captions} // eval { transcribe($href) };
    return $job->fail( $@ || "The transcription failed for no reason\n" ) unless $result;

    my ( $saved, $found ) = save_transcript( $href, $result );
    if ( !$found && $job->retries < 5 ) {
        $job->note( captions => $result );
        return $job->retry( { delay => 60 } );
    }
    return $job->finish( { language => $result->{language}, posts => $saved } );
}

1;
