package Trog::Enrich::File;

# ABSTRACT: Give a video post the captions and the transcript of its transcript post

use 5.040;
use re '/aasx';
use warnings FATAL => 'all';

use Trog::Enrich::Transcript();

=head1 DESCRIPTION

A file post names its transcript post in its field C<transcript>, and file.json
resolves that to C<transcript_post>.  This gives the page of the video what it
needs from it: the URL of the captions for a C<< <track> >>, and the cues for
the transcript below the player.

=head1 FUNCTIONS

=head2 enrich($post, $query)

The captions and the transcript of a file post.  file.json names it as the
C<enrich> sub of the file type, so that Trog::Routes::HTML::enrich_posts calls
it after it resolves the relations.

The URL of the captions is C</video/$id/captions.vtt>, under C</secure> for a
reader who is logged in, as the page is.  It is relative to the host, so a
browser fetches it from the host that served the page.

=over 4

=item post - HashRef - the file post

=item query - HashRef - the query of the request.  It reads C<user>.

=back

Returns a list of the extra keys of the post: C<captions_href>, a Str,
C<transcript_cues>, an ArrayRef of what cues() of L<Trog::Enrich::Transcript>
gives, and C<transcript_language>, a Str, which can be empty.  Returns an empty
list when the post has no transcript post that the reader can see, or its
transcript has no captions.

    my %extra = Trog::Enrich::File::enrich( $post, $query );

=cut

sub enrich ( $post, $query ) {
    my $transcript = $post->{transcript_post};
    return () unless ref $transcript eq 'HASH' && defined $post->{id};

    my @cues = Trog::Enrich::Transcript::cues( $transcript->{vtt} );
    return () unless @cues;

    my $prefix = $query->{user} ? '/secure' : '';
    return (
        captions_href       => "$prefix/video/$post->{id}/captions.vtt",
        transcript_cues     => \@cues,
        transcript_language => $transcript->{language} // '',
    );
}

1;
