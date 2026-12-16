package Trog::Enrich::Transcript;

# ABSTRACT: Read the cues of the WebVTT captions of a transcript post

use 5.040;
use re '/aasx';
use warnings FATAL => 'all';

use HTML::Entities();

=head1 DESCRIPTION

A transcript post holds the captions of a video as WebVTT, in its field
C<vtt>.  A player reads that text as it is.  A page that shows the transcript
as text reads the cues that cues() gives.

=head1 FUNCTIONS

=head2 cues($vtt) = LIST

The cues of the WebVTT text C<$vtt>, in order.  A block with no timing line, such
as the C<WEBVTT> header or a C<NOTE>, is not a cue.  The markup of a cue, such
as C<< <v Speaker> >>, is removed, and its character references are decoded,
so that the text is plain.  A cue whose text is empty after that is left out.

=over 4

=item C<$vtt> - Str - the captions.  Undef is no captions.

=back

Returns Array of HashRef, one for each cue: C<seconds>, an Int, the start of
the cue, C<at>, a Str, the same as C<1:02> or C<1:02:03>, and C<text>, a Str.

    foreach my $cue ( Trog::Enrich::Transcript::cues( $post->{vtt} ) ) { ... }

=cut

sub cues ($vtt) {
    my @cues;
    foreach my $block ( split( m/\r?\n(?:[ \t]*\r?\n)+/, $vtt // '' ) ) {
        my @lines = split( m/\r?\n/, $block );

        # A cue may have an identifier on the line before its timing.
        shift(@lines) while @lines && index( $lines[0], '-->' ) < 0;
        next unless @lines;

        my ( $hours, $minutes, $seconds ) = shift(@lines) =~ m/\A\s* (?:(\d+):)? (\d{2}) : (\d{2}) [.,] \d{3} \s+ -->/ or next;
        my $text = join( ' ', @lines );
        $text =~ s/<[^>]*>//g;
        $text = HTML::Entities::decode_entities($text);
        $text =~ s/\s+/ /g;
        $text =~ s/\A[ ]|[ ]\z//g;
        next if $text eq '';

        $hours = ( $hours // 0 ) + 0;
        push(
            @cues,
            {
                seconds => $hours * 3600 + $minutes * 60 + $seconds,
                at      => $hours ? sprintf( '%d:%02d:%02d', $hours, $minutes, $seconds ) : sprintf( '%d:%02d', $minutes, $seconds ),
                text    => $text,
            }
        );
    }
    return @cues;
}

=head2 enrich($post, $query)

The cues of a transcript post, for its own page.  transcript.json names it as
the C<enrich> sub of the transcript type, so that
Trog::Routes::HTML::enrich_posts calls it.

=over 4

=item post - HashRef - the transcript post

=item query - HashRef - the query of the request.  It is not used.

=back

Returns a list of the extra keys of the post: C<cues>, an ArrayRef of what
cues() gives for its C<vtt>.

    my %extra = Trog::Enrich::Transcript::enrich( $post, $query );

=cut

sub enrich ( $post, $ ) {
    return ( cues => [ cues( $post->{vtt} ) ] );
}

1;
