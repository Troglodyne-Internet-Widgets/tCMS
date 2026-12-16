#!/usr/bin/env perl
use 5.040;
use re '/aasx';
use warnings FATAL => 'all';

use Test::More;
use Test::Fatal qw{exception};

use FindBin::libs;

require_ok('Trog::Jobs::Task') or BAIL_OUT("Can't find SUT");

subtest 'signal_name' => sub {
    is( Trog::Jobs::Task::signal_name(9),    'KILL', 'a signal that the system names gets its name' );
    is( Trog::Jobs::Task::signal_name(9999), 9999,   'a number that the system does not name stays a number' );
};

subtest 'run_tool gives each way of failing a reason' => sub {
    is( Trog::Jobs::Task::run_tool( 60, $^X, '-e', 'print qq{said\n}' ), "said\n", 'a command that succeeds returns what it wrote' );

    like( exception { Trog::Jobs::Task::run_tool( 60, 'tcms-no-such-program' ) }, qr/(?-x:is not installed)/, 'a program that is not installed dies, and says so' );

    my $failure = exception { Trog::Jobs::Task::run_tool( 60, $^X, '-e', 'print STDERR "bad input\n"; exit 3' ) };
    like( $failure, qr/(?-x:exited with status 3)/, 'a command that fails dies with its status' );
    like( $failure, qr/(?-x:bad input)/,            '...and what it said' );

    my $crash = exception { Trog::Jobs::Task::run_tool( 60, $^X, '-e', 'print STDERR "frame 1\n"; kill SEGV => $$' ) };
    like( $crash, qr/(?-x:killed by signal SEGV)/, 'a command that a signal kills dies, and names the signal' );
    like( $crash, qr/(?-x:frame 1)/,               '...and what it said' );

    my $started = time;
    like( exception { Trog::Jobs::Task::run_tool( 1, $^X, '-e', 'sleep 30' ) }, qr/(?-x:more than 1 seconds)/, 'a command that runs too long dies, with the limit' );
    ok( time - $started < 20, '...and is stopped at the limit' );
};

subtest 'posts_of finds the posts of a file, however each holds its name' => sub {
    my $fake = bless {}, 'FakeData';
    my @asked;
    {
        no warnings 'once';
        *FakeData::get = sub ( $, %request ) {
            push( @asked, {%request} );
            return (
                { id => 'encoded', href => '/assets/a%20b.mp4' },
                { id => 'plain',   href => '/assets/a b.mp4' },
                { id => 'twice',   href => '/assets/a%2520b.mp4' },
                { id => 'nohref' },
            );
        };
    }
    my @found = Trog::Jobs::Task::posts_of( $fake, '/assets/a b.mp4' );
    is_deeply( [ map { $_->{id} } @found ],                                                   [qw{encoded plain}],                   'the post with the name encoded, and the post with it as it is, and no other' );
    is_deeply( \@asked,                                                                       [ { limit => 0, acls => ['admin'] } ], 'it asks for every post, in every visibility' );
    is_deeply( [ map { $_->{id} } Trog::Jobs::Task::posts_of( $fake, '/assets/a%20b.mp4' ) ], [qw{encoded twice}],                   'a file whose name holds a literal %20 is not the file with the space' );
};

done_testing();
