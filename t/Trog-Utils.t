#!/usr/bin/env perl

# The odds and ends that more than one part of tCMS needs.

use 5.040;
use re '/aasx';
use warnings FATAL => 'all';

use FindBin::libs;

use Test2::V1 qw{dies done_testing is like ok subtest};
use Test2::Plugin::NoWarnings;
use File::Temp();
use Path::Tiny();

ok( require Trog::Utils, 'Trog::Utils loads' );

subtest 'path_href' => sub {
    is( Trog::Utils::path_href('/assets/a.mp4'),       '/assets/a.mp4',           'a name with nothing to encode is as it was' );
    is( Trog::Utils::path_href('/assets/u.a b-1.m4v'), '/assets/u.a%20b-1.m4v',   'a space is percent-encoded' );
    is( Trog::Utils::path_href('docs/what? #1.txt'),   'docs/what%3F%20%231.txt', 'a question mark and a hash are encoded, and a relative path stays relative' );
    is( Trog::Utils::path_href('/assets/a%20b.mp4'),   '/assets/a%2520b.mp4',     'a name that holds a literal %20 is that name, so its % is encoded' );
    is( Trog::Utils::path_href('dir/sub/'),            'dir/sub/',                'each slash is kept, the last one too' );
    is( Trog::Utils::path_href(''),                    '',                        'an empty path stays empty' );
};

subtest 'mime_type_from_name' => sub {
    is( Trog::Utils::mime_type_from_name('/bogus/clip.mp4'), 'video/mp4', 'an extension that Plack knows gives its type' );
    like( Trog::Utils::mime_type_from_name('/bogus/a.docx'), qr/wordprocessingml/, 'and one that only the extra types know' );
    is( Trog::Utils::mime_type_from_name('/watch'),         undef, 'a name with no extension gives none' );
    is( Trog::Utils::mime_type_from_name('/bogus/x.qqqzz'), undef, 'and so does an extension that nobody knows' );
};

subtest 'mime_type' => sub {
    my $dir = File::Temp::tempdir( 'tcms-utils-XXXXXX', TMPDIR => 1, CLEANUP => 1 );
    Path::Tiny::path("$dir/notes.qqqzz")->spew_raw("just some words\n");
    Path::Tiny::path("$dir/empty.qqqzz")->spew_raw('');

    is( Trog::Utils::mime_type("$dir/missing.mp4"), 'video/mp4',     'a known extension is enough, and the file is not read' );
    is( Trog::Utils::mime_type("$dir/notes.qqqzz"), 'text/plain',    'an unknown extension gets the type from what is in the file' );
    is( Trog::Utils::mime_type("$dir/empty.qqqzz"), 'inode/x-empty', 'an empty file has a type too, and is no error' );
    my $missing = dies { Trog::Utils::mime_type("$dir/missing.qqqzz") };
    like( $missing, qr/(?-x:Cannot read \S+missing[.]qqqzz)/, 'a file that is not there, with nothing in its name to go by, dies with its name' );
    like( $missing, qr/(?-x:No such file or directory)/,      '...and the reason' );

    # root reads a file of any mode, so only another user can see the refusal.
    if ( $> != 0 ) {
        chmod( 0, "$dir/notes.qqqzz" ) or die "chmod: $!";
        like( dies { Trog::Utils::mime_type("$dir/notes.qqqzz") }, qr/(?-x:Permission denied)/, 'and so does a file that this user cannot read' );
    }
};

done_testing();
