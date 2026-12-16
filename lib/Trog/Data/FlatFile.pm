package Trog::Data::FlatFile;

# ABSTRACT: A data model that stores each post as a JSON file, with an SQLite index of its tags

use 5.040;
use re '/aasx';
use warnings FATAL => 'all';

use Carp           qw{confess};
use Fcntl          qw{LOCK_EX};
use File::Basename ();
use File::Path     ();
use Path::Tiny     ();
use JSON::MaybeXS;
use File::Slurper;
use File::Slurper::Temp();
use Capture::Tiny qw{capture_merged};

use Trog::Log qw{:all};
use Trog::SQLite::TagIndex;

use parent qw{Trog::DataModule};

=head1 Trog::Data::FlatFile

This data model has multiple drawbacks, but is "good enough" for most low-content and few editor applications.
Each post is a file in data/files, named after its id, which holds every version of the post as a JSON array.

=cut

our $datastore = 'data/files';

=head1 METHODS

=head2 lang()

Returns Str, C<Perl Regex in Quotemeta>, the name of the query language.

    my $language = $data->lang();

=cut

sub lang { return 'Perl Regex in Quotemeta' }

=head2 help()

Returns Str, the URL of the documentation of C<quotemeta>.

    my $help = $data->help();

=cut

sub help { return 'https://perldoc.perl.org/functions/quotemeta.html' }

our $parser = JSON::MaybeXS->new( utf8 => 1 );

# Initialize the list of posts by tag for all known tags.
# This is because the list won't ever change between HUPs
our @tags = Trog::SQLite::TagIndex::tags();
our %posts_by_tag;

my sub _index {
    confess "Can't find datastore in $datastore !" unless -d $datastore;
    my @index  = map { "$_" } grep { -f } Path::Tiny::path($datastore)->children;    ## no critic (ProhibitFiletest_f) -- listing names, nothing is opened
    my @sorted = reverse sort @index;
    return @sorted;
}

=head2 read($query)

The posts of the files in data/files, filtered by filter() file by file.  With
C<id>, only the file of that post.  Otherwise the files of the posts that have
one of the C<tags> of $query, from the tag index, or every file when the index
has none.  It stops reading files once it has the posts of C<limit> times
C<page>, and reads every file when C<limit> is 0.  With C<raw>, it returns
every version of each post, and does not filter.  It sets the C<limit> of
$query to 25 when that is undef, and drops the tags that no post has.

It skips a file that it cannot read or decode, with a warning.

=over 4

=item query - HashRef - the request of get().  The default is an empty request.

=back

Returns ArrayRef[HashRef], the posts.

Dies when data/files is not a directory.

    my $posts = $data->read( { id => $id, raw => 1 } );

=cut

sub read ( $self, $query = {} ) {
    $query->{limit} //= 25;

    #Optimize direct ID
    my @index;
    if ( $query->{id} ) {

        # Only when it's actually there.  A miss here is the ordinary answer to
        # "is there a post with this id", which is what add() asks before every
        # single insert to decide between version 0 and a bump -- naming the
        # file regardless meant every new post reported itself as a failed read.
        # The other branch gets its paths from _index(), which greps -f, so this
        # is the only way a path that isn't there can reach the loop below.
        my $path = "$datastore/$query->{id}";
        @index = ($path) if -f $path;    ## no critic (ProhibitFiletest_f) -- a missing post is a miss, not an error
    }
    elsif ( ref $query->{ids} eq 'ARRAY' ) {

        # The same, for each of several.  These ids come from the fields of posts
        # rather than from a route, so one that could name a path outside the
        # datastore names nothing.
        @index = grep { -f } map { "$datastore/$_" } grep { m{\A[^/\0]+\z} && !m/\A[.][.]?\z/ } @{ $query->{ids} };    ## no critic (ProhibitFiletest_f) -- a missing post is a miss, not an error
    }
    else {
        # Remove tags which we don't care about and sort to keep memoized memory usage down
        @{ $query->{tags} } = sort grep {
            my $t = $_;
            grep { $t eq $_ } @tags
        } @{ $query->{tags} };
        my $tagkey = join( '&', @{ $query->{tags} } );

        # Check against memoizer
        $posts_by_tag{$tagkey} //= [];
        @index = @{ $posts_by_tag{$tagkey} } if @{ $posts_by_tag{$tagkey} };

        if ( !@index && -f 'data/posts.db' ) {    ## no critic (ProhibitFiletest_f) -- use the tag index, else fall back to _index()
            @index = map { "$datastore/$_" } Trog::SQLite::TagIndex::posts_for_tags( @{ $query->{tags} } );
            $posts_by_tag{$tagkey} = \@index;
        }
        @index = _index() unless @index;
    }

    my @items;
    foreach my $item (@index) {

        # Checked with defined() rather than truthiness so that an empty file
        # falls through to the JSON parser, which will say what is actually
        # wrong with it rather than blaming the read.
        my $slurped = eval { File::Slurper::read_text($item) };
        if ( !defined $slurped ) {
            WARN("Could not read post '$item': $@");
            next;
        }
        my $parsed;
        capture_merged {
            $parsed = eval { $parser->decode($slurped) }
        };
        if ( !$parsed ) {

            # Try and read it in binary in case it was encoded incorrectly the first time
            $slurped = eval { File::Slurper::read_binary($item) };
            $parsed  = eval { $parser->decode($slurped) };
            if ( !$parsed ) {
                WARN("Could not decode post '$item': $@");
                next;
            }
        }

        #XXX this imposes an inefficiency in itself, get() will filter uselessly again here
        my @filtered = $query->{raw} ? @$parsed : $self->filter( $query, @$parsed );

        push( @items, @filtered ) if @filtered;
        next                      if $query->{limit} == 0;    # 0 = unlimited

        # Enough for the page that was asked for, not one page's worth.  get()
        # paginates *after* this, so stopping at limit meant it had nothing left
        # to slice for page two and every page but the first came back empty --
        # offset pagination simply did not work on this model.
        #
        # >= rather than ==, because a file holds every version of its post and
        # one of them can push @items past the mark in a single step, which the
        # equality test would then never match.
        my $needed = $query->{limit} * ( $query->{page} || 1 );
        last if scalar(@items) >= $needed;
    }

    return \@items;
}

=head2 routes()

The routes of the posts, from the tag index rather than from get().

Returns a HASH as a list: each route, and a HashRef of its id, route, method,
callback and secure.

    my %routes = $data->routes();

=cut

sub routes {
    return Trog::SQLite::TagIndex::routes();
}

=head2 aliases()

The aliases of the posts, from the tag index rather than from get().

Returns a HASH as a list: each alias, and the route of its post.

    my %aliases = $data->aliases();

=cut

sub aliases {
    return Trog::SQLite::TagIndex::aliases();
}

=head2 write($data)

Add each post as a new version to the end of the file of its id, and update
the tag index for it.  A lock beside the datastore keeps two writers from
losing a version, and the file is replaced by a rename, so a reader never sees
half of it.

=over 4

=item data - ArrayRef[HashRef] - the posts

=back

Returns 1.

Dies when a post has no id, or when it cannot open or lock the lock file.

    $data->write( \@posts );

=cut

sub write ( $self, $data ) {

    # The lock and the scratch file both live beside the datastore rather than
    # in it: _index() scans $datastore with readdir, and would otherwise hand
    # either of them to the JSON parser as though it were a post.
    my $spool = File::Basename::dirname($datastore);

    foreach my $post (@$data) {

        # Or the write lands on the datastore directory itself: "$datastore/"
        # is a directory, rename() onto it fails, and the error names File::
        # Slurper rather than the post that had no id.  add() will not produce
        # one, but nothing else guarantees a caller went through add().
        confess "Cannot write a post with no id" unless $post->{id};

        my $file = "$datastore/$post->{id}";

        File::Path::make_path($datastore);

        # Two separate races here, needing two separate answers.
        #
        # The lock is what stops a lost update.  Without it two workers saving
        # the same post both read the existing N revisions and each write back
        # N+1, so one save vanishes: at three workers by 25 saves, about 30 of
        # 75 revisions survived.  With it, all 75.  It has to be taken on a
        # path that never gets renamed, hence a lockfile rather than the post.
        open( my $lock, '>>', "$spool/.write.lock" ) or confess "Could not open $spool/.write.lock: $!";    ## no critic (InputOutput::RequireBriefOpen) -- held until the write lands
        flock( $lock, LOCK_EX )                      or confess "Could not lock $spool/.write.lock: $!";

        my $slurped = eval { File::Slurper::read_binary($file) };
        my $update  = $slurped ? [ ( @{ $parser->decode($slurped) }, $post ) ] : [$post];

        # The rename is what stops a torn read.  Every reader here takes no
        # lock, so writing in place lets one catch a half-written file: a few
        # hundred unparseable reads per hundred thousand, against none once the
        # write lands by rename.  PERMS because File::Temp would otherwise
        # create a new post 0600, where a plain open honoured the umask.
        local $File::Slurper::Temp::FILE_TEMP_DIR   = $spool;
        local $File::Slurper::Temp::FILE_TEMP_PERMS = oct('666') & ~umask;
        File::Slurper::Temp::write_binary( $file, $parser->encode($update) );

        close($lock);    ## no critic (RequireCheckedSyscalls) -- a lock, with nothing buffered to lose

        # Indexed as get() returns it: the newest version, dated by the first.
        # Copies, because dedup_versions() rewrites the hash that it returns.
        my ($indexed) = Trog::DataModule::dedup_versions( undef, map { +{%$_} } @$update );
        Trog::SQLite::TagIndex::add_post( $indexed, $self );
    }
    return 1;
}

=head2 count()

Returns Int, the number of files in data/files, which is the number of posts.

Dies when data/files is not a directory.

    my $total = $data->count();

=cut

sub count {
    my @index = _index();
    return scalar(@index);
}

=head2 delete(@posts)

Remove the file of each post, with every version in it, and its rows in the
tag index.

=over 4

=item @posts - HashRef - the posts to delete.  Only the id of each counts.

=back

Returns 0.

Dies when it cannot remove the file of a post, such as when the post does not
exist.

    $data->delete( { id => $id } );

=cut

sub delete ( $, @posts ) {
    foreach my $update (@posts) {
        unlink "$datastore/$update->{id}" or confess;
        Trog::SQLite::TagIndex::remove_post($update);
    }

    return 0;
}

=head2 tags()

Returns a list of Str, every tag in the tag index.

    my @tags = $data->tags();

=cut

sub tags {
    return Trog::SQLite::TagIndex::tags();
}

1;
