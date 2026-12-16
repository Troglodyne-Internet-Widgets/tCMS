package Trog::Data::SQLite;

# ABSTRACT: A data model that stores each version of each post as a row of SQLite

use 5.040;
use re '/aasx';
use warnings FATAL => 'all';

use Carp qw{confess};
use JSON::MaybeXS;
use List::Util qw{any};

use Trog::Log qw{:all};
use Trog::SQLite;

use parent qw{Trog::DataModule};

=head1 Trog::Data::SQLite

The posts themselves in SQLite, rather than a flat file per post with SQLite
kept alongside as an index of it.

Each row is one version of one post: the post's JSON exactly as the flat file
model would have written it, in C<post_data>, and nothing else that isn't
C<GENERATED ALWAYS ... VIRTUAL> out of that blob.  The blob stays the single
source of truth, the projections cost no storage, and they cannot drift from
what they were drawn from.

What that buys is get(): the filtering Trog::DataModule::filter() does in Perl
over every post on disk happens here in one indexed query.  See where() for
the mapping, which is filter() clause for clause.

Adding a queryable field is one ALTER TABLE and one CREATE INDEX, with no
migration of the data, because the data itself never moves.  They go in the
next update file beside the schema, such as
schema/sqlite.schema.v1.update.sql, and not in schema/sqlite.schema itself.
Trog::SQLite applies the schema on every new handle, and an ALTER TABLE fails
the second time.  It runs each update file once per database, in order.

=head1 Termination Conditions

Dies if the database can't be opened or the schema can't be applied, both of
which mean there is no data model to serve from.

=cut

our $schema = 'schema/sqlite.schema';
our $dbname = 'data/posts.sqlite';

our $parser = JSON::MaybeXS->new( utf8 => 1 );

=head1 METHODS

=head2 lang()

Returns Str, C<SQLite FTS5 substring match>, the name of the query language.

    my $language = $data->lang();

=cut

sub lang { return 'SQLite FTS5 substring match' }

=head2 help()

Returns Str, the URL of the documentation of FTS5.

    my $help = $data->help();

=cut

sub help { return 'https://sqlite.org/fts5.html' }

=head2 dbh()

The handle to data/posts.sqlite, with its schema and its update files applied.
Trog::SQLite caches it, so each call in a process gets the same one.  A
function, not a method.

Returns DBI::db, the handle.

Dies when the database cannot be opened, or its schema cannot be applied.

    my $dbh = Trog::Data::SQLite::dbh();

=cut

sub dbh {
    return Trog::SQLite::dbh( $schema, $dbname );
}

=head1 QUERYING

=head2 get(%request)

Trog::DataModule::get() without the filtering pass: the query does that.

Everything filter() would have grepped for is a WHERE clause, and paginate()'s
slice is LIMIT/OFFSET, so what comes back out of the database is already the
answer.  C<fixup()> still runs, as that fills in display fields rather than
choosing rows.  With C<raw>, it returns what read() gives, with no C<fixup()>.

=over 4

=item %request - Any - the request, as Trog::DataModule::get() takes it

=back

Returns a list of HashRef, the posts that match.

Dies when the query fails, or when C<fixup()> dies.

    my @posts = $data->get( id => $id, acls => ['admin'] );

=cut

sub get ( $self, %request ) {
    my $posts = $self->read( \%request );
    return @$posts if $request{raw};

    return $self->fixup(@$posts);
}

# Whether the caller named a version.  Empty string counts as unasked, since
# that is what a form posts for a field nobody filled in.
my sub pinned ($query) {
    return defined $query->{version} && $query->{version} ne '';
}

# A post is only visible to a caller holding one of its tags, since visibility
# and acls are both stored as tags.  admin skips it, as it does in filter().
# False when the caller can see nothing at all, so there is nothing to query.
my sub acl_clause ( $query, $where, $bind ) {

    # raw skips filter() altogether in the flat file model, acls included.
    # Only bin/migrate.pl and an index rebuild ask for it.
    return 1 if $query->{raw};

    my $acls = ref $query->{acls} eq 'ARRAY' ? $query->{acls} : [];
    return 0 unless @$acls;
    return 1 if any { $_ eq 'admin' } @$acls;

    my $binds = join( ',', map { '?' } @$acls );
    push( @$where, "p.id IN (SELECT post_id FROM post_tags WHERE tag IN ($binds))" );
    push( @$bind,  @$acls );
    return 1;
}

=head2 like_clause($term)

The 'like' filter: a case insensitive substring match over a post's title and
its content.

Answered by the FTS5 index, which is built with the trigram tokenizer precisely
so that substring is a thing it can answer.  The term goes in as a quoted
phrase, doubling any quote in it, so that a search for C<AND> or C<"> is a
search for that text rather than FTS5 query syntax the user did not ask for.

Trigram indexes nothing shorter than three characters, so shorter terms fall
back to a LIKE scan.  That is the slow path, and it is the only one -- but a one
or two character search matches most of the site anyway.

=cut

my sub like_clause ($term) {    ## no critic (ProhibitSingleUseLexicalSubs) -- 12 lines, which would overcomplicate where()

    if ( length($term) < 3 ) {
        my $escaped = $term;
        $escaped =~ s/([\\%_])/\\$1/g;
        return ( "(p.title LIKE ? ESCAPE '\\' OR p.data LIKE ? ESCAPE '\\')", "%$escaped%", "%$escaped%" );
    }

    my $phrase = $term;
    $phrase =~ s/"/""/g;
    return ( 'p.id IN (SELECT rowid FROM posts_fts WHERE posts_fts MATCH ?)', qq{"$phrase"} );
}

# filter(), clause for clause.  Read the two side by side when changing either.
# Returns nothing when no post can match, and then there is no query to run.
my sub where ($query) {    ## no critic (ProhibitSingleUseLexicalSubs) -- 77 lines, which would overcomplicate build_query()
    my ( @where, @bind );

    # Which versions are in play.  Everything else filters within that.
    #
    # raw is the exception: it means "the history, as stored", which is what a
    # migration or an index rebuild reads, so it pins nothing.
    if ( pinned($query) ) {
        push( @where, 'p.version = ?' );
        push( @bind,  int( $query->{version} ) );
    }
    elsif ( !$query->{raw} ) {
        push( @where, 'p.id = v.latest_id' );
    }

    # An id, title or aclname query is answered on its own, with no tag or date
    # filtering after it, but still only if the caller may see it -- exactly as
    # filter() does for these three.
    foreach my $key (qw{id title aclname}) {
        next unless $query->{$key};
        my $column = $key eq 'id' ? 'p.uuid' : "p.$key";
        push( @where, "$column = ?" );
        push( @bind,  $query->{$key} );
        return unless acl_clause( $query, \@where, \@bind );
        return ( \@where, \@bind );
    }

    # So are several ids, as filter() answers them.  None is no post at all.
    if ( ref $query->{ids} eq 'ARRAY' ) {
        return unless @{ $query->{ids} };
        my $binds = join( ',', map { '?' } @{ $query->{ids} } );
        push( @where, "p.uuid IN ($binds)" );
        push( @bind,  @{ $query->{ids} } );
        return unless acl_clause( $query, \@where, \@bind );
        return ( \@where, \@bind );
    }

    # Against the first version's date, not this row's.  filter() applies these
    # after dedup_versions() has already rewritten created to the oldest
    # version's, so older/newer have always meant the post's birthday rather
    # than the date of its most recent edit.
    if ( $query->{older} ) {
        ( my $older = $query->{older} ) =~ s/\D//g;
        push( @where, 'v.first_created < ?' );
        push( @bind,  $older );
    }
    if ( $query->{newer} ) {
        ( my $newer = $query->{newer} ) =~ s/\D//g;
        push( @where, 'v.first_created > ?' );
        push( @bind,  $newer );
    }

    # Any one of these tags.  post_tags is one row per tag per post version, so
    # membership is an indexed lookup rather than a scan of every post's array.
    if ( ref $query->{tags} eq 'ARRAY' && @{ $query->{tags} } ) {
        my $binds = join( ',', map { '?' } @{ $query->{tags} } );
        push( @where, "p.id IN (SELECT post_id FROM post_tags WHERE tag IN ($binds))" );
        push( @bind,  @{ $query->{tags} } );
    }

    # None of these.
    if ( ref $query->{exclude_tags} eq 'ARRAY' && @{ $query->{exclude_tags} } ) {
        my $binds = join( ',', map { '?' } @{ $query->{exclude_tags} } );
        push( @where, "p.id NOT IN (SELECT post_id FROM post_tags WHERE tag IN ($binds))" );
        push( @bind,  @{ $query->{exclude_tags} } );
    }

    return unless acl_clause( $query, \@where, \@bind );

    if ( $query->{form} ) {
        push( @where, 'COALESCE(p.form, ?) = ?' );
        push( @bind, '', $query->{form} );
    }

    if ( $query->{author} ) {
        push( @where, 'p.user = ?' );
        push( @bind,  $query->{author} );
    }

    if ( ( $query->{like} // q{} ) ne q{} ) {
        my ( $clause, @like_bind ) = like_clause( $query->{like} );
        push( @where, $clause );
        push( @bind,  @like_bind );
    }

    return ( \@where, \@bind );
}

my sub build_query ($query) {    ## no critic (ProhibitSingleUseLexicalSubs) -- 41 lines, which would overcomplicate read()
    my $select = q{SELECT p.post_data, p.uuid, p.version, v.version_max, v.first_created, f.author AS first_author};

    my ( $where, $bind ) = where($query) or return;

    # One version of one post per row, so "the current post" is a join against
    # post_versions, which the schema's triggers keep pointing at the newest
    # row for each uuid.  f is the oldest version, which is where
    # dedup_versions() takes the post's own birthday and original author from.
    my $from = q{
        FROM posts p
        JOIN post_versions v ON v.uuid = p.uuid
        JOIN posts f ON f.id = v.first_id
    };

    # A raw read with no filters has no clauses at all, and "WHERE" on its own
    # is a syntax error rather than "everything".
    push( @$where, '1 = 1' ) unless @$where;

    my $sql = "$select $from WHERE " . join( ' AND ', @$where );

    # Newest first, by the same date the caller gets back as created -- the
    # post's birthday.  The flat file model returned posts in readdir order,
    # which is to say whatever order the filesystem felt like; every caller that
    # cared went through the tag index, which ordered by created DESC.
    $sql .= ' ORDER BY v.first_created DESC, p.uuid DESC';

    # 0 means unlimited, as it does in the flat file model.
    my @extra;
    my $limit = defined $query->{limit} ? int( $query->{limit} ) : 25;
    if ($limit) {
        $sql .= ' LIMIT ?';
        push( @extra, $limit );
        if ( $query->{page} ) {
            $sql .= ' OFFSET ?';
            push( @extra, ( int( $query->{page} ) - 1 ) * $limit );
        }
    }

    return ( $sql, @$bind, @extra );
}

=head2 read($query)

The rows a query selects, decoded back into posts.

With C<raw>, every version of everything the query matches, untouched -- that is
what an index build or a version history wants.  Otherwise one post per id: the
newest version, carrying the version_max, created, modified and author fields
that Trog::DataModule::dedup_versions() would have computed by hand.

It skips a row that it cannot decode, with a warning.

=over 4

=item query - HashRef - the request of get().  The default is an empty request.

=back

Returns ArrayRef[HashRef], the posts.  It is empty when the caller may see no
post.

Dies when the query fails.

    my $posts = $data->read( { limit => 0, acls => ['admin'] } );

=cut

sub read ( $, $query = {} ) {
    my ( $sql, @bind ) = build_query($query) or return [];

    my $rows = dbh()->selectall_arrayref( $sql, { Slice => {} }, @bind );
    return [] unless ref $rows eq 'ARRAY';

    my @posts;
    foreach my $row (@$rows) {
        my $post = eval { $parser->decode( $row->{post_data} ) };
        if ( !$post ) {
            WARN("Could not decode post '$row->{uuid}' version $row->{version}: $@");
            next;
        }
        if ( !$query->{raw} ) {

            # What dedup_versions() works out by sorting the versions in Perl.
            # Deliberately the same shape, so a caller cannot tell which data
            # model answered it.
            $post->{version_max} = $row->{version_max};

            # Only when we were not asked for one version in particular.
            # dedup_versions() rewrites these from the version history, and a
            # request for version 3 wants version 3's own dates, not the post's.
            if ( !pinned($query) ) {
                $post->{modified} = $post->{created};
                $post->{created}  = $row->{first_created};
                $post->{author}   = $row->{first_author};
            }
        }

        push( @posts, $post );
    }

    return \@posts;
}

my sub insert ( $dbh, $data ) {    ## no critic (ProhibitSingleUseLexicalSubs) -- 21 lines, which would overcomplicate write()
    my $insert = $dbh->prepare('INSERT INTO posts (post_data) VALUES (?)');

    foreach my $post (@$data) {
        confess "Cannot write a post with no id" unless $post->{id};

        # Not stored: they are computed per query from the version history, and
        # writing them would bake one query's answer into the post forever.
        my %stored = %$post;
        delete @stored{qw{version_max modified display_name user_class post_id}};
        $stored{version} //= 0;

        # Caught to name the post: a rejected write -- the unique index catching
        # two workers on the same version, most of all -- otherwise dies with
        # the message of DBI alone, which does not say which post it was.
        eval { $insert->execute( $parser->encode( \%stored ) ); 1 }
          or confess "Could not write post '$post->{id}' version $stored{version}: $@";
    }

    return 1;
}

=head1 WRITING

=head2 write($data)

Insert each post as a new row.

No read-modify-write, and so nothing to lose: the flat file model had to take a
lock around rewriting the whole version history of a post, because the history
was the file.  Here a version is a row, and the unique index on (uuid, version)
is what rejects two workers writing the same version rather than one of them
silently winning.

Several posts go in as one transaction, so a batch either lands or it doesn't --
add() hands us everything it was given at once, and half a save is not a state
anybody asked for.  It is also the difference between a migration taking seconds
and taking minutes, since SQLite otherwise commits once per row.

=over 4

=item data - ArrayRef[HashRef] - the posts

=back

Returns 1.

Dies when a post has no id, or when the database refuses a row, such as a
version of a post that is already stored.  Then it writes none of the posts.

    $data->write( \@posts );

=cut

sub write ( $, $data ) {
    my $dbh = dbh();

    Trog::SQLite::transaction( $dbh, sub { insert( $dbh, $data ) } );
    return 1;
}

=head2 versions_present()

For bulk importers, which would otherwise ask the database once per post
whether it has seen it before.  See bin/migrate.pl.

Returns HashRef, every (uuid, version) already stored, as
C<< { uuid => { version => 1 } } >>.

Dies when the query fails.

    my $present = $data->versions_present();

=cut

sub versions_present {
    my $rows = dbh()->selectall_arrayref( 'SELECT uuid, version FROM posts', { Slice => {} } ) // [];

    my %present;
    $present{ $_->{uuid} }{ $_->{version} } = 1 foreach @$rows;
    return \%present;
}

=head2 delete(@posts)

Remove every version of each post.  The triggers in the schema take the tag rows
and the search index with them.

=over 4

=item @posts - HashRef - the posts to delete.  Only the id of each counts.

=back

Returns 0.

Dies when the database refuses the delete.

    $data->delete( { id => $id } );

=cut

sub delete ( $, @posts ) {
    my $dbh    = dbh();
    my $delete = $dbh->prepare('DELETE FROM posts WHERE uuid = ?');

    foreach my $post (@posts) { $delete->execute( $post->{id} ) }

    return 0;
}

=head2 count()

Returns Int, how many posts there are, counting a post once however many
versions it has.

Dies when the query fails.

    my $total = $data->count();

=cut

sub count {
    my ($count) = dbh()->selectrow_array('SELECT COUNT(DISTINCT uuid) FROM posts');
    return $count // 0;
}

=head2 index_fields(@fields)

Give each named custom field a virtual column and an index, and take the indexes
back off the fields no longer named.

This is what the Post Type Wizard's per-field "Index this field" checkbox does
when the site is on this data model.  A virtual generated column costs no
storage and ADD COLUMN on one rewrites nothing, so the expensive half is
building the index, which is a one-off.

Called with every indexed field across every post type, not just the type that
was saved -- two types can declare the same field name, and reconciling against
the whole picture is what stops saving one of them dropping the other's index.

Only indexes this created are ever dropped, which is why they carry a prefix.
The columns are left in place: they cost nothing, something may reference one,
and re-ticking the box then only has to rebuild the index.

Field names are re-validated here rather than trusted from the caller -- they
reach SQLite as an identifier and a JSON path, neither of which can be bound as
a parameter.  It skips a name that is not a field name, or that is a column
of the schema, with a warning.

=over 4

=item @fields - Str - the names of the fields to index, of every post type

=back

Returns Int, the number of fields that it indexed.

Dies when it cannot add a column, make an index, or drop an index.

    $data->index_fields( sort keys %indexed );

=cut

our $index_prefix = 'posts_custom_';

# The columns schema/sqlite.schema defines for itself.  The wizard already
# refuses a custom field named after anything in the post schema, which covers
# most of these; this is the backstop for the ones that are not post fields at
# all, and it is what stops "index this field" quietly indexing the blob.
our %reserved = map { $_ => 1 } qw{id post_data uuid version created title user author form aclname visibility local_href data};

sub index_fields ( $, @fields ) {
    my $dbh = dbh();

    my %want;
    foreach my $field (@fields) {
        my ($safe) = ( $field // '' ) =~ m/^([[:lower:]][[:lower:]\d_]{0,31})$/;
        if ( !defined $safe ) {
            WARN( "Refusing to index '" . ( $field // '' ) . "': not a field name" );
            next;
        }
        if ( $reserved{$safe} ) {
            WARN("Refusing to index '$safe': the schema owns that column, and already indexes the ones worth indexing");
            next;
        }
        $want{$safe} = 1;
    }

    # Whatever is already there, base columns included.  A custom field can
    # never be named after one of those -- the wizard refuses any name already
    # in the post schema -- so anything found here is either ours or was added
    # by hand, and either way there is nothing to add.
    #
    # xinfo rather than info: table_info omits generated columns, which is every
    # column on this table bar the blob, so it would report an empty slate every
    # time and ADD COLUMN would fail on the second call for the same field.
    my %have = map { $_->{name} => 1 } @{ $dbh->selectall_arrayref( 'PRAGMA table_xinfo(posts)', { Slice => {} } ) // [] };

    my $built = 0;
    foreach my $field ( sort keys %want ) {
        if ( !$have{$field} ) {
            ## no critic(ValuesAndExpressions::PreventSQLInjection) -- $field is the anchored capture above
            eval { $dbh->do("ALTER TABLE posts ADD COLUMN $field TEXT GENERATED ALWAYS AS (json_extract(post_data, '\$.$field')) VIRTUAL"); 1 }
              or confess "Could not add a column for '$field': $@";
        }

        ## no critic(ValuesAndExpressions::PreventSQLInjection) -- as above
        eval { $dbh->do("CREATE INDEX IF NOT EXISTS $index_prefix$field ON posts($field)"); 1 }
          or confess "Could not index '$field': $@";
        $built++;
    }

    # Anything we built before and were not asked for this time.
    my $ours = $dbh->selectall_arrayref(
        "SELECT name FROM sqlite_master WHERE type = 'index' AND tbl_name = 'posts' AND name LIKE ?",
        { Slice => {} },
        "$index_prefix%"
    ) // [];

    my $dropped = 0;
    foreach my $index ( map { $_->{name} } @$ours ) {
        my $field = substr( $index, length($index_prefix) );
        next if $want{$field};

        ## no critic(ValuesAndExpressions::PreventSQLInjection) -- $index came out of sqlite_master
        eval { $dbh->do("DROP INDEX IF EXISTS $index"); 1 } or confess "Could not drop the index on '$field': $@";
        $dropped++;
    }

    INFO("Indexed $built custom field(s), dropped $dropped") if $built || $dropped;
    return $built;
}

=head2 tags()

Every tag in use, from the index the schema's triggers maintain.

Returns a list of Str, the tags, sorted.

Dies when the query fails.

    my @tags = $data->tags();

=cut

sub tags {
    my $rows = dbh()->selectall_arrayref( 'SELECT DISTINCT tag FROM post_tags ORDER BY tag', { Slice => {} } );
    return () unless ref $rows eq 'ARRAY';
    return map { $_->{tag} } @$rows;
}

1;
