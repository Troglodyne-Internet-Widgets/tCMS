package Trog::Jobs::Task;

# ABSTRACT: What the tasks in the worker of the queue share: a program to run, and the posts of a file

use 5.040;
use re '/aasx';
use warnings FATAL => 'all';

use Config();
use File::Basename();
use File::Which();
use IPC::Run();
use URI::Escape();

=head1 DESCRIPTION

The tasks under C<Trog::Jobs::> run programs such as C<ffmpeg>, and save the
posts of the file that they worked on.  These are the subs for that.  Like the
tasks, they run in the worker of the job queue, and never in a request.

=head1 FUNCTIONS

=head2 run_tool($limit, @command) = STRING

Run the command and wait for it for at most $limit seconds.  Kills it at the
limit.  No shell reads the command.  Dies with the reason if it fails, and the
reason has the end of what the program said on its standard error.  The reason
gives the exit status, or the name of the signal that killed the program.

=over 4

=item limit - Int - the seconds that the program may run

=item @command - Str - the program and its arguments

=back

Returns Str, what the program wrote to its standard output.

Dies when the program is not installed, does not run, runs for too long, is
killed by a signal, or exits with a status that is not 0.

    my $out = Trog::Jobs::Task::run_tool( 3600, 'ffmpeg', @args );

=cut

sub run_tool ( $limit, @command ) {
    my $name = File::Basename::basename( $command[0] );
    die "$name is not installed\n" unless File::Which::which( $command[0] );

    my ( $in, $out, $err ) = ( '', '', '' );
    my $ok = eval { IPC::Run::run( \@command, \$in, \$out, \$err, IPC::Run::timeout($limit) ); 1 };
    my ( $why, $status ) = ( $@, $? );
    return $out if $ok && $status == 0;

    $err = substr( $err, -500 ) if length $err > 500;
    $err =~ s/\s+\z//;
    $why =
        index( $why, q{timeout} ) >= 0 ? "$name ran for more than $limit seconds and was stopped"
      : $why                           ? "$name did not run: $why"
      : $status & 127                  ? "$name was killed by signal " . signal_name( $status & 127 )
      :                                  sprintf( '%s exited with status %d', $name, $status >> 8 );
    die "$why\n$err\n";
}

=head2 signal_name($number) = STRING

The name of the signal $number on this system, such as C<SEGV>, or the number
itself if the system has no name for it.

=over 4

=item number - Int - the number of the signal

=back

Returns Str|Int, the name, or $number.

    my $name = Trog::Jobs::Task::signal_name(9);

=cut

sub signal_name ($number) {
    my @names = split ' ', $Config::Config{sig_name};
    return $names[$number] // $number;
}

=head2 posts_of($data, $href) = LIST

Each post whose C<href> names the file of $href, in every visibility.

$href is the name of the file, as C</assets/a b.mp4>, because a task reads the
file by it, so it is not decoded.  A post matches when its C<href> decoded is
that name, as C</assets/a%20b.mp4> is.  A post saved before uploads were
encoded holds the name as it is, and matches too.

=over 4

=item data - Trog::DataModule - the data model to ask

=item href - Str - the C</assets/...> path of the file, not encoded

=back

Returns Array of HashRef, the newest version of each post.

    my @posts = Trog::Jobs::Task::posts_of( $data, $href );

=cut

sub posts_of ( $data, $href ) {
    my @posts;
    foreach my $post ( $data->get( limit => 0, acls => ['admin'] ) ) {
        my $stored = $post->{href} // '';
        push( @posts, $post ) if $stored eq $href || URI::Escape::uri_unescape($stored) eq $href;
    }
    return @posts;
}

1;
