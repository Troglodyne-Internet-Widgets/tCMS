#!/usr/bin/env perl

# enrich_posts() resolves the relations of a whole page of posts with one
# lookup of each kind, and a relation is not a page of results.

use 5.040;
use re '/aasx';
use warnings FATAL => 'all';

use Test::More;
use Test::MockModule qw{strict};
use List::Util       ();

use FindBin::libs;

require_ok('Trog::Routes::HTML') or BAIL_OUT("Can't find SUT");

# The posts that the data model holds, and each request that it was given.
my @stored = (
    { id => 'e-1', form => 'entities.tx', title => 'One' },
    { id => 'e-2', form => 'entities.tx', title => 'Two' },
    { id => 'b-1', form => 'blog.tx',     title => 'Not an entity' },
);
my @asked;

{

    package Trog::Test::Data;
    sub new ( $class, @ ) { return bless( {}, $class ) }

    sub get ( $, %request ) {
        push( @asked, {%request} );
        return grep {
            my $post = $_;
            ( !$request{ids} || List::Util::any { $_ eq $post->{id} } @{ $request{ids} } ) && ( !$request{form} || $request{form} eq $post->{form} )
        } @stored;
    }
}

my $data = Test::MockModule->new('Trog::Data');
$data->redefine( new => sub { return Trog::Test::Data->new() } );

my $meta = Test::MockModule->new('Trog::DataModule');
$meta->redefine( type_meta_for => sub { return {} } );
$meta->redefine(
    relations_for => sub ($form) {
        return { payee_entity => { form => 'entities.tx', from => 'payee' }, entities => { form => 'entities.tx' } };
    }
);

sub invoice ($payee) { return { form => 'invoice.tx', payee => $payee } }

subtest 'a page of posts shares its lookups' => sub {
    @asked = ();
    my @posts = map { invoice($_) } qw{e-1 e-2 e-1};
    Trog::Routes::HTML::enrich_posts( \@posts, { user_acls => ['public'] } );

    is_deeply( [ map { $_->{payee_entity}{title} } @posts ], [qw{One Two One}], 'each post gets the post that its field names' );
    is( scalar(@asked), 2, 'with two lookups for the page: the ids, and the whole type' );

    my ($by_id) = grep { $_->{ids} } @asked;
    is_deeply( $by_id->{ids}, [qw{e-1 e-2}], 'each id is asked for once' );
    is( $by_id->{limit}, 0, 'and no limit of a page applies to it' );
    is_deeply( $by_id->{acls}, ['public'], "and it is asked with the reader's acls" );
    is( scalar( @{ $posts[0]{entities} } ), 2, 'the whole set is every post of the type' );
};

subtest 'a UUID of a post of another type resolves to nothing' => sub {
    my @posts = ( invoice('b-1') );
    Trog::Routes::HTML::enrich_posts( \@posts, { user_acls => ['public'] } );
    ok( exists $posts[0]{payee_entity} && !defined $posts[0]{payee_entity}, 'the field is there, and empty' );
};

subtest 'a post that names nothing asks for no ids' => sub {
    @asked = ();
    my @posts = ( invoice(undef), invoice('') );
    Trog::Routes::HTML::enrich_posts( \@posts, { user_acls => ['public'] } );
    is( scalar( grep { $_->{ids} } @asked ), 0, 'no lookup by id' );
    ok( !defined $posts[0]{payee_entity}, 'and the relation is empty' );
};

subtest 'what is not a post stays as it is' => sub {
    my @posts = ( 'not a hash', { title => 'no form' } );
    Trog::Routes::HTML::enrich_posts( \@posts, {} );
    is_deeply( \@posts, [ 'not a hash', { title => 'no form' } ], 'unchanged' );
};

done_testing();
