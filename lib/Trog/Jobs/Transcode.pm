package Trog::Jobs::Transcode;

# ABSTRACT: The transcode of an uploaded video, in the worker of the queue

use 5.040;
use re '/aasx';
use warnings FATAL => 'all';

use Trog::Config();
use Trog::Jobs();
use Trog::Jobs::Task();
use Trog::Utils();

=head1 DESCRIPTION

This is the task C<transcode>, and what it runs.  It runs in the worker of the
job queue, C<bin/tcms-jobs minion worker>, and never in a request: its process
is a child of that worker, in the unit of the worker, and not of the master of
tPSGI.  A request queues the task with C<enqueue_transcode> of L<Trog::Jobs>,
which also has the profiles of the outputs, and where they go.

All the paths here are relative to the root of the tCMS install, like the paths
of the rest of tCMS.

=cut

# Seconds that one ffmpeg may run.  AV1 encodes at about half of real time, so
# this is generous for a video of an hour, and it still ends a hung process.
our $ffmpeg_timeout = 21600;

=head1 FUNCTIONS

=head2 ffmpeg_command($in, $out, $profile) = LIST

The command line, as a list, that makes the file $out of the file $in.  A list
because no shell reads it.  C<-protocol_whitelist file> comes before C<-i>, so
that a playlist inside an upload can fetch no URL and read no other file.

=over 4

=item in - Str - the file to read

=item out - Str - the file to write

=item profile - Str - the name of a profile in C<%Trog::Jobs::profiles>, such as C<av1>

=back

Returns Array of Str, the program C<ffmpeg> and its arguments.

    my @cmd = Trog::Jobs::Transcode::ffmpeg_command( 'www/in.mov', 'www/out.part', 'av1' );

=cut

sub ffmpeg_command ( $in, $out, $profile ) {
    return ( 'ffmpeg', qw{-nostdin -hide_banner -loglevel error -n -protocol_whitelist file}, '-i', $in, @{ $Trog::Jobs::profiles{$profile}{args} }, '-f', 'mp4', $out );
}

=head2 transcode($href) = HASHREF

Make the files of outputs_for($href) from the original at $href.  The original
stays.

A file that is there is not made again, and one is never written over.  A
finished output takes its name by a hard link, which fails if the name is
taken.  So a file that tCMS served is never changed in place.

=over 4

=item href - Str - the C</assets/...> path of the original

=back

Returns HashRef[Str], the outputs by profile name, as outputs_for() of
L<Trog::Jobs> gives them.

Dies with the reason if $href is not an asset path, if the original is
missing, or if one output fails, and then leaves no partial file.

    my $outputs = Trog::Jobs::Transcode::transcode($href);

=cut

sub transcode ($href) {
    my $in      = Trog::Jobs::asset_path($href);
    my $outputs = Trog::Jobs::outputs_for($href);
    die "The original is missing: $href\n" unless -e $in;

    foreach my $profile ( sort keys %$outputs ) {
        my $final = Trog::Jobs::asset_path( $outputs->{$profile} );
        next if -e $final;

        my $part = "$final.part.$$";
        my $ok   = eval { Trog::Jobs::Task::run_tool( $ffmpeg_timeout, ffmpeg_command( $in, $part, $profile ) ); 1 };
        my $why  = $@;
        $ok &&= -s $part;
        $why ||= "ffmpeg made no $profile file\n";
        if ( $ok && !link( $part, $final ) && !-e $final ) {
            $ok  = 0;
            $why = "Could not keep $outputs->{$profile}: $!\n";
        }
        unlink $part;
        die "The $profile transcode failed: $why" unless $ok;
    }
    return $outputs;
}

=head2 update_posts($href, $outputs) = INTEGER

Point each post of the file of $href at the files of $outputs, and save it
as a new version.  The posts are those that posts_of() of
L<Trog::Jobs::Task> finds.

The outputs are names of files, so each post gets them percent-encoded, as
C</assets/a%20b.av1.mp4>, whatever its own C<href> holds.

=over 4

=item href - Str - the C</assets/...> path of the original, not encoded

=item outputs - HashRef[Str] - the outputs by profile name, as transcode() gives them

=back

Returns Int, how many posts it saved.

    my $saved = Trog::Jobs::Transcode::update_posts( $href, $outputs );

=cut

sub update_posts ( $href, $outputs ) {
    require Trog::Data;    # Not at load: the data models load this module.
    my $data = Trog::Data->new( Trog::Config::get() );

    my $saved = 0;
    foreach my $post ( Trog::Jobs::Task::posts_of( $data, $href ) ) {
        foreach my $profile ( keys %Trog::Jobs::profiles ) {
            $post->{ $Trog::Jobs::profiles{$profile}{field} } = Trog::Utils::path_href( $outputs->{$profile} );
        }
        $data->add($post);
        $saved++;
    }
    return $saved;
}

=head2 transcode_task($job, $href)

The task C<transcode>.  Makes the outputs of $href with transcode(), and
points the posts at them with update_posts().  When no post holds $href yet,
it retries the job in a minute, up to five times.  The result of the job has
C<outputs> and C<posts>, how many posts it saved.  When the transcode fails,
the job fails with the reason.

=over 4

=item job - Minion::Job - the job

=item href - Str - the C</assets/...> path of the video

=back

Returns Bool, what L<Minion::Job/fail>, L<Minion::Job/retry> or
L<Minion::Job/finish> returns.

Minion calls it as

    Trog::Jobs::Transcode::transcode_task( $job, $href );

=cut

# The post may not be written when the job starts, because the upload enqueues
# the job before add() stores the post.  So with no post to update, try again
# in a minute, a few times.  The files are made by then, so a try is cheap.
sub transcode_task ( $job, $href ) {
    my $outputs = eval { transcode($href) };
    if ( !$outputs ) {
        my $why = $@ || "The transcode failed for no reason\n";
        return $job->fail($why);
    }

    my $saved = update_posts( $href, $outputs );
    return $job->retry( { delay => 60 } ) if !$saved && $job->retries < 5;
    return $job->finish( { outputs => $outputs, posts => $saved } );
}

1;
