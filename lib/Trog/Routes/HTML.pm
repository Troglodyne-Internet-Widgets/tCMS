package Trog::Routes::HTML;

# ABSTRACT: The routes of tCMS that answer with HTML pages, and the helpers that build them

use 5.040;
use re '/aasx';
use warnings FATAL => 'all';

no warnings qw{once};

use POSIX qw{strftime};
use File::Touch();
use File::Basename qw{basename};
use List::Util();
use List::MoreUtils();
use Ref::Util();
use Capture::Tiny qw{capture};
use HTML::SocialMeta;

use Clone       qw{clone};
use Encode      qw{encode_utf8};
use Digest::MD5 qw{md5_hex};
use Digest::SHA qw{sha256_hex};
use JSON::MaybeXS();
use Module::Runtime();
use IO::Compress::Gzip;
use Path::Tiny();
use URI::Escape();

use FindBin::libs;

use Trog::Log qw{:all};
use Trog::Utils;
use Trog::Config;
use Trog::Auth;
use Trog::Data;
use Trog::Jobs;
use Trog::Updates();
use Trog::Themes;
use Trog::Bundle;
use Trog::Renderer;
use Trog::Email;
use Trog::DataSource;

use CGI::Cookie ();

our $landing_page = 'default.tx';

# Note to maintainers: never ever remove backends from this list.
# the auth => 1 is a crucial protection.
our %routes = (
    default => {
        callback => \&Trog::Routes::HTML::setup,
        nomap    => 1,
    },
    '/index' => {
        method   => 'GET',
        callback => \&Trog::Routes::HTML::index,
    },

    # This should only be enabled to debug
    #    '/setup' => {
    #        method   => 'GET',
    #        callback => \&Trog::Routes::HTML::setup,
    #    },
    '/login' => {
        method   => 'GET',
        secure   => 1,
        callback => \&Trog::Routes::HTML::login,
        noindex  => 1,
    },
    '/logout' => {
        method   => 'GET',
        secure   => 1,
        callback => \&Trog::Routes::HTML::logout,
        noindex  => 1,
        nocache  => 1,
    },
    '/auth' => {
        method   => 'POST',
        secure   => 1,
        callback => \&Trog::Routes::HTML::login,
        nocache  => 1,
        noindex  => 1,
    },
    '/totp' => {
        method => 'GET',
        auth   => 1,

        # The one page a user who has not enrolled yet is allowed to reach.
        totp_exempt => 1,
        callback    => \&Trog::Routes::HTML::totp,
    },
    '/secrets' => {
        method   => 'GET',
        auth     => 1,
        nocache  => 1,
        noindex  => 1,
        callback => \&Trog::Routes::HTML::secrets,
    },
    '/secrets/save' => {
        method   => 'POST',
        auth     => 1,
        nocache  => 1,
        noindex  => 1,
        callback => \&Trog::Routes::HTML::secrets_save,
    },
    '/secrets/forget' => {
        method   => 'POST',
        auth     => 1,
        nocache  => 1,
        noindex  => 1,
        callback => \&Trog::Routes::HTML::secrets_forget,
    },
    '/post/save' => {
        method   => 'POST',
        auth     => 1,
        callback => \&Trog::Routes::HTML::post_save,
    },
    '/post/delete' => {
        method   => 'POST',
        auth     => 1,
        callback => \&Trog::Routes::HTML::post_delete,
    },
    '/config/save' => {
        method   => 'POST',
        auth     => 1,
        callback => \&Trog::Routes::HTML::config_save,
    },
    '/config/updates/check' => {
        method   => 'POST',
        auth     => 1,
        callback => \&Trog::Routes::HTML::updates_check,
    },
    '/config/updates/pull' => {
        method   => 'POST',
        auth     => 1,
        callback => \&Trog::Routes::HTML::updates_pull,
    },
    '/themeclone' => {
        method   => 'POST',
        auth     => 1,
        callback => \&Trog::Routes::HTML::themeclone,
    },
    '/profile' => {
        method   => 'POST',
        auth     => 1,
        callback => \&Trog::Routes::HTML::profile,
    },
    '/manual' => {
        method   => 'GET',
        auth     => 1,
        callback => \&Trog::Routes::HTML::manual,
    },
    '/lib/{module+}' => {
        method   => 'GET',
        auth     => 1,
        callback => \&Trog::Routes::HTML::manual,
    },
    '/password_reset' => {
        method   => 'GET',
        secure   => 1,
        callback => \&Trog::Routes::HTML::resetpass,
        noindex  => 1,
    },

    # When we are logged in, we get a diff ver of the page.
    '/secure/password_reset' => {
        method   => 'GET',
        callback => \&Trog::Routes::HTML::resetpass,
        auth     => 1,
    },
    '/request_password_reset' => {
        method   => 'POST',
        secure   => 1,
        callback => \&Trog::Routes::HTML::do_resetpass,
        noindex  => 1,
        nocache  => 1,
    },

    # The link in a reset email.  A GET only shows the form, because mail
    # scanners fetch links and do not submit forms.
    '/auth_change_request/{token}' => {
        method     => 'GET',
        callback   => \&Trog::Routes::HTML::change_request_form,
        parameters => [ { name => 'token', in => 'path', required => true, schema => Trog::Utils::uuid_schema() } ],
        robot_name => '/auth_change_request/*',
        noindex    => 1,
        nocache    => 1,
    },
    '/auth_change_request' => {
        method   => 'POST',
        callback => \&Trog::Routes::HTML::do_change_request,
        noindex  => 1,
        nocache  => 1,
    },
    '/processed' => {
        method   => 'GET',
        callback => \&Trog::Routes::HTML::processed,
        noindex  => 1,
    },
    '/metrics' => {
        method   => 'GET',
        auth     => 1,
        callback => \&Trog::Routes::HTML::metrics,
        scripts  => ['chart.min.js'],
    },
    '/admin/sessions' => {
        method   => 'GET',
        auth     => 1,
        callback => \&Trog::Routes::HTML::sessions,
        noindex  => 1,
        nocache  => 1,
    },
    '/admin/jobs' => {
        method   => 'GET',
        auth     => 1,
        callback => \&Trog::Routes::HTML::jobs,
        noindex  => 1,
        nocache  => 1,
    },
    '/admin/jobs/retry' => {
        method   => 'POST',
        auth     => 1,
        callback => \&Trog::Routes::HTML::jobs_retry,
        noindex  => 1,
        nocache  => 1,
    },
    '/video/{id}/captions.vtt' => {
        method   => 'GET',
        callback => \&Trog::Routes::HTML::captions,
        nomap    => 1,
        nocache  => 1,
    },
    '/secure/video/{id}/captions.vtt' => {
        method   => 'GET',
        callback => \&Trog::Routes::HTML::captions,
        secure   => 1,
        nomap    => 1,
    },
    '/guest/screenshot/{hypervisor}/{guest}' => {
        method   => 'GET',
        auth     => 1,
        callback => \&Trog::Routes::HTML::guest_screenshot,
        noindex  => 1,
        nocache  => 1,
    },
    '/guest/act' => {
        method   => 'POST',
        auth     => 1,
        callback => \&Trog::Routes::HTML::guest_act,
        noindex  => 1,
        nocache  => 1,
    },
    '/guest/reprovision' => {
        method   => 'POST',
        auth     => 1,
        callback => \&Trog::Routes::HTML::guest_reprovision,
        noindex  => 1,
        nocache  => 1,
    },
    '/guest/reprovision/log/{guest}' => {
        method     => 'GET',
        auth       => 1,
        callback   => \&Trog::Routes::HTML::guest_reprovision_log,
        robot_name => '/guest/reprovision/log/',
        noindex    => 1,
        nocache    => 1,
    },
    '/admin/wyzzerdd' => {
        method   => 'GET',
        auth     => 1,
        callback => \&Trog::Routes::HTML::post_wizard,
        noindex  => 1,
        nocache  => 1,
        scripts  => ['post_wizard.js'],
    },
    '/admin/wyzzerdd/save' => {
        method   => 'POST',
        auth     => 1,
        callback => \&Trog::Routes::HTML::post_wizard_save,
        noindex  => 1,
        nocache  => 1,
    },

    #TODO transform into posts?
    '/sitemap',
    => {
        method   => 'GET',
        callback => \&Trog::Routes::HTML::sitemap,
    },
    '/sitemap_index.xml',
    => {
        method   => 'GET',
        callback => \&Trog::Routes::HTML::sitemap,
        data     => { xml => 1 },
    },
    '/sitemap_index.xml.gz',
    => {
        method   => 'GET',
        callback => \&Trog::Routes::HTML::sitemap,
        data     => { xml => 1, compressed => 1 },
    },
    '/sitemap/static.xml' => {
        method   => 'GET',
        callback => \&Trog::Routes::HTML::sitemap,
        data     => { xml => 1, map => 'static' },
    },
    '/sitemap/static.xml.gz' => {
        method   => 'GET',
        callback => \&Trog::Routes::HTML::sitemap,
        data     => { xml => 1, compressed => 1, map => 'static' },
    },
    '/sitemap/{map}.xml' => {
        method   => 'GET',
        callback => \&Trog::Routes::HTML::sitemap,
        data     => { xml => 1 },
    },
    '/sitemap/{map}.xml.gz' => {
        method   => 'GET',
        callback => \&Trog::Routes::HTML::sitemap,
        data     => { xml => 1, compressed => 1 },
    },
    '/humans.txt' => {
        method   => 'GET',
        callback => \&Trog::Routes::HTML::posts,
        data     => { tag => ['about'] },
    },
    '/styles/avatars.css' => {
        method   => 'GET',
        callback => \&Trog::Routes::HTML::avatars,
        data     => { tag => ['about'] },
    },
    '/avatar/{avatar_hash}' => {
        method   => 'GET',
        callback => \&Trog::Routes::HTML::libravatar,
        noindex  => 1,
        nocache  => 1,
    },
    '/favicon.ico' => {
        method   => 'GET',
        callback => \&Trog::Routes::HTML::icon,
    },
    '/totp_qr/{file}' => {
        auth   => 1,
        method => 'GET',

        # The QR on that page, so it has to be reachable from it.
        totp_exempt => 1,
        callback    => \&Trog::Routes::HTML::totp_qr,
    },
    '/styles/rss-style.xsl' => {
        method   => 'GET',
        callback => \&Trog::Routes::HTML::rss_style,
    },
    '/bundle/{version}/{names}.js' => {
        method   => 'GET',
        callback => \&Trog::Routes::HTML::bundle,
    },
    '/search' => {
        method   => 'GET',
        callback => \&Trog::Routes::HTML::search,
        noindex  => 1,
    },
);

# The scripts of a page of posts.  TCMS::_routes gives them to each route whose
# callback is one of these, unless the route names scripts of its own.
our @post_page_callbacks = map { "Trog::Routes::HTML::$_" } qw{posts series users search};
our %post_page_scripts   = (
    scripts               => [qw{highlight.min.js reveal.min.js}],
    authenticated_scripts => [qw{post.js post_relations.js}],
);

=head2 %inputs

What each callback in tCMS takes from the request, by the name of the callback.
C<query> is the query of a GET, and C<body> the form of a POST, each a HASH of
names to the JSON schema of each.  Either can be a CODE reference that returns
one, for what is not known until the routes are built.  C<open> says that the body can hold other fields
too, which a post type defines.  TCMS::build_routes() declares them for each
route of the callback, less what the route's data fixes and its path holds.  A
callback finds them in C<< $query->{input} >>.

=cut

my %text   = ( type => 'string' );
my %number = ( type => 'integer' );
my %texts  = ( type => 'array', items => { type => 'string' } );

# A page of posts: its search, its pagination, the jump to a month, which
# sends the year and month as well as the older it makes of them, a version of
# a post, RSS, and an embed.
my %page = (
    like => \%text,
    ( map { $_ => \%number } qw{page limit version} ),
    ( map { $_ => \%text } qw{older newer format embed nochrome year month} ),
);

my sub fields (@names) {
    return { map { $_ => \%text } @names };
}

our %inputs = (
    ( map { ( "Trog::Routes::HTML::$_" => { query => \%page } ) } qw{posts series users search} ),
    'Trog::Routes::HTML::login'          => { query => { to => \%text }, body => fields(qw{app to username password token display_name contact_email}) },
    'Trog::Routes::HTML::secrets_save'   => { body  => fields(qw{name secret}) },
    'Trog::Routes::HTML::secrets_forget' => { body  => fields(qw{name}) },
    'Trog::Routes::HTML::post_save'      => { body  => { to => \%text, tags => \%texts },                           open => 1 },
    'Trog::Routes::HTML::profile'        => { body  => fields(qw{to username password display_name contact_email}), open => 1 },
    'Trog::Routes::HTML::post_delete'    => { body  => fields(qw{id to}) },
    'Trog::Routes::HTML::config_save'    => {
        body => sub {
            fields(
                map {
                    map { $_->{name} }
                      @{ $_->{fields} }
                } @{ Trog::Config::schema() }
            );
        }
    },
    'Trog::Routes::HTML::themeclone'        => { body => fields(qw{theme newtheme}) },
    'Trog::Routes::HTML::do_resetpass'      => { body => fields(qw{username password}) },
    'Trog::Routes::HTML::do_change_request' => { body => { token => Trog::Utils::uuid_schema(), password => \%text } },

    # The page hands its query to /api/requests_per, so it takes what that does.
    'Trog::Routes::HTML::metrics' => {
        query => sub {
            return { map { $_->{name} => $_->{schema} } @{ $Trog::Routes::JSON::routes{'/api/requests_per'}{parameters} } };
        }
    },
    'Trog::Routes::HTML::sessions'          => { query => { limit => \%number, filter_user => \%text, filter_event => \%text } },
    'Trog::Routes::HTML::jobs'              => { query => { limit => \%number } },
    'Trog::Routes::HTML::jobs_retry'        => { body  => fields(qw{id}) },
    'Trog::Routes::HTML::guest_act'         => { body  => fields(qw{action guest hypervisor to}) },
    'Trog::Routes::HTML::guest_reprovision' => { body  => fields(qw{guest passphrase sudo totp remember to}) },
    'Trog::Routes::HTML::post_wizard_save'  => {
        body => {
            %{ fields(qw{name overwrite datasource description display title_placeholder body_form wrapper inc_post_title inc_post_tags inc_title_input inc_preview inc_visibility inc_acls inc_tags inc_aliases inc_attachments}) },
            map { $_ => \%texts } qw{param_name param_type param_label param_placeholder param_required param_relation_form param_relation_mode param_private param_indexed},
        },
    },
);

# Grab theme routes
my $themed    = 0;
my $theme_dir = Trog::Themes::get_dir();
if ($theme_dir) {

    my $theme_mod = "$theme_dir/routes.pm";
    if ( -f $theme_mod ) {    ## no critic (ProhibitFiletest_f) -- theme routes, else the default theme
                              # get_dir() is relative to the tCMS root, which require only searches from '.'.
        local @INC = ( '.', @INC );
        require $theme_mod;
        @routes{ keys(%Theme::routes) } = values(%Theme::routes);
        $themed = 1;
    }
    else {
        # Use the special "default" theme
        require Theme;
    }
}

# The answer to a request for an admin route from anyone but an admin: the
# login for a visitor, and 403 for a user who is not an admin.  Undef for an
# admin, who may go on.
my sub check_user_is_admin ($query) {
    return $query->{tpsgi}->see_also('/login') unless $query->{user};
    return $query->{tpsgi}->forbidden($query)  unless List::Util::any { $_ eq 'admin' } @{ $query->{user_acls} };
    return;
}

=head1 PRIMARY ROUTE

=head2 feedback_redirect($query, $to, $failure, $message)

Redirect to $to, carrying the outcome of a save so the destination page can put
it in the jsalert banner.

We redirect rather than rendering in place so that a save stays a
POST-redirect-GET -- refreshing the page the user lands on must not re-submit
the post.  That means the outcome has to travel in the URL, as there is nowhere
else to put it.

=cut

my sub feedback_redirect ( $query, $to, $failure, $message ) {
    my $cookie = feedback_cookie( $failure, $message );

    # Appended to what see_also() built rather than replacing it, so this still
    # logs and still redirects the way every other redirect in here does.
    my $response = $query->{tpsgi}->see_also($to);
    push( @{ $response->[1] }, 'Set-Cookie' => $cookie );

    return $response;
}

=head2 feedback_cookie($failure, $message)

The Set-Cookie which carries a save's outcome to the page it redirects to.

    my $cookie = feedback_cookie( $failure, $message );

=over 4

=item failure - Bool - true when the save failed

=item message - Str|Undef - the message for the banner

=back

A cookie because a redirect's own headers are gone by the time the destination
renders, and a cookie is the one header that survives the hop.  It used to be a
query parameter, which meant a save's message was in the URL: a validation error
carrying a Carp::Always stack trace built a URL of several thousand characters,
and tPSGI answered the redirect it had just issued with a 419.  The user was
shown neither the page nor the error.

Trimmed to one line, because the banner puts it in a JS string literal, and
capped at $feedback_max characters, because a cookie has a size limit of its own
and nothing a person needs to read is longer than that.  The whole of it is in
the log either way.

Returns Str, the value of a Set-Cookie header for the cookie C<tcmsfeedback>.

=cut

our $feedback_max = 512;

sub feedback_cookie ( $failure, $message ) {
    $message //= '';
    $message =~ s/\s*\n+\s*/; /g;
    $message =~ s/;\s*$//;
    $message = substr( $message, 0, $feedback_max - 3 ) . '...' if length($message) > $feedback_max;

    my $value = ( $failure ? 1 : 0 ) . ':' . URI::Escape::uri_escape($message);

    # HttpOnly because the banner is rendered server side and no script has any
    # business reading it; Max-Age because a message nobody collected should not
    # follow them around; Path=/ because the destination is wherever they were.
    return "tcmsfeedback=$value; Path=/; HttpOnly; SameSite=Lax; Max-Age=30";
}

=head2 absorb_feedback($query)

Turn the cookie that feedback_redirect() set back into the failure and message
the jsalert banner reads.

Done in index() rather than in each route, so that a save can hand feedback to
any destination that renders a page, whichever route ends up serving it.

=cut

my sub absorb_feedback ($query) {
    my ( $failure, $message ) = feedback_from_cookie( $query->{cookies} );
    return unless defined $failure;

    $query->{failure} = $failure;
    $query->{message} = $message || ( $failure ? 'Save failed.' : 'Saved.' );

    # A page showing a banner is not a page to cache: the banner is for the one
    # person who just saved something, and a static of it would be served to
    # everybody.  The query parameter form was accidentally safe here, since a
    # query string skips the render cache on its own; a cookie is not.
    $query->{nocache} = 1;

    # Read once.  Without this the banner reappears on every page until the
    # cookie expires.
    $query->{feedback_seen} = 1;

    # Nothing further to navigate to -- we are already there.  Without this the
    # banner's success branch would bounce us onwards.
    delete $query->{to};
    return;
}

=head2 feedback_from_cookie($cookies)

Pull a save's outcome back out of the cookie feedback_redirect set.

    my ( $failure, $message ) = feedback_from_cookie( $query->{cookies} );

=over 4

=item cookies - Str|Undef - the Cookie header of the request

=back

Returns a list of two: Int, 1 when the save failed and 0 when it did not, and
Str, the message.  Returns the empty list when the request has no such cookie,
or when its value is not valid.

=cut

sub feedback_from_cookie ($cookies) {
    return () unless $cookies;

    local $@;
    my $jar = eval { CGI::Cookie->parse($cookies) };
    return () unless ref $jar eq 'HASH' && $jar->{tcmsfeedback};

    my $value = $jar->{tcmsfeedback}->value // '';
    my ( $failure, $message ) = $value =~ m/^([01]):(.*)$/s;
    return () unless defined $failure;

    return ( int($failure), URI::Escape::uri_unescape($message) );
}

# media_urls() can already have made an asset path absolute.
my sub absolute_url ( $domain, $path ) {
    return $path if $path =~ m{^https?://};
    return "https://$domain/$path";
}

my sub build_social_meta ( $query, $title ) {    ## no critic (ProhibitSingleUseLexicalSubs) -- 55 lines, which would overcomplicate index()
    return ( undef, undef, undef ) unless $query->{social_meta} && $query->{route} && $query->{domain};

    my $default_tags = $Theme::default_tags;
    $default_tags .= ',' . join( ',', @{ $query->{primary_post}->{tags} } ) if $default_tags && $query->{primary_post}->{tags};

    my $primary_data = ref $query->{primary_post}{data} eq 'ARRAY' ? $query->{primary_post}{data}[0] : $query->{primary_post}{data};
    my $meta_desc    = $primary_data // $Theme::description // "tCMS Site";
    $meta_desc = Trog::Utils::strip_and_trunc($meta_desc) || '';

    my $meta_tags = '';
    my $card_type = 'summary';
    $card_type = 'featured_image' if $query->{primary_post} && $query->{primary_post}{is_image};
    $card_type = 'player'         if $query->{primary_post} && $query->{primary_post}{is_video};

    my $image = $Theme::default_image ? "https://$query->{domain}" . Trog::Themes::url_path( Trog::Themes::themed($Theme::default_image) ) : '';
    $image = absolute_url( $query->{domain}, $query->{primary_post}{preview} ) if $query->{primary_post} && $query->{primary_post}{preview};
    $image = absolute_url( $query->{domain}, $query->{primary_post}{href} )    if $query->{primary_post} && $query->{primary_post}{is_image};

    my $primary_route = "https://$query->{domain}/$query->{route}";
    $primary_route =~ s/[\/]+/\//g;

    my $display_name = $Theme::display_name || 'Another tCMS Site';

    my $extra_tags = '';

    my %sopts = (
        site        => '',
        image       => '',
        fb_app_id   => '',
        site_name   => $display_name,
        app_name    => $display_name,
        title       => $title,
        description => $meta_desc,
        url         => $primary_route,
    );
    $sopts{site}      = $Theme::twitter_account if $Theme::twitter_account;
    $sopts{image}     = $image                  if $image;
    $sopts{fb_app_id} = $Theme::fb_app_id       if $Theme::fb_app_id;
    if ( $query->{primary_post} && $query->{primary_post}{is_video} ) {
        $sopts{player} = absolute_url( $query->{domain}, $query->{primary_post}{href} );

        #XXX don't hardcode this
        $sopts{player_width}  = 1280;
        $sopts{player_height} = 720;
        $extra_tags .= "<meta property='og:video:type' content='$query->{primary_post}{content_type}' />\n";
    }
    my $social = HTML::SocialMeta->new(%sopts);
    $meta_tags = eval { $social->create($card_type) };
    $meta_tags =~ s/content="video"/content="video:other"/mg if $meta_tags;
    $meta_tags .= $extra_tags                                if $extra_tags;

    WARN("Theme misconfigured, social media tags will not be included: $@") if $theme_dir && !$meta_tags;
    return ( $default_tags, $meta_desc, $meta_tags );
}

my sub get_series ( $edit = 0 ) {    ## no critic (ProhibitSingleUseLexicalSubs) -- 13 lines, which would overcomplicate index()
    state $data;
    $data //= Trog::Data->new( Trog::Config::get() );

    my @series = $data->get(
        acls  => [qw{public}],
        tags  => [qw{topbar}],
        limit => 10,
        page  => 1,
    );
    @series = map { $_->{local_href} = "/post$_->{local_href}"; $_ } @series if $edit;
    return @series;
}

=head2 index($query, $content, $i_styles)

Implements the primary route used by all pages not behind auth.
Most subsequent functions simply pass content to this function.

    return Trog::Routes::HTML::index( $query, undef, [qw{post.css}] );

=over 4

=item query - HashRef - the request, and the data for the templates.  It reads
C<template>, the template of the content, which is the landing page when it is
not given; C<< input->{embed} >> and C<< input->{nochrome} >>; C<cookies>, for
the feedback of a save; C<user>; C<primary_post> and C<title>, for the title of
the page; and C<social_meta>, C<route> and C<domain>, for the tags of social
media.  It sets C<theme_dir>, and C<user_class> for a user.  Each other key goes
on to the template.

=item content - Str - the HTML of the content.  When it is false, index()
renders C<template> for it.

=item i_styles - ArrayRef[Str] - more stylesheets for the page.  It defaults to
none.

=back

Returns ArrayRef, the PSGI response of the page.  When the render of the
content returns a response rather than HTML, index() returns that response.

=cut

sub index ( $query, $content = '', $i_styles = [] ) {
    $query->{theme_dir} = Trog::Themes::td();
    my $in    = $query->{input} // {};
    my $embed = $in->{embed};

    absorb_feedback($query);

    my $to_render = $query->{template} // $landing_page;

    $content ||= Trog::Renderer->render( template => $to_render, data => $query, component => 1, contenttype => 'text/html' );
    return $content if ref $content eq "ARRAY";

    my @styles;
    unshift( @styles, qw{embed.css} ) if $embed;
    unshift( @styles, qw{screen.css structure.css} );
    push( @styles, @$i_styles );
    my @p_styles = qw{structure.css print.css};
    unshift( @p_styles, qw{embed.css} ) if $embed;

    my @series = get_series(0);

    my $title = $query->{primary_post}{title} // $query->{title} // $Theme::default_title // 'tCMS';

    # Handle link "unfurling" correctly
    my ( $default_tags, $meta_desc, $meta_tags ) = build_social_meta( $query, $title );

    #Do embed content
    my $tmpl = $embed ? 'embed.tx' : 'index.tx';

    # Grab the avatar class for the logged in user
    if ( $query->{user} ) {
        $query->{user_class} = Trog::Auth::username2classname( $query->{user} );
    }

    state $data;
    $data //= Trog::Data->new( Trog::Config::get() );

    my ( $search_lang, $search_help ) = search_language($query);

    # Consumed, so expire it: otherwise the banner reappears on every page the
    # reader visits until the cookie times out on its own.
    my %headers;
    %headers = ( 'Set-Cookie' => 'tcmsfeedback=; Path=/; HttpOnly; SameSite=Lax; Max-Age=0' ) if $query->{feedback_seen};

    return finish_render(
        $tmpl,
        {
            %$query,

            # What index.tx and embed.tx read that a route may leave unset.
            ( map { $_ => $query->{$_} } qw{author is_admin failure message to user user_class route secure_base} ),
            nochrome     => $in->{nochrome},
            search_lang  => $search_lang,
            search_help  => $search_help,
            search_route => $query->{search_route} // '/search',
            theme_dir    => Trog::Themes::td(),
            content      => $content,
            title        => $title,
            categories   => \@series,
            stylesheets  => \@styles,
            print_styles => \@p_styles,
            show_madeby  => $Theme::show_madeby ? 1 : 0,
            embed        => $embed              ? 1 : 0,
            embed_video  => $query->{primary_post}{is_video},
            default_tags => $default_tags,
            meta_desc    => $meta_desc,
            meta_tags    => $meta_tags,
        },
        %headers,
    );
}

my sub build_themed_styles ($styles) {
    my @styles = map { ( Trog::Themes::themed_style("$_") ) } @{ Trog::Utils::coerce_array($styles) };
    return \@styles;
}

=head1 NORMAL ROUTES

These are expected to either return a 200, or redirect to something which does.

=head2 setup($query)

One time setup page; should only display to the first user to visit the site which we presume to be the administrator.
It touches the file config/setup.

    my $response = Trog::Routes::HTML::setup($query);

=over 4

=item query - HashRef - the request.  Each key goes on to the template.

=back

Returns ArrayRef, the PSGI response of the setup page, with status 200.

=cut

sub setup ($query) {
    File::Touch::touch("config/setup");
    return Trog::Renderer->render(
        template => 'notconfigured.tx',
        data     => {
            %$query,
            title       => 'tCMS Requires Setup to Continue...',
            stylesheets => build_themed_styles( ['notconfigured.css'] ),
        },
        contenttype => 'text/html',
        code        => 200,
    );
}

=head2 totp($query)

Enable 2 factor auth via TOTP for the currently authenticated user.
It shows a page with a QR code & TOTP uri for pasting into your authenticator app of choice.

    my $response = Trog::Routes::HTML::totp($query);

=over 4

=item query - HashRef - the request.  It reads C<user>, the user to enroll,
and C<domain>, the issuer of the TOTP.  It sets C<failure> to -1 when it is not
set.

=back

Every user has to enroll, so this is where a login without one lands and the only
page it can reach until it has one.  Showing the same enrollment again is the
point rather than a fallback: a user who lost their authenticator scans it again
and is back where they were.

Returns ArrayRef, the PSGI response of the page.

=cut

sub totp ($query) {
    my $active_user = $query->{user};
    my $domain      = $query->{domain};
    $query->{failure} //= -1;
    my ( $uri, $qr, $failure, $message, $totp ) = Trog::Auth::totp( $active_user, $domain );

    my $now_tm     = time;
    my $now_string = strftime( "%a %b %e T%H:%M:%SZ %Y", gmtime($now_tm) );
    return Trog::Routes::HTML::index(
        {
            title     => 'Enable TOTP 2-Factor Auth',
            theme_dir => Trog::Themes::td(),
            uri       => $uri,
            qr        => $qr,
            failure   => $failure,
            message   => $message,
            template  => 'totp.tx',
            is_admin  => 1,
            cur_code  => $totp->expected_totp_code($now_tm),
            timestamp => $now_string,
            %$query,
        },
        undef,
        [qw{post.css}],
    );
}

my sub setup_initial_db ( $dat, $user, $display_name, $contact_email ) {    ## no critic (ProhibitSingleUseLexicalSubs) -- 72 lines, which would overcomplicate login()
    $dat->add(
        {
            "aclname"    => "series",
            "acls"       => [],
            "callback"   => "Trog::Routes::HTML::series",
            method       => 'GET',
            "data"       => "Series",
            "href"       => "/series",
            "local_href" => "/series",
            "preview"    => "/img/sys/testpattern.jpg",
            "tags"       => [qw{series topbar}],
            visibility   => 'public',
            "title"      => "Series",
            user         => $user,
            form         => 'series.tx',
            child_form   => 'series.tx',
            aliases      => [],
        },
        {
            "aclname"    => "about",
            "acls"       => [],
            "callback"   => "Trog::Routes::HTML::series",
            method       => 'GET',
            "data"       => "About",
            "href"       => "/about",
            "local_href" => "/about",
            "preview"    => "/img/sys/testpattern.jpg",
            "tags"       => [qw{series topbar public}],
            visibility   => 'public',
            "title"      => "About",
            user         => $user,
            form         => 'series.tx',
            child_form   => 'profile.tx',
            aliases      => [],
        },
        {
            "aclname"      => "config",
            acls           => [],
            "callback"     => "Trog::Routes::HTML::config",
            'method'       => 'GET',
            "content_type" => "text/html",
            "data"         => "Config",
            "href"         => "/config",
            "local_href"   => "/config",
            "preview"      => "/img/sys/testpattern.jpg",
            "tags"         => [qw{admin}],
            visibility     => 'private',
            "title"        => "Configure tCMS",
            user           => $user,
            aliases        => [],
        },
        {
            title         => $display_name,
            data          => 'Default user',
            preview       => '/img/avatar/humm.gif',
            wallpaper     => '/img/sys/testpattern.jpg',
            tags          => ['about'],
            visibility    => 'public',
            acls          => ['admin'],
            local_href    => "/users/$display_name",
            display_name  => $display_name,
            contact_email => $contact_email,
            callback      => "Trog::Routes::HTML::users",
            method        => 'GET',
            user          => $user,
            form          => 'profile.tx',
            aliases       => [],
        },
    );
    return 1;
}

=head2 login($query)

Sets the user cookie if the provided user exists, or sets up the user as an admin with the provided credentials in the event that no users exist.

    my $response = Trog::Routes::HTML::login($query);

=over 4

=item query - HashRef - the request.  It reads C<user>, C<to>, C<route>,
C<ip> and C<scheme>, and these keys of C<input>: C<username>, C<password>,
C<token> (the TOTP code), and C<display_name> and C<contact_email> for the
first user.

=back

A user who is logged in already goes to /config.  A user who logs in and has
no TOTP yet goes to /totp.

Returns ArrayRef, a PSGI response: the login page with status 200, which sets
the cookie C<tcmslogin> when the login succeeds, or a redirect to /config.

=cut

sub login ($query) {

    # Note to future me -- this user value is overwritten explicitly in server.psgi.
    # If that ever changes, you will die
    #
    # A user who is logged in already followed the login link on purpose: every
    # page of the public host shows it, since that host never knows who asks.
    if ( $query->{user} ) {
        DEBUG("Login by $query->{user}, who is logged in already, redirecting to /config");
        return $query->{tpsgi}->see_also('/config');
    }
    $query->{to} //= $query->{route};
    $query->{to} = '/config' if List::Util::any { $query->{to} eq $_ } qw{/login /logout};

    #Check and see if we have no users.  If so we will just accept whatever creds are passed.
    my $hasusers = -f "config/has_users";               ## no critic (ProhibitFiletest_f) -- a flag file, only ever touched
    my $btnmsg   = $hasusers ? "Log In" : "Register";

    my $headers;
    my $in = $query->{input};
    if ( $in->{username} && $in->{password} ) {
        if ( !$hasusers ) {

            # Make the first user
            Trog::Auth::useradd( $in->{username}, $in->{display_name}, $in->{password}, ['admin'], $in->{contact_email} );

            # Add a stub user page and the initial series.
            my $dat = Trog::Data->new( Trog::Config::get() );
            setup_initial_db( $dat, $in->{username}, $in->{display_name}, $in->{contact_email} );

            # Ensure we stop registering new users
            File::Touch::touch("config/has_users");
        }

        $query->{failed} = 1;
        my $cookie = Trog::Auth::mksession( $in->{username}, $in->{password}, $in->{token}, $query->{ip} // '' );
        if ($cookie) {

            # A login is how you get to enrol, since the QR is not something to
            # hand out to whoever asks for it -- so a user with no enrolment yet
            # gets a session and goes straight there rather than where they were
            # headed.  The dispatcher keeps them there until they have one.
            $query->{to} = '/totp' unless Trog::Auth::has_totp( $in->{username} );

            # TODO secure / sameSite cookie to kill csrf, maybe do rememberme with Expires=~0
            my $secure = '';
            $secure  = '; Secure' if $query->{scheme} eq 'https';
            $headers = {
                "Set-Cookie" => "tcmslogin=$cookie; HttpOnly; SameSite=Strict$secure",
            };
            $query->{failed} = 0;
        }
    }

    $query->{failed} //= -1;
    return Trog::Renderer->render(
        template => 'login.tx',
        data     => {
            %$query,
            title       => 'tCMS 2 ~ Login',
            to          => $query->{to},
            failure     => int( $query->{failed} ),
            message     => int( $query->{failed} ) < 1 ? "Login Successful, Redirecting..." : "Login Failed.",
            btnmsg      => $btnmsg,
            stylesheets => build_themed_styles( [qw{structure.css screen.css login.css}] ),
            has_users   => $hasusers,
        },
        headers     => $headers,
        contenttype => 'text/html',
        code        => 200,
        nocache     => $query->{nocache},
    );
}

=head2 logout($query)

Deletes your users' session and opens the index.

    my $response = Trog::Routes::HTML::logout($query);

=over 4

=item query - HashRef - the request.  It reads C<user> and C<ip>, and deletes
C<user>.

=back

Returns ArrayRef, the PSGI response of index().

=cut

sub logout ($query) {
    Trog::Auth::killsession( $query->{user}, $query->{ip} // '' ) if $query->{user};
    delete $query->{user};
    return Trog::Routes::HTML::index($query);
}

my sub get_themes {
    my $dir = 'www/themes';
    return [] unless -e $dir;
    return [ map { local ($_) = $_; $_->basename } grep { local ($_) = $_; $_->is_dir } Path::Tiny::path($dir)->children(qr/\A[^.]/) ];
}

=head2 config($query)

Renders the configuration page, or redirects you back to the login page.
A user who is not an admin gets 403.

    my $response = Trog::Routes::HTML::config($query);

=over 4

=item query - HashRef - the request.  It reads C<user> and C<user_acls>, and
C<message>, C<failure> and C<scheme> for the page.  C<failure> defaults to -1.
Each other key goes on to the template.  It defaults to an empty HashRef.

=back

Returns ArrayRef, a PSGI response: the configuration page, a redirect to
/login, or 403.

=cut

sub config ( $query = {} ) {
    if ( my $denied = check_user_is_admin($query) ) { return $denied }

    $query->{failure} //= -1;

    return Trog::Routes::HTML::index(
        {
            title           => 'Configure tCMS',
            theme_dir       => Trog::Themes::td(),
            stylesheets     => [qw{config.css}],
            themes          => get_themes() || [],
            config_sections => config_sections(),
            updates         => Trog::Updates::summary(),
            message         => $query->{message},
            failure         => $query->{failure},
            to              => '/config',
            scheme          => $query->{scheme},
            is_admin        => 1,
            template        => 'config.tx',
            %$query,
        },
        undef,
        [qw{config.css}],
    );
}

# The settings which are a choice among what this instance actually has
# installed rather than free text.  default.cfg can say a key exists, but not
# that it has to be one of the themes on disk, so that part lives here.
my sub share_list ($file) {
    return [ grep { $_ ne '' } Path::Tiny::path("share/$file")->lines_utf8( { chomp => 1 } ) ];
}

my %config_choices = (
    'general.theme'       => sub { return [ '', @{ get_themes() || [] } ] },
    'transcribe.model'    => sub { return share_list('whisper-models.txt') },
    'transcribe.language' => sub { return [ '', @{ share_list('whisper-languages.txt') } ] },
    'general.data_model'  => sub {
        foreach my $incdir (@INC) {
            my $dir = "$incdir/Trog/Data";
            next unless -d $dir;
            return [ map { local ($_) = $_; $_->basename('.pm') } grep { -f } Path::Tiny::path($dir)->children(qr/[.]pm\z/) ];    ## no critic (ProhibitFiletest_f) -- building a menu of module names
        }
        die "Could not find tCMS data modules!  Is tCMS in \@INC?";
    },
);

# What a menu of %config_choices calls its empty value, where 'default' is not
# what the empty value does.
my %config_empty_label = ( 'transcribe.language' => 'autodetect' );

my sub config_title ($name) {
    $name =~ s/[_-]/ /g;
    return join( ' ', map { ucfirst } split( ' ', $name ) );
}

=head2 config_sections()

The configuration editor's form, one entry per section of share/default.cfg,
each holding the fields that section describes:

    my $sections = Trog::Routes::HTML::config_sections();

    { section => 'general', title => 'General', fields => [ { name, key, title, comment, value, options, multiline } ] }

Fields carry the value this instance is running with, defaulting to what
default.cfg ships.  A field with 'options' renders as a menu, one with
'multiline' as a textarea -- a list of embed sources is not something to edit
through a one line input.

Returns ArrayRef[HashRef], the sections, in the order of the schema.

=cut

sub config_sections {
    my %configured = Trog::Config::get()->vars();

    my @sections;
    foreach my $section ( @{ Trog::Config::schema() } ) {
        my @fields;
        foreach my $field ( @{ $section->{fields} } ) {

            # A setting never configured takes the default, but one set to nothing
            # stays empty, or the editor would quietly restore the default to
            # anyone who cleared it.  XXX ACHTUNG config::simple's param() answers
            # a key which does not exist with a multi element array, so vars() is
            # what tells the two apart.  A key holding commas is an arrayref too.
            my $name = $field->{name};
            my $value =
               !exists $configured{$name}         ? $field->{default}
              : ref $configured{$name} eq 'ARRAY' ? join( ', ', @{ $configured{$name} } )
              : ref $configured{$name}            ? ''
              :                                     $configured{$name} // '';

            my %rendered = (
                %$field,
                title => config_title( $field->{key} ),
                value => $value,
            );

            if ( my $choices = $config_choices{ $field->{name} } ) {
                $rendered{options} = [
                    map {
                        {
                            value    => $_,
                            label    => $_           ? $_ : ( $config_empty_label{ $field->{name} } // 'default' ),
                            selected => $_ eq $value ? 1  : 0,
                        }
                    } @{ $choices->() }
                ];
            }
            else {
                # Long values (an embed allowlist, a list of paths) are miserable
                # to edit in a box you can only see the end of.
                $rendered{multiline} = length($value) > 60 ? 1 : 0;
            }

            push( @fields, \%rendered );
        }
        push(
            @sections,
            {
                section => $section->{section},
                title   => config_title( $section->{section} ),
                fields  => \@fields,
            }
        );
    }
    return \@sections;
}

my sub stamp ($epoch) {
    my @t = localtime($epoch);
    return sprintf( '%04d-%02d-%02d %02d:%02d', $t[5] + 1900, $t[4] + 1, $t[3], $t[2], $t[1] );
}

=head2 secrets($query)

Implements /secrets, where a user manages what tCMS remembers on their behalf.
secrets() shows the page, secrets_save() stores a secret, and secrets_forget()
deletes one.

These are passwords that are not tCMS's -- the KeePass passphrase a provisioning
recipe's secret: values are behind, to begin with.  Storing one means the next
thing that needs it asks for a TOTP code instead, which is a thing you have on
you rather than a thing you have to have written down somewhere.

Everything here is that user's own.  There is no route by which one person's
secrets are listed, opened or deleted by another, admin included: the username
is taken from the session and never from the request, and it is bound into the
ciphertext, so a row is not readable as anybody but its owner.

Nothing ever renders a value back.  A secret you can read off a screen is one
you did not need us to keep -- if they have forgotten it, the answer is to
replace it, not to be shown it.

    my $response = Trog::Routes::HTML::secrets($query);

=over 4

=item query - HashRef - the request.  It reads C<user>, whose secrets it
lists, and C<failure>, which defaults to -1.  Each other key goes on to the
template.

=back

Returns ArrayRef, the PSGI response of the page.  It shows when each secret was
stored and last used, and never its value.

=cut

sub secrets ($query) {
    require Trog::Vault;

    my @secrets = map {
        my $secret = {%$_};
        $secret->{stored} = stamp( $secret->{created} );
        $secret->{used}   = $secret->{last_used} ? stamp( $secret->{last_used} ) : 'never';
        $secret
    } @{ Trog::Vault::list( $query->{user} ) };

    return Trog::Routes::HTML::index(
        {
            title       => 'Stored Secrets',
            theme_dir   => Trog::Themes::td(),
            template    => 'secrets.tx',
            is_admin    => 1,
            stylesheets => [qw{config.css}],
            secrets     => \@secrets,
            has_vault   => Trog::Vault::has_key(),
            failure     => $query->{failure} // -1,
            %$query,
        },
        undef,
        [qw{config.css}],
    );
}

=head2 secrets_save($query)

Stores a secret of the user, encrypted, under a name.

    my $response = Trog::Routes::HTML::secrets_save($query);

=over 4

=item query - HashRef - the request.  It reads C<user>, the owner, and these
keys of C<input>: C<name>, the name of the secret, and C<secret>, its value.
It deletes C<< input->{secret} >>.

=back

Returns ArrayRef, a PSGI response that redirects to /secrets, with the outcome
in the feedback cookie.

=cut

sub secrets_save ($query) {
    require Trog::Vault;

    my ( $ok, $message ) = Trog::Vault::set( $query->{user}, $query->{input}{name} // '', $query->{input}{secret} // '' );

    # This hash is cloned, logged around and handed to renderers.
    delete $query->{input}{secret};

    return feedback_redirect( $query, '/secrets', $ok ? 0 : 1, $message );
}

=head2 secrets_forget($query)

Deletes a secret of the user.

    my $response = Trog::Routes::HTML::secrets_forget($query);

=over 4

=item query - HashRef - the request.  It reads C<user>, the owner, and
C<< input->{name} >>, the name of the secret.

=back

Returns ArrayRef, a PSGI response that redirects to /secrets, with the outcome
in the feedback cookie.  The outcome is a failure when nothing was stored under
the name.

=cut

sub secrets_forget ($query) {
    require Trog::Vault;

    my $name = $query->{input}{name} // '';
    my $gone = Trog::Vault::forget( $query->{user}, $name );

    return feedback_redirect( $query, '/secrets', $gone ? 0 : 1, $gone ? "'$name' forgotten" : "there was nothing stored as '$name'" );
}

=head2 resetpass($query)

Implements the page where a user asks for a reset of their authentication
details.  do_resetpass() takes its form.

    my $response = Trog::Routes::HTML::resetpass($query);

=over 4

=item query - HashRef - the request.  It reads C<user_acls>, to see whether
the user is an admin, and C<message>, C<failure> and C<scheme> for the page.
C<failure> defaults to -1.  Each other key goes on to the template.

=back

Returns ArrayRef, the PSGI response of the page.

=cut

sub resetpass ($query) {
    $query->{failure} //= -1;

    my $is_admin = grep { $_ eq 'admin' } @{ $query->{user_acls} };

    return Trog::Routes::HTML::index(
        {
            title       => 'Request Authentication Resets',
            theme_dir   => Trog::Themes::td(),
            stylesheets => [qw{config.css}],
            message     => $query->{message},
            failure     => $query->{failure},
            scheme      => $query->{scheme},
            template    => 'resetpass.tx',
            is_admin    => $is_admin,
            %$query,
        },
        undef,
        [qw{config.css}],
    );
}

=head2 do_resetpass($query)

Routes for user service of their authentication details.

do_resetpass lets a logged-in user set their own password, and an admin set the
password of anybody.  A request without a login only sends the user an email,
whose link leads to change_request_form.  Such a request cannot carry the new
password, so whoever asks for a reset cannot choose it.

There is no route here for turning TOTP off.  Everybody has it, and losing an
authenticator is not a reason to stop having a second factor -- bin/totp reads a
user their existing enrollment back out of band, which is the same enrollment
rather than a new one.

    my $response = Trog::Routes::HTML::do_resetpass($query);

=over 4

=item query - HashRef - the request.  It reads C<user> and C<user_acls>; these
keys of C<input>: C<username>, the user to reset, and C<password>, the new
password, which only a request with a login can set; and C<domain> and
C<scheme>, for the email and its link.

=back

Returns ArrayRef, a PSGI response: a redirect to /processed when it set the
password or sent the email; 403 when the user does not exist, when a user who
is not an admin names another user, or when a request without a login names a
user who has a session; and 400 when no password was given.

Dies when it cannot store the change request.

=cut

sub do_resetpass ($query) {
    my $user = $query->{input}{username};

    # User Does not exist
    return $query->{tpsgi}->forbidden($query) if !Trog::Auth::user_exists($user);

    if ( $query->{user} ) {
        my $is_admin = List::Util::any { $_ eq 'admin' } @{ $query->{user_acls} };
        return $query->{tpsgi}->forbidden($query)                         unless $user eq $query->{user} || $is_admin;
        return $query->{tpsgi}->badrequest( $query, 'No password given' ) unless Trog::Auth::reset_password( $user, $query->{input}{password} );
        return $query->{tpsgi}->see_also("/processed");
    }

    # User exists, but is not logged in this session
    return $query->{tpsgi}->forbidden($query) if Trog::Auth::user_has_session($user);

    my $token = Trog::Utils::uuid();
    my $res   = Trog::Auth::add_change_request( type => 'reset_pass', user => $user, token => $token );
    die "Could not add auth change request!" unless $res;

    Trog::Email::contact(
        $user,
        "root\@$query->{domain}",
        "$query->{domain}: Password reset URL for $user",
        { uri => "$query->{scheme}://$query->{domain}/auth_change_request/$token", template => 'password_reset.tx' }
    );
    return $query->{tpsgi}->see_also("/processed");
}

=head2 change_request_form($query)

The page that the link in a reset email leads to: a form for the new password.
It changes nothing, so a GET of the link by a mail scanner does no harm.

    my $response = Trog::Routes::HTML::change_request_form($query);

=over 4

=item query - HashRef - the request.  It reads C<< input->{token} >>, the token
of the change request, and puts it in the form.  Each other key goes on to the
template.

=back

Returns ArrayRef, the PSGI response of the page.

=cut

sub change_request_form ($query) {
    return Trog::Routes::HTML::index(
        {
            %$query,
            title       => 'Choose a New Password',
            theme_dir   => Trog::Themes::td(),
            stylesheets => [qw{config.css}],
            template    => 'change_request.tx',
            token       => $query->{input}{token},
        },
        undef,
        [qw{config.css}],
    );
}

=head2 do_change_request($query)

Takes the form of change_request_form, and sets the new password if the token
is one that has not been spent.  The response does not hold the password.

    my $response = Trog::Routes::HTML::do_change_request($query);

=over 4

=item query - HashRef - the request.  It reads these keys of C<input>:
C<token>, the token of the change request, and C<password>, the new password.

=back

Returns ArrayRef, a PSGI response: a redirect to /processed, or 403 when the
token is spent or unknown.

=cut

sub do_change_request ($query) {
    my $done = Trog::Auth::process_change_request( $query->{input}{token}, $query->{input}{password} );
    return $query->{tpsgi}->forbidden($query) unless $done;
    return $query->{tpsgi}->see_also("/processed");
}

=head2 get_datasources()

Every Trog::DataSource::* module on disk.

    my $datasources = Trog::Routes::HTML::get_datasources();

The wizard offers these as somewhere other than the datastore for a post type
to get its posts from, and post_wizard_save checks a submitted one against this
list -- the name ends up in a sidecar and is later require()d, so it has to be
something we found rather than something we were told.

Returns ArrayRef[Str], the names of the modules, sorted, each once.

=cut

sub get_datasources {
    my %found;
    foreach my $incdir (@INC) {
        my $dir = "$incdir/Trog/DataSource";
        next unless -d $dir;
        my @modules = eval {
            grep { -f } Path::Tiny::path($dir)->children(qr/[.]pm\z/);    ## no critic (ProhibitFiletest_f) -- building an allowlist of names
        } or next;
        foreach my $module (@modules) { $found{ "Trog::DataSource::" . $module->basename('.pm') } = 1 }
    }
    return [ sort keys(%found) ];
}

=head2 datasource_editable($module)

Whether a post type backed by $module should be given an editor.

A datasource says so with an EDITABLE method.  One that does not say is
assumed editable, since that is what a post type is unless it has a reason not
to be.

    if ( !Trog::Routes::HTML::datasource_editable($datasource) ) { ... }

=over 4

=item module - Str|Undef - the name of a Trog::DataSource module

=back

Returns Bool, 1 or 0.  It is 1 when $module is false, when it does not load, or
when it has no EDITABLE method.

=cut

sub datasource_editable ($module) {
    return 1 unless $module;
    return 1 unless Trog::DataSource::load($module);
    return 1 unless $module->can('EDITABLE');
    return $module->EDITABLE ? 1 : 0;
}

=head2 config_save($query)

Implements /config/save route.  Saves the configuration to config/main.cfg.

Only the keys share/default.cfg describes are saved, so a form which posts
something the defaults never heard of writes nothing -- the schema is what is
editable, not whatever turned up in the request.

    my $response = Trog::Routes::HTML::config_save($query);

=over 4

=item query - HashRef - the request.  It reads C<user> and C<user_acls>,
C<tpsgi>, to restart the workers, and C<input>, the settings by their full
'section.key' name.  It sets C<failure> and C<message>.

=back

Returns ArrayRef, a PSGI response: the configuration page of config(), with
the outcome, or the response of a request that is not from an admin.

=cut

sub config_save ($query) {
    if ( my $denied = check_user_is_admin($query) ) { return $denied }

    my $conf = Trog::Config::get();
    config_apply( $conf, $query->{input} );

    $query->{failure} = 1;
    $query->{message} = "Failed to save configuration!";
    if ( $conf->write($Trog::Config::home_cfg) ) {
        $query->{failure} = 0;
        $query->{message} = "Configuration updated succesfully.";
    }

    #We need to reap the children with outdated configuration.
    $query->{tpsgi}->signal_restart_parent();

    return config($query);
}

=head2 config_apply($conf, $input)

Copy whatever settings the form posted onto $conf, keyed by their full
'section.key' name.  $input is the input of the request.

    config_apply( $conf, $query->{input} );

=over 4

=item conf - Config::Simple - the configuration to change

=item input - HashRef - the input of the request.  A value can be a Str, or an
ArrayRef of them, of which the last one counts.

=back

The schema is the allowlist: a request naming something share/default.cfg does
not describe writes nothing, so a stray form field cannot invent configuration.
Values are taken as posted, empty string included -- clearing a setting is how
you go back to having none.

Returns nothing.  It does not write $conf to disk.

=cut

sub config_apply ( $conf, $input ) {
    foreach my $section ( @{ Trog::Config::schema() } ) {
        foreach my $field ( @{ $section->{fields} } ) {
            my $value = $input->{ $field->{name} };
            next unless defined $value;

            # Duplicate inputs arrive as an array; the last one wins, same as
            # the browser's own idea of which field you filled in last.
            $value = $value->[-1] if ref $value eq 'ARRAY';
            next                  if ref $value;

            $conf->param( $field->{name}, $value );
        }
    }
    return;
}

=head2 updates_check($query)

Implements the /config/updates/check route.  Queues a check of the commits
that the site runs, as C<enqueue_check()> of L<Trog::Updates> does, and goes back to
/config.

    my $response = Trog::Routes::HTML::updates_check($query);

=over 4

=item query - HashRef - the request.  It reads C<user> and C<user_acls>, to
see whether the user is an admin, and C<tpsgi>.

=back

Returns ArrayRef, a PSGI response: a redirect to /config, or the response of a
request that is not from an admin.

=cut

sub updates_check ($query) {
    if ( my $denied = check_user_is_admin($query) ) { return $denied }

    Trog::Updates::enqueue_check();
    return $query->{tpsgi}->see_also('/config');
}

=head2 updates_pull($query)

Implements the /config/updates/pull route.  Queues an update of the checkout
named in C<checkout>, as C<enqueue_update()> of L<Trog::Updates> does, and goes back
to /config.  For a name that is not a checkout, it shows /config with the
reason.

    my $response = Trog::Routes::HTML::updates_pull($query);

=over 4

=item query - HashRef - the request.  It reads C<user> and C<user_acls>, to
see whether the user is an admin, C<tpsgi>, and C<checkout>, the name of the
checkout, a Str or an ArrayRef of which the last one counts.  It reads
C<checkout> from the top of $query, not from C<input>.

=back

Returns ArrayRef, a PSGI response: a redirect to /config, the configuration
page with the reason when the update cannot be queued, or the response of a
request that is not from an admin.

=cut

sub updates_pull ($query) {
    if ( my $denied = check_user_is_admin($query) ) { return $denied }

    my $name = $query->{checkout};
    $name = $name->[-1] if ref $name eq 'ARRAY';
    return config( { %$query, failure => 1, message => Trog::Updates::reason($@) } ) unless eval { Trog::Updates::enqueue_update($name); 1 };
    return $query->{tpsgi}->see_also('/config');
}

=head2 themeclone($query)

Clone a theme by copying a directory under www/themes.

    my $response = Trog::Routes::HTML::themeclone($query);

=over 4

=item query - HashRef - the request.  It reads C<user> and C<user_acls>, to
see whether the user is an admin, C<tpsgi>, and these keys of C<input>:
C<theme>, the theme to copy, and C<newtheme>, the name of the copy.  It sets
C<failure> and C<message>.

=back

Returns ArrayRef, a PSGI response: a redirect to /config, or the response of a
request that is not from an admin.  The redirect does not carry the outcome.

=cut

sub themeclone ($query) {
    if ( my $denied = check_user_is_admin($query) ) { return $denied }

    my ( $theme, $newtheme ) = @{ $query->{input} }{qw{theme newtheme}};

    my $themedir = 'www/themes';

    $query->{failure} = 1;
    $query->{message} = "Failed to clone theme '$theme' as '$newtheme'!";
    require File::Copy::Recursive;
    if ( $theme && $newtheme && File::Copy::Recursive::dircopy( "$themedir/$theme", "$themedir/$newtheme" ) ) {
        $query->{failure} = 0;
        $query->{message} = "Successfully cloned theme '$theme' as '$newtheme'.";
    }
    return $query->{tpsgi}->see_also('/config');
}

=head2 post_save($qq)

Saves posts submitted via the /post pages.  The post is the input of the
request, by the user who is logged in.  It drops C<acls> and C<to> of the
input, and makes the method GET.  It then clears the cached renders, and
restarts the workers, so that they load the new routes.

    my $response = Trog::Routes::HTML::post_save($query);

=over 4

=item C<$qq> - HashRef - the request.  It reads C<user> and C<user_acls>, to see
whether the user is an admin, C<tpsgi>, C<to>, the path to go back to, under
/secure, and C<input>, the fields of the post.  C<< input->{tags} >> and
C<< input->{attachments} >> can each be a Str or an ArrayRef.
C<< input->{data} >> becomes an ArrayRef when C<< input->{data_is_array} >> is
true.

=back

Returns ArrayRef, a PSGI response that redirects to C<to> under /secure, with
the outcome in the feedback cookie, or the response of a request that is not
from an admin.  A post that fails validation is not saved, and the feedback
holds the errors.

=cut

sub post_save ($qq) {
    if ( my $denied = check_user_is_admin($qq) ) { return $denied }

    # What the form sent, by whoever is logged in.
    my $query = { %{ clone( $qq->{input} ) }, user => $qq->{user} };

    my $to = $qq->{to} // '';
    delete $query->{to};

    $query->{tags} = Trog::Utils::coerce_array( $query->{tags} );

    # Support data with multiple pages like presentations
    $query->{data}        = Trog::Utils::coerce_array( $query->{data} ) if $query->{data_is_array};
    $query->{attachments} = Trog::Utils::coerce_array( $query->{attachments} );

    delete $query->{acls};

    # Ensure there are no null tags
    @{ $query->{tags} } = grep { defined $_ } @{ $query->{tags} };

    # Posts will always be GET
    $query->{method} = 'GET';

    state $data;
    $data //= Trog::Data->new( Trog::Config::get() );

    # A post that doesn't match its type's schema is the user's mistake, not a
    # server error, so hand the validation errors back rather than dying.
    local $@;
    eval { $data->add($query); 1 } or do {
        my @errors = Ref::Util::is_arrayref($@) ? @{$@} : ($@);
        my $why    = "Post failed validation:\n" . join( "\n", map { short_error($_) } @errors );

        # The full detail goes to the log; the user gets it in the banner on
        # the page they came from, rather than a dead-end 400.
        WARN("Rejected post from $qq->{user}: $why");
        return feedback_redirect( $qq, '/secure' . $to, 1, $why );
    };

    # Instruct tpsgi to invalidate the cached render.
    $qq->{tpsgi}->add_post_close_callback(
        sub {
            # XXX there is not a great way to find what needs to be re-rendered because posts can include other posts.
            # As such we just have to nuke all the .html renders.
            $qq->{tpsgi}->invalidate_renders('html');
        }
    );

    # Force a reload of the routing table
    $qq->{tpsgi}->signal_restart_parent();

    return feedback_redirect( $qq, '/secure' . $to, 0, "Saved post '$query->{title}'." );
}

=head2 profile($query)

Saves / updates new users.  It changes the user in the auth database when the
username, the password, the contact email or the display name changed, and
then saves the profile post with post_save().

    my $response = Trog::Routes::HTML::profile($query);

=over 4

=item query - HashRef - the request.  It reads C<user> and C<user_acls>, to
see whether the user is an admin, C<tpsgi>, and C<input>: C<username>,
C<password>, C<display_name> and C<contact_email>, and each other field of the
profile post.

=back

Returns ArrayRef, a PSGI response: that of post_save(), 400 with the errors
when the profile post is not valid, or the response of a request that is not
from an admin.

=cut

sub profile ($query) {
    if ( my $denied = check_user_is_admin($query) ) { return $denied }

    # Find the user's post and edit it
    state $data;
    $data //= Trog::Data->new( Trog::Config::get() );

    my @userposts = $data->get( tags => ['about'], acls => [qw{admin}] );

    # Users are always self-authored, you see
    my %post     = %{ $query->{input} };
    my $username = delete $post{username} // '';
    my $password = delete $post{password};

    my $user_obj = List::Util::first { ( $_->{user} || '' ) eq $username } @userposts;

    my $changed =
         $username ne ( $user_obj->{user} // '' )
      || $password
      || ( $post{contact_email} // '' ) ne ( $user_obj->{contact_email} // '' )
      || ( $post{display_name}  // '' ) ne ( $user_obj->{display_name}  // '' );

    my %merged = (
        %$user_obj,
        %post,

        # Use the display name as the title
        title => $post{display_name},
        $post{display_name} ? ( local_href => "/users/$post{display_name}" ) : ( local_href => $user_obj->{local_href} ),
    );

    # Validate before touching the auth database, not after.  useradd() does an
    # INSERT OR REPLACE on the user row, which cascades to the session table and
    # logs the user straight out -- doing that and *then* rejecting the post
    # leaves the credentials disagreeing with the profile post they came from.
    my @errors = Trog::DataModule::validate( clone( \%merged ) );
    if (@errors) {
        my $why = "Post failed validation:\n" . join( "\n", @errors );
        WARN("Rejected profile update from $username: $why");
        return $query->{tpsgi}->badrequest( $query, $why );
    }

    if ($changed) {
        my $for_user = Trog::Auth::acls4user($username);

        #TODO support non-admin users
        my @acls = @$for_user ? @$for_user : qw{admin};
        Trog::Auth::useradd( $username, $merged{display_name}, $password, \@acls, $merged{contact_email} );
    }

    return post_save( { %$query, user => $username, input => \%merged } );
}

=head2 post_delete($query)

Deletes a post.

    my $response = Trog::Routes::HTML::post_delete($query);

=over 4

=item query - HashRef - the request.  It reads C<user> and C<user_acls>, to
see whether the user is an admin, C<tpsgi>, C<input>, the post to delete, by
its C<id>, and C<to>, the path to go to afterwards.

=back

Returns ArrayRef, a PSGI response: a redirect to C<to>, or the response of a
request that is not from an admin.

Dies when the data model cannot delete the post.

=cut

sub post_delete ($query) {
    if ( my $denied = check_user_is_admin($query) ) { return $denied }

    state $data;
    $data //= Trog::Data->new( Trog::Config::get() );

    $data->delete( $query->{input} ) and die "Could not delete post";
    return $query->{tpsgi}->see_also( $query->{to} );
}

# Anything a type needs computed rather than merely fetched.  The sub is named
# in the sidecar, so validate it the same way a post's own callback field is --
# a sidecar naming an arbitrary sub is a privilege question, not a typo.
my sub enrich_callback ( $post, $query ) {    ## no critic (ProhibitSingleUseLexicalSubs) -- 33 lines, which would overcomplicate enrich_posts()
    my $meta = Trog::DataModule::type_meta_for( $post->{form} );
    my $sub  = $meta->{'x-tcms-post-type'}{enrich};
    return if !$sub || ref $sub;

    my ($modname) = $sub =~ m/^([\w:]+)::\w+$/;
    if ( !$modname || !Module::Runtime::is_module_name($modname) ) {
        WARN("Post type '$post->{form}' declares a malformed enrich sub '$sub'");
        return;
    }

    local $@;
    eval { Module::Runtime::require_module($modname); 1 } or do {
        WARN("Post type '$post->{form}' declares enrich sub '$sub', but $modname will not load: $@");
        return;
    };

    no strict 'refs';
    if ( !defined &{$sub} ) {
        WARN("Post type '$post->{form}' declares enrich sub '$sub', which does not exist");
        return;
    }

    my %extra = &{$sub}( $post, $query );
    use strict;

    @$post{ keys(%extra) } = values(%extra);
    return;
}

# A reader who is logged in follows a post through /secure.
my sub secure_hrefs ( $query, @posts ) {
    return @posts unless $query->{user};
    return map {
        my $subj = $_;
        $subj->{local_href} = "/secure$_->{local_href}";
        $subj
    } @posts;
}

# The posts that relations name, every one of them that the reader may see.  A
# relation is not a page of results, so no limit or offset applies to it.
my sub related_posts ( $query, %request ) {
    state $data;
    $data //= Trog::Data->new( Trog::Config::get() );
    return secure_hrefs( $query, $data->get( %request, limit => 0, acls => $query->{user_acls} ) );
}

=head2 enrich_posts($posts, $query)

Resolve the declared relations of each post in $posts onto it, and run the
enrich sub of its type if it has one.

A type says what it depends on in its sidecar rather than in code here -- see
Trog::DataModule::relations_for.  An entry naming a 'from' field resolves the
UUID in that field into the post it refers to, if that post is of the type the
entry names and the reader may see it.  An entry without one gets every post of
the target type, which is what an editor picker or a "show me all of these"
display wants.

The lookups are shared by the whole list: one query for every UUID that the
posts name, and one for each type that an entry wants all of.  So a page of 25
invoices costs the same two queries as one invoice.

    enrich_posts( \@posts, $query );

=over 4

=item posts - ArrayRef - the posts to change.  A post that is not a HashRef,
or has no C<form>, stays as it is.

=item query - HashRef - the request.  It reads C<user_acls>, the ACLs to fetch
the related posts with, and C<user>.  The enrich sub gets it too.

=back

Returns nothing.  It changes the posts in place.

=cut

sub enrich_posts ( $posts, $query ) {
    my @posts;
    foreach my $post (@$posts) {
        push( @posts, $post ) if Ref::Util::is_hashref($post) && $post->{form};
    }

    # What each post asks for, gathered first, so that each kind of lookup is
    # one query for the whole list.
    my ( @wanted, %ids, %types );
    foreach my $post (@posts) {
        my $relations = Trog::DataModule::relations_for( $post->{form} );
        foreach my $as ( keys(%$relations) ) {
            my $relation = $relations->{$as};
            next unless Ref::Util::is_hashref($relation);

            my ($target) = ( $relation->{form} // '' ) =~ m/^([\w-]+\.tx)$/;
            next unless $target;

            # No 'from' means the relation is the whole set rather than one of them.
            my $from = $relation->{from};
            push( @wanted, [ $post, $as, $target, $from ] );
            if ( !$from ) {
                $types{$target} = 1;
                next;
            }
            my $id = $post->{$from};
            $ids{$id} = 1 if defined $id && !ref $id && $id ne '';
        }
    }

    my %by_id   = map { $_->{id} => $_ } ( %ids ? related_posts( $query, ids => [ sort keys %ids ] ) : () );
    my %of_type = map { $_       => [ related_posts( $query, form => $_ ) ] } sort keys %types;

    foreach my $want (@wanted) {
        my ( $post, $as, $target, $from ) = @$want;
        if ( !$from ) {
            $post->{$as} = $of_type{$target};
            next;
        }

        # A UUID of a post of another type resolves to nothing, as it did when
        # the lookup was among the posts of the target type only.
        my $found = $by_id{ $post->{$from} // '' };
        $post->{$as} = $found && ( $found->{form} // '' ) eq $target ? $found : undef;
    }

    foreach my $post (@posts) {
        enrich_callback( $post, $query );
    }
    return;
}

=head2 series($query)

Series specific view, much like the users/ route
Displays identified series, not all series.

    my $response = Trog::Routes::HTML::series($query);

=over 4

=item query - HashRef - the request.  It reads C<route>, as /$aclname or
/series/$id, under /secure or not, and C<user_acls>.  It sets C<subhead>,
C<title>, C<tag>, C<primary_post> and C<in_series> from the series post, and
hands $query to posts().

=back

Returns ArrayRef, the PSGI response of posts().

=cut

sub series ($query) {
    my $is_admin = grep { $_ eq 'admin' } @{ $query->{user_acls} };

    # rip away /secure if present
    $query->{route} =~ s|^/secure||;

    #we are either viewed one of two ways, /post/$id or /$aclname
    my ( undef, $aclname, $id ) = split( m{/}, $query->{route} );
    $query->{aclname} = $aclname if !$id;
    $query->{id}      = $id      if $id;

    # Don't show topbar series on the series page.  That said, don't exclude it from direct series view.
    $query->{exclude_tags} = ['topbar'] if !$is_admin && $aclname && $aclname eq 'series';

    #XXX I'd prefer to overload id to actually *be* the aclname...
    # but this way, accomodates things like the flat file time-indexing hack.
    # TODO I should probably have it for all posts, and make *everything* a series.
    # WE can then do threaded comments/posts.
    # That will essentially necessitate it *becoming* the ID for real.

    #Grab the relevant tag (aclname), then pass that to posts
    #
    # Deliberately not $query: this is looking up the one series post named by
    # the route, and handing it the reader's pagination pages *that* lookup.
    # Asking for page two of a single post gets nothing, so a series carrying a
    # ?page= in its URL could not find itself and 404'd on its own page.  Latent
    # until something started emitting page numbers -- see paginate_offset.
    my @posts = post_helper( { %$query, page => 1, limit => 1 }, ['series'], [ viewer_acls( $query, 1 ) ] );

    # The series post carries its *children's* relations, so that an editor
    # picker rendered on this page has something to populate from -- that is
    # what $primary_post.entities is on an invoice series.  Keyed on child_form
    # rather than form: the series is a series.tx, its children are what
    # declare the dependency.
    if ( $posts[0] ) {
        my $relations = Trog::DataModule::relations_for( $posts[0]{child_form} );
        if (%$relations) {

            # Resolve against a stand-in wearing the child's form, then copy
            # only the relation keys back, so nothing else about the series
            # post gets overwritten.
            my $stand_in = { %{ $posts[0] }, form => $posts[0]{child_form} };

            enrich_posts( [$stand_in], { %$query, user_acls => [ viewer_acls($query) ] } );
            @{ $posts[0] }{ keys(%$relations) } = @{$stand_in}{ keys(%$relations) };
        }
    }

    delete $query->{id};
    delete $query->{aclname};

    $query->{subhead}      = $posts[0]->{data};
    $query->{title}        = $posts[0]->{title};
    $query->{tag}          = $posts[0]->{aclname};
    $query->{primary_post} = $posts[0];
    $query->{in_series}    = 1;

    return posts($query);
}

=head2 avatars($query)

Renders the avatars.css: a class for the avatar of each user.

    my $response = Trog::Routes::HTML::avatars($query);

=over 4

=item query - HashRef - the request.  It reads C<user_acls>, and
C<< input->{tag} >>, a Str or an ArrayRef of tags of the posts to read the
avatars from.  It sets C<user_acls> and C<etag>.

=back

Returns ArrayRef, a PSGI response with status 200, whose body is the CSS.

=cut

sub avatars ($query) {
    $query->{user_acls} = [ viewer_acls($query) ];
    my $tags = Trog::Utils::coerce_array( $query->{input}{tag} );

    my @posts = post_helper( $query, $tags, $query->{user_acls} );
    if (@posts) {

        # Set the eTag so that we don't get a re-fetch
        $query->{etag} = "$posts[0]{id}-$posts[0]{version}";
    }

    @posts = map { $_->{id} =~ tr/-/_/; $_->{id} = "a_$_->{id}"; $_ } @posts;

    return Trog::Renderer->render(
        template => 'avatars.tx',
        data     => {
            users => \@posts,
            %$query,
        },
        code        => 200,
        contenttype => 'text/css',
    );
}

=head2 libravatar($query)

Implements the libravatar protocol (https://wiki.libravatar.org/running_your_own/).
Accepts GET /avatar/{hash} where {hash} is the MD5 or SHA-256 of the user's
lowercased email address, and redirects to their profile avatar image.

    my $response = Trog::Routes::HTML::libravatar($query);

=over 4

=item query - HashRef - the request.  It reads C<tpsgi>, and
C<< input->{avatar_hash} >>, the hash, in any case.

=back

Returns ArrayRef, a PSGI response: a permanent redirect to the avatar, or 404
when no matching user is found or the user has no avatar.

=cut

sub libravatar ($query) {
    my $hash = lc( $query->{input}{avatar_hash} // '' );

    my $users = Trog::Auth::users_with_emails();
    my $matched_user;
    for my $u (@$users) {
        next unless $u->{contact_email};
        my $email = lc( $u->{contact_email} );
        if ( $hash eq sha256_hex($email) || $hash eq md5_hex($email) ) {
            $matched_user = $u->{name};
            last;
        }
    }

    return $query->{tpsgi}->notfound($query) unless $matched_user;

    my @posts   = post_helper( { author => $matched_user }, ['about'], [qw{public admin}] );
    my $preview = @posts ? $posts[0]->{preview} : '';

    return $query->{tpsgi}->notfound($query) unless $preview;

    return $query->{tpsgi}->redirect_permanent("/$preview");
}

=head2 users($query)

Implements direct user profile view: the profile of the user, then their
posts.

    my $response = Trog::Routes::HTML::users($query);

=over 4

=item query - HashRef - the request.  It reads C<route>, as
/users/$display_name, under /secure or not, C<username>, C<user_acls> and
C<tpsgi>.  It sets C<user_obj>, C<primary_post> and other keys, and hands
$query to posts().

=back

Returns ArrayRef, a PSGI response: that of posts(), or 404 when no user has
the display name.

=cut

sub users ($query) {

    # rip away /secure if present
    $query->{route} =~ s|^/secure||;

    # Capture the username
    my ( undef, undef, $display_name ) = split( m{/}, $query->{route} );
    $display_name = URI::Escape::uri_unescape($display_name);

    my $username = Trog::Auth::display2username($display_name);
    return $query->{tpsgi}->notfound($query) unless $username;

    $query->{username} //= $username;
    $query->{user_acls}    = [ viewer_acls($query) ];
    $query->{exclude_tags} = ['about'];

    # Don't show topbar series on the series page.  That said, don't exclude it from direct series view.
    my $is_admin = grep { $_ eq 'admin' } @{ $query->{user_acls} };
    push( @{ $query->{exclude_tags} }, 'topbar' ) if !$is_admin;

    my @posts = post_helper( { author => $query->{username} }, ['about'], $query->{user_acls} );
    $query->{id}           = $posts[0]->{id};
    $query->{title}        = $posts[0]->{display_name};
    $posts[0]->{title}     = $posts[0]->{display_name};
    $query->{user_obj}     = $posts[0];
    $query->{primary_post} = $posts[0];
    $query->{in_series}    = 1;
    return posts($query);
}

my sub post2rss ( $rss, $url, $post ) {
    $rss->add_item(
        title       => $post->{title},
        permaLink   => $url,
        link        => $url,
        enclosure   => { url => $url, type => "text/html" },
        description => "<![CDATA[$post->{data}]]>",
        pubDate     => DateTime->from_epoch( epoch => $post->{created} ),    #TODO format like Thu, 23 Aug 1999 07:00:00 GMT
        author      => $post->{user},                                        #TODO translate to "email (user)" format
    );
    return 1;
}

my sub _rss ( $query, $subtitle, $posts ) {    ## no critic (ProhibitSingleUseLexicalSubs) -- 49 lines, which would overcomplicate posts()

    require XML::RSS;
    my $rss  = XML::RSS->new( version => '2.0', stylesheet => '/styles/rss-style.xsl' );
    my $now  = DateTime->from_epoch( epoch => time() );
    my $port = $query->{port} ? ":$query->{port}" : '';
    $rss->channel(
        title         => "$query->{domain}",
        subtitle      => $subtitle,
        link          => "http://$query->{domain}$port/$query->{route}?format=xml",
        language      => 'en',                                                        #TODO localization
        description   => "$query->{domain} : $query->{route}",
        pubDate       => $now,
        lastBuildDate => $now,
    );

    $rss->image(
        title       => $query->{domain},
        url         => "/favicon.ico",
        link        => "http://$query->{domain}$port",
        width       => 32,
        height      => 32,
        description => "$query->{domain} favicon",
    );

    foreach my $post (@$posts) {
        my $url = "http://$query->{domain}$port$post->{local_href}";
        post2rss( $rss, $url, $post );
        next unless ref $post->{aliases} eq 'ARRAY';
        foreach my $alias ( @{ $post->{aliases} } ) {
            $url = "http://$query->{domain}$port$alias";
            post2rss( $rss, $url, $post );
        }
    }

    return Trog::Renderer->render(
        template => 'raw.tx',
        data     => {
            etag   => $query->{etag},
            body   => encode_utf8( $rss->as_string ),
            scheme => $query->{scheme},
        },
        headers => { 'Content-Disposition' => 'inline; filename="rss.xml"' },

        #XXX if you do the "proper" content-type of application/rss+xml, browsers download rather than display.
        contenttype => "text/xml",
        code        => 200,
    );
}

=head2 search($query)

Implements /search, which the search box of a page that is not a page of
posts sends its search to: every post that the reader can see whose title or
body holds like.

    my $response = Trog::Routes::HTML::search($query);

=over 4

=item query - HashRef - the request, which goes on to posts().  It sets
C<title> and C<may_be_empty>.

=back

Returns ArrayRef, the PSGI response of posts().  It is a page with no posts,
not 404, when nothing matches.

=cut

sub search ($query) {
    $query->{title} = 'Search';

    # Finding nothing is an answer, not a page that is not there.
    $query->{may_be_empty} = 1;
    return posts($query);
}

=head2 posts($query, $direct)

Display multi or single posts, supports RSS and pagination.

    return posts($query);

=over 4

=item query - HashRef - the request.  It reads these keys of C<input>:
C<older>, C<newer>, C<page>, C<limit>, C<like> and C<version>, which it copies
to the top of $query; C<format>, which is C<rss> for RSS; C<tag>; and
C<embed> and C<nochrome>.  It also reads C<route> (or C<to> when there is no
route), whose third part is the id of a post; C<tag>, C<in_series>,
C<user_obj>, C<primary_post>, C<subhead> and C<title>, which a wrapping route
such as series() or users() sets; C<user>, C<user_acls>, C<domain>,
C<may_be_empty>, C<is_datasource>, C<form>, C<style>, C<failure>, C<message>
and C<tpsgi>.  It changes many of them.

=item direct - Bool - true to return the HTML of the posts rather than a page.
It defaults to false.

=back

Returns ArrayRef, a PSGI response: the page of posts, the RSS when C<format>
is C<rss>, or 404 when there are no posts for a reader who is not an admin,
unless C<may_be_empty> is true.  Returns Str, the HTML of the posts, when
$direct is true.  When the render fails, it returns the response of the error.

=cut

sub posts ( $query, $direct = 0 ) {

    # Before we build the render data, not after: posts.tx is rendered here and
    # handed to index() as content, so index()'s own absorb would be too late.
    absorb_feedback($query);

    # What the reader asked of the page, which the posts are looked up and
    # paged by from here on.  embed() renders a post with no request.
    my $in = $query->{input} // {};
    $query->{$_} = $in->{$_} for grep { defined $in->{$_} } qw{older newer page limit like version};

    # Allow rss.xml to tell what posts to loop over
    my $fmt = $in->{format} || '';

    #Process the input URI to capture tag/id
    $query->{route} //= $query->{to};

    # rip away /secure if present
    $query->{route} =~ s|^/secure||;

    my ( undef, undef, $id ) = split( m{/}, $query->{route} );

    # A series names its own tag, and a route can fix one in its data.
    my $tags = Trog::Utils::coerce_array( $query->{tag} // $in->{tag} );
    $query->{id} = $id if $id && !$query->{in_series};

    my $is_admin = grep { $_ eq 'admin' } @{ $query->{user_acls} };
    $query->{user_acls} = [ viewer_acls( $query, $query->{id} ) ];
    my @posts;

    # Discover this user's visibility, so we can make them post in this category by default
    my $user_visibility = 'public';

    if ( $query->{user_obj} ) {

        #Optimize the /users/* route
        @posts           = ( $query->{user_obj} );
        $user_visibility = $query->{user_obj}->{visibility};
    }
    else {
        if ( $query->{user} ) {
            my @me = post_helper( { author => $query->{user} }, ['about'], $query->{user_acls} );
            $user_visibility = $me[0]->{visibility};
        }
        @posts = post_helper( $query, $tags, $query->{user_acls} );
    }

    # A post type can say its posts come from somewhere other than the
    # datastore -- see Trog::DataSource::Virt, which builds them out of libvirt
    # guests.  The series is still an ordinary post; only its children are
    # synthesized, and they are rebuilt on every view rather than stored.
    @posts = datasource_posts( $query, \@posts );

    if ( $query->{id} ) {
        $query->{primary_post} = $posts[0] if @posts;
    }

    #OK, so if we have a user as the ID we found, go grab the rest of their posts
    if ( $query->{id} && @posts && List::Util::any { $_ eq 'about' } @{ $posts[0]->{tags} } ) {
        my $user       = shift(@posts);
        my $profile_id = delete $query->{id};
        $query->{author} = $user->{user};
        @posts           = post_helper( $query, $tags, $query->{user_acls} );
        @posts           = grep { $_->{id} ne $profile_id } @posts;
        unshift @posts, $user;
    }

    if ( !$is_admin && !$query->{may_be_empty} ) {
        return $query->{tpsgi}->notfound($query) unless @posts;
    }

    # Set the eTag so that we don't get a re-fetch
    $query->{etag} = "$posts[0]{id}-$posts[0]{version}" if @posts;

    #Correct page headers
    my $ph = ( $themed && $Theme::paths{ $query->{route} } ) || $query->{route};

    # A page of posts searches itself, and every other page sends its search to
    # /search.  A datasource answers the search of its own page.
    $query->{search_route} = $query->{route};

    return _rss( $query, $ph, \@posts ) if $fmt eq 'rss';

    # List the available headers/footers
    my $headers = Trog::Themes::themed_templates_in_dir( "headers", 'text/html', 1 );
    my $footers = Trog::Themes::themed_templates_in_dir( "footers", 'text/html', 1 );

    #XXX used to be post.css, but probably not good anymore?
    my $styles = [];

    # Build page title if it wasn't set by a wrapping sub
    $query->{title} = "$query->{domain} : $query->{title}" if $query->{title} && $query->{domain};
    $query->{title} ||= @$tags && $query->{domain} ? "$query->{domain} : @$tags" : undef;

    #Handle paginator vars
    $query->{limit} ||= 25;
    my $limit       = int( $query->{limit} );
    my $now_year    = ( localtime(time) )[5] + 1900;
    my $oldest_year = $now_year - 20;                  #XXX actually find oldest post year

    # Datasource pages page by offset, everything else by the created cursor.
    # See paginate_offset() for why they cannot share.
    my ( $paginate_offset, $page_of, $pages_total ) = ( 0, 1, 1 );
    if ( $query->{is_datasource} ) {
        $paginate_offset = 1;
        ( $page_of, $pages_total, @posts ) = paginate_offset( $query, $limit, @posts );
    }

    my $older = !@posts ? 0 : $posts[-1]->{created};
    $query->{failure} //= -1;
    $query->{id}      //= '';
    my $newer = !@posts ? 0 : $posts[0]->{created};

    #XXX messed up data has to be fixed unfortunately
    @$tags = List::Util::uniq @$tags;

    #Filter displaying visibility tags
    my @visibuddies = qw{public unlisted private};
    foreach my $post (@posts) {
        @{ $post->{tags} } = grep {
            my $tag = $_;
            List::Util::none { $tag eq $_ } @visibuddies
        } @{ $post->{tags} };
    }

    #XXX note that we are explicitly relying on the first tag to be the ACL
    my $aclselected = $tags->[0] || '';
    my @acls        = map {
        $_->{selected} = $_->{aclname} eq $aclselected ? 'selected' : '';
        $_
    } post_helper( {}, ['series'], $query->{user_acls} );

    my $forms = Trog::Themes::themed_templates_in_dir( "forms", 'text/html', 1 );

    my $edittype = $query->{primary_post} ? $query->{primary_post}->{child_form}          : $query->{form};
    my $tiled    = $query->{primary_post} ? !$is_admin && $query->{primary_post}->{tiled} : 0;

    state $data;
    $data //= Trog::Data->new( Trog::Config::get() );

    # Grab the rest of the tags to dump into the edit form
    my @tags_all = $data->tags();

    #Filter out the visibilities and special series tags
    @tags_all = grep {
        my $subj = $_;
        scalar( grep { $_ eq $subj } qw{public private unlisted admin series about topbar} ) == 0
    } @tags_all;

    @posts = map {
        my $subject = $_;
        my @et      = grep {
            my $subj = $_;
            grep { $subj eq $_ } @tags_all
        } @{ $subject->{tags} };
        @et = grep { $_ ne $aclselected } @et;
        $_->{extra_tags} = \@et;
        $_
    } @posts;
    my @et = List::MoreUtils::singleton( @$tags, @tags_all );

    $query->{author} = $query->{primary_post}{user} // $posts[0]{user};

    # Resolve each post's declared relations, with one lookup for the whole page.
    enrich_posts( \@posts, $query );

    #XXX the only reason this is needed is due to direct=1
    # Last thing before the data becomes a page: anything a type marks private
    # goes no further for a reader who cannot edit.  Deliberately after the
    # datasource has run -- a datasource may well need a private field, like
    # the connection uri it takes to reach a hypervisor, to produce anything
    # at all.
    if ( !$is_admin ) {
        my ( %seen, %moved );
        my $media = Trog::Config::media_base();
        foreach my $post ( @posts, $query->{primary_post} ) {
            redact_private( $post, \%seen );
            media_urls( $post, $media, \%moved );
        }
    }

    #XXX is this even used?
    my $content = Trog::Renderer->render(
        template => 'posts.tx',
        data     => {
            acls              => \@acls,
            app               => undef,
            can_edit          => $is_admin,
            forms             => $forms,
            post              => { tags => $tags, extra_tags => \@et, form => $edittype, visibility => $user_visibility, addpost => 1 },
            post_visibilities => \@visibuddies,
            failure           => $query->{failure},
            to                => $query->{to},
            message           => $query->{message} // ( $query->{failure} ? "Failed to add post!" : "Successfully added Post as $query->{id}" ),
            direct            => $direct,
            title             => $query->{title},
            author            => $query->{primary_post}{user} // $posts[0]{user},
            primary_post      => $query->{primary_post},
            style             => $query->{style},
            posts             => \@posts,
            like              => $query->{like},
            in_series         => exists $query->{in_series} || !!( $query->{route} =~ m/^\/series\// ),
            route             => $query->{route},
            limit             => $limit,
            pages             => $paginate_offset ? $pages_total > 1 : scalar(@posts) == $limit,
            paginate_offset   => $paginate_offset,
            page              => $page_of,
            pages_total       => $pages_total,
            older             => $older,
            newer             => $newer,
            sizes             => [ 25, 50, 100 ],
            rss               => !$query->{id} && !$query->{older},
            tiled             => $tiled,
            category          => $ph,
            subhead           => $query->{subhead},
            headers           => $headers,
            footers           => $footers,
            years             => [ reverse( $oldest_year .. $now_year ) ],
            months            => [ 0 .. 11 ],
            embed             => $in->{embed},
            nochrome          => $in->{nochrome},
        },
        contenttype => 'text/html',
        component   => 1,
    );

    # Something exploded
    return $content if ref $content eq "ARRAY";

    return $content if $direct;
    return Trog::Routes::HTML::index( $query, $content, $styles );
}

# Run $code on $post and on each hash that it holds, at any depth, once each.
my sub walk_posts ( $post, $seen, $code ) {
    my @todo = ($post);
    for ( my $i = 0; $i < scalar(@todo); $i++ ) {
        my $node = $todo[$i];
        next unless Ref::Util::is_hashref($node);

        # Relations can point back at what pulled them in.
        next if $seen->{$node}++;

        $code->($node);

        foreach my $value ( values(%$node) ) {
            if    ( Ref::Util::is_hashref($value) )  { push( @todo, $value ) }
            elsif ( Ref::Util::is_arrayref($value) ) { push( @todo, @$value ) }
        }
    }
    return;
}

=head2 redact_private($post, $seen)

Drop the fields a post type marks private, for a reader who isn't an editor.

Done to the data on its way to the template rather than with a guard inside the
template: a type can be rendered by more than one template, templates get
edited by people who did not write the type, and a value that was never handed
over cannot be printed by mistake.  It walks into the post's relations too,
because they are posts and carry their own private fields.

    redact_private( $post, \%seen );

=over 4

=item post - HashRef - the post to change

=item seen - HashRef - the hashes that the walk has visited, so that a hash is
done once.  It defaults to a new HashRef.

=back

Returns nothing.  It changes $post in place.

=cut

sub redact_private ( $post, $seen = {} ) {
    walk_posts(
        $post, $seen,
        sub ($node) {
            return unless $node->{form};
            delete $node->{$_} foreach @{ Trog::DataModule::private_fields_for( $node->{form} ) };
        }
    );
    return;
}

# The host name that the setting $key holds, in lower case, or an empty string
# with a warning that ends in $consequence if it holds something else.
my sub host_setting ( $key, $consequence ) {
    my $host = Trog::Config::get()->param($key);
    $host = join( ',', @$host ) if Ref::Util::is_arrayref($host);
    $host //= '';
    return '' if $host eq '';

    my $label = qr/[[:alnum:]](?:[[:alnum:]-]*[[:alnum:]])?/;
    return lc $host if $host =~ m/\A$label(?:[.]$label)*\z/;

    WARN("$key is not a host name, so $consequence: $host");
    return '';
}

=head2 secure_host()

The host name from C<general.secure_host> in the configuration, in lower case.
It is empty if the setting is empty.  It is also empty, with a warning, if the
setting is not a bare host name of letters, digits, hyphens and dots: a
scheme, a port, a path or a user in it is refused.  TCMS.pm says what tCMS
does differently when it is set.

    my $secure_host = Trog::Routes::HTML::secure_host();

Returns Str, the host name, or an empty string.

=cut

sub secure_host {
    return host_setting( 'general.secure_host', 'the pages that need a login stay on every host' );
}

=head2 public_host()

The host name from C<general.hostname>, checked as secure_host() checks its
setting.  It is where the secure host sends a reader's page.

    my $public_host = Trog::Routes::HTML::public_host();

Returns Str, the host name, or an empty string.

=cut

sub public_host {
    return host_setting( 'general.hostname', "the secure host keeps the readers' pages" );
}

=head2 media_urls($post, $base, $seen)

Put $base in front of each public asset path of $post, and of each post that it
holds: C<href>, C<preview>, C<wallpaper>, C<video_href>, C<audio_href>, C<av1_href>,
C<h264_href> and each
of C<attachments>.  Does nothing if $base is empty.

A path changes only if it starts with C</assets/>.  A path under
C</assets/private/> never changes, because nginx on this host lets only a
logged in reader fetch those files, and the media host knows no session.

It changes $post in place.  So call it only for a reader who cannot edit the
post, because an edit form would save the new URL into the post.  $seen is as
for redact_private().

    media_urls( $post, Trog::Config::media_base(), \%moved );

=over 4

=item post - HashRef - the post to change

=item base - Str - the URL of the media host, with no slash at the end

=item seen - HashRef - the hashes that the walk has visited.  It defaults to a
new HashRef.

=back

Returns nothing.

=cut

our @media_fields = qw{href preview wallpaper video_href audio_href av1_href h264_href};

sub media_urls ( $post, $base, $seen = {} ) {
    return unless $base;

    my $move = sub ($path) {
        return $path if !defined $path || ref $path;
        return $path unless CORE::index( $path, '/assets/' ) == 0;
        return $path if CORE::index( $path, '/assets/private/' ) == 0;
        return "$base$path";
    };

    walk_posts(
        $post, $seen,
        sub ($node) {
            foreach my $field (@media_fields) {
                $node->{$field} = $move->( $node->{$field} ) if exists $node->{$field};
            }
            $node->{attachments} = [ map { local ($_) = $_; $move->($_) } @{ $node->{attachments} } ] if Ref::Util::is_arrayref( $node->{attachments} );
        }
    );
    return;
}

=head2 datasource_posts($query, $posts)

Swap a series' children for whatever its datasource says they are, if its child
type declares one.  The datasource builds, filters and orders them.  When one
of those steps dies, it logs a warning and keeps the posts of the step before.

    @posts = datasource_posts( $query, \@posts );

=over 4

=item query - HashRef - the request.  It reads C<primary_post>, the series,
whose C<child_form> names the type.  It sets C<is_datasource>, and C<nocache>
when the datasource cannot say when its posts go stale.

=item posts - ArrayRef[HashRef] - the posts from the datastore

=back

Returns a list of HashRef, the posts that the datasource built.
Returns the posts unchanged for every ordinary type, which is nearly all of
them -- this is a hook, not a detour every page takes.

=cut

sub datasource_posts ( $query, $posts ) {
    my $series = $query->{primary_post};
    return @$posts unless Ref::Util::is_hashref($series) && $series->{child_form};

    my $source = Trog::DataSource::for_type( $series->{child_form} );
    return @$posts unless $source;
    return @$posts unless Trog::DataSource::load($source);

    my $builder = $source->can('posts');
    if ( !$builder ) {
        WARN("Datasource '$source' has no posts() to call");
        return @$posts;
    }

    local $@;
    my @synthesized = eval { $builder->( $series, $query ) };
    if ($@) {
        my $err = "$@";
        $err =~ s/\n.*//s;
        WARN("Datasource '$source' failed: $err");
        return @$posts;
    }

    # The search the reader typed was applied to the datastore by get(), and
    # then thrown away with the posts it filtered -- these are built fresh and
    # have never been near it.  Ask the source to apply it, or apply the default
    # on its behalf, so that searching a datasource page searches the page.
    my $filter = $source->can('filter') // \&Trog::DataSource::filter;

    my @filtered = eval { $filter->( $query, @synthesized ) };
    if ($@) {
        my $err = "$@";
        $err =~ s/\n.*//s;
        WARN("Datasource '$source' could not filter its posts: $err");
        @filtered = @synthesized;
    }

    # Pagination hands out page 2 of an order, so settle on one.
    my $order   = $source->can('order') // \&Trog::DataSource::order;
    my @ordered = eval { $order->( $query, @filtered ) };
    if ($@) {
        my $err = "$@";
        $err =~ s/\n.*//s;
        WARN("Datasource '$source' could not order its posts: $err");
        @ordered = @filtered;
    }

    # Which the paginator below reads, since these page by offset rather than by
    # the created cursor stored posts use.
    $query->{is_datasource} = 1;

    # A source which cannot say when its posts go stale must not have its pages
    # saved as statics: nothing else would ever invalidate them, so the cached
    # copy could never become right again.  See Trog::DataSource::cacheable.
    $query->{nocache} = 1 unless Trog::DataSource::cacheable($source);

    return @ordered;
}

=head2 paginate_offset($query, $limit, @posts)

The slice of @posts the reader asked for, by page number.

    my ( $page_of, $pages_total, @page ) = paginate_offset( $query, $limit, @posts );

=over 4

=item query - HashRef - the request.  It reads C<page>, the page number.  It
keeps only the digits of it.  It defaults to 1, and a page past the end is the
last page.

=item limit - Int - the number of posts on a page.  It is 25 when it is not 1
or more.

=item posts - List of HashRef - all the posts

=back

Stored posts page by a cursor: the datastore is asked for the $limit posts older
than a timestamp, and the paginator hands back the oldest one on the page as the
next cursor.  That is the right shape when the alternative is reading the whole
datastore to skip most of it.

It is the wrong shape for a datasource, which has already built every post by
the time we see them -- and it does not work at all for one which stamps them
all with the time it built them, as libvirt guests are.  Every cursor on such a
page is the same instant, so Prev asks for everything older than now and gets
nothing.  Offset costs nothing here and moves.

Returns a list: Int, the page number; Int, the number of pages, at least 1;
and the posts of the page.

=cut

sub paginate_offset ( $query, $limit, @posts ) {
    $limit = 25 if !$limit || $limit < 1;

    my $total       = scalar(@posts);
    my $pages_total = $total ? int( ( $total + $limit - 1 ) / $limit ) : 1;

    # Straight off a query string, so digits only -- the same coercion older and
    # newer get, rather than int() warning its way through a word.  Past the end
    # shows the last page rather than an empty one, which is what a stale
    # bookmark deserves.
    ( my $wanted = $query->{page} // '' ) =~ s/\D//g;
    my $page = $wanted ? int($wanted) : 1;
    $page = 1            if $page < 1;
    $page = $pages_total if $page > $pages_total;

    my $offset = ( $page - 1 ) * $limit;
    my @slice  = $offset < $total ? @posts[ $offset .. List::Util::min( $offset + $limit, $total ) - 1 ] : ();

    return ( $page, $pages_total, @slice );
}

=head2 search_language($query)

What to tell the reader the search box searches, as (language, help link).

    my ( $search_lang, $search_help ) = search_language($query);

=over 4

=item query - HashRef - the request.  It reads C<primary_post>, whose
C<child_form> can name a type with a datasource.

=back

Returns a list of two Str: the language of the search, and the link to its
help.

The data model's answer describes what it can do to the datastore, which is the
right answer for nearly every page.  It is the wrong one for a page whose posts
are built by a datasource rather than read out of the datastore, so such a page
gets to say so.

=cut

sub search_language ($query) {
    state $data;
    $data //= Trog::Data->new( Trog::Config::get() );

    my $series = $query->{primary_post};
    my $source = Ref::Util::is_hashref($series) && $series->{child_form} ? Trog::DataSource::for_type( $series->{child_form} ) : undef;

    return ( $data->lang(), $data->help() ) unless $source && Trog::DataSource::load($source);

    my $lang = $source->can('lang') // \&Trog::DataSource::lang;
    my $help = $source->can('help') // \&Trog::DataSource::help;

    return ( scalar $lang->(), scalar $help->() );
}

=head2 viewer_acls($query, $direct)

The acls to fetch posts for this viewer with: their own, and public, plus
unlisted when the route names one post directly, plus private for an admin.
A logged out visitor holds no acls of their own, and would see nothing without
this.

    $query->{user_acls} = [ viewer_acls( $query, $query->{id} ) ];

=over 4

=item query - HashRef - the request.  It reads C<user_acls>.

=item direct - Bool - true when the route names one post.  It defaults to
false.

=back

Returns a list of Str, the acls, each once.

=cut

sub viewer_acls ( $query, $direct = 0 ) {
    my @acls = ( @{ $query->{user_acls} // [] }, 'public' );
    push( @acls, 'unlisted' ) if $direct;
    push( @acls, 'private' )  if List::Util::any { $_ eq 'admin' } @acls;
    return List::Util::uniq(@acls);
}

=head2 post_helper($query, $tags, $acls)

The posts that a listing shows: those tagged one of @$tags that @$acls can
see, filtered and paged by the fields of $query.  page defaults to 1 and limit
to 25.  For a logged in user, each local_href is under /secure.

    my @posts = post_helper( $query, $tags, $query->{user_acls} );

=over 4

=item query - HashRef - the filters.  It reads C<older>, C<newer>, C<page>,
C<limit>, C<exclude_tags>, C<aclname>, C<like>, C<author>, C<id>, C<version>,
C<form> and C<user>.  It sets C<page> and C<limit> to their defaults when they
are false.

=item tags - ArrayRef[Str] - the tags.  An empty ArrayRef does not filter by
tag.

=item acls - ArrayRef[Str] - the acls to see posts with

=back

Returns a list of HashRef, the posts.

=cut

sub post_helper ( $query, $tags, $acls ) {
    state $data;
    $data //= Trog::Data->new( Trog::Config::get() );

    $query->{page}  ||= 1;
    $query->{limit} ||= 25;

    my @d = $data->get(
        older        => $query->{older},
        newer        => $query->{newer},
        page         => int( $query->{page} ),
        limit        => int( $query->{limit} ),
        tags         => $tags,
        exclude_tags => $query->{exclude_tags},
        acls         => $acls,
        aclname      => $query->{aclname},
        like         => $query->{like},
        author       => $query->{author},
        id           => $query->{id},
        version      => $query->{version},
        form         => $query->{form},
    );
    return secure_hrefs( $query, @d );
}

=head2 sitemap($query)

Return the sitemap index unless the static or a set of dynamic routes is requested.
We have a maximum of 99,990,000 posts we can make under this model
As we have 10,000 * 10,000 posts which are indexable via the sitemap format.
1 top level index slot (10k posts) is taken by our static routes, the rest will be /posts.

Passing ?xml=1 will result in an appropriate sitemap.xml instead.
This is used to generate the static sitemaps as expected by search engines.

Passing compressed=1 will gzip the output.

    my $response = Trog::Routes::HTML::sitemap($query);

=over 4

=item query - HashRef - the request.  It reads these keys of C<input>: C<map>,
which is empty for the index, C<static> for the static routes, or the number
of a page of posts; C<xml>; and C<compressed>.  It also reads C<domain>.  For
the page of HTML, it sets C<title>, C<template>, C<to_map> and other keys, and
hands $query to index().

=back

Returns ArrayRef, a PSGI response: the XML when C<xml> is true, which is gzip
when C<compressed> is true, or else the page of HTML of index().

=cut

sub sitemap ($query) {

    state $data;
    $data //= Trog::Data->new( Trog::Config::get() );

    state $etag = "sitemap-" . time();
    my ( @to_map, $is_index, $route_type );
    my $warning = '';
    my $in      = $query->{input};
    my $map     = $in->{map} // '';
    if ( $map eq 'static' ) {

        # Return the map of static routes
        $route_type = 'Static Routes';
        @to_map     = grep { CORE::index( $_, '{' ) < 0 && !$routes{$_}->{auth} && !$routes{$_}->{noindex} && !$routes{$_}->{nomap} } keys(%routes);
    }
    elsif ( !$map ) {

        # Return the index instead
        @to_map = ('static');
        my $tot   = $data->count();
        my $size  = 50000;
        my $pages = int( $tot / $size ) + ( ( $tot % $size ) ? 1 : 0 );

        # Truncate pages at 10k due to standard
        my $clamped = $pages > 49999 ? 49999 : $pages;
        $warning = "More posts than possible to represent in sitemaps & index!  Old posts have been truncated." if $pages > 49999;

        foreach my $page ( $clamped .. 1 ) {
            push( @to_map, "$page" );
        }
        $is_index = 1;
    }
    else {
        $route_type = "Posts: Page $map";

        # Return the map of the particular range of dynamic posts
        $query->{limit} = 50000;
        $query->{page}  = $map;
        @to_map         = post_helper( $query, [], ['public'] );
    }

    if ( $in->{xml} ) {
        DEBUG("RENDER SITEMAP XML");
        my $sm;
        my $xml_date = time();
        my $fmt      = "xml";
        $fmt .= ".gz" if $in->{compressed};
        if ( !$map ) {
            require WWW::SitemapIndex::XML;
            $sm = WWW::SitemapIndex::XML->new();
            foreach my $url (@to_map) {
                $sm->add(
                    loc     => "http://$query->{domain}/sitemap/$url.$fmt",
                    lastmod => $xml_date,
                );
            }
        }
        else {
            require WWW::Sitemap::XML;
            $sm = WWW::Sitemap::XML->new();
            my $changefreq = $map eq 'static' ? 'monthly' : 'daily';
            foreach my $url (@to_map) {
                my $true_uri = "http://$query->{domain}$url";
                if ( ref $url eq 'HASH' ) {
                    my $is_user_page = grep { $_ eq 'about' } @{ $url->{tags} };
                    $true_uri = "http://$query->{domain}/posts/$url->{id}";
                    $true_uri = "http://$query->{domain}/users/$url->{title}" if $is_user_page;
                }
                my %out = (
                    loc        => $true_uri,
                    lastmod    => $xml_date,
                    mobile     => 1,
                    changefreq => $changefreq,
                    priority   => 1.0,
                );

                if ( ref $url eq 'HASH' ) {

                    #add video & preview image if applicable
                    $out{images} = [
                        {
                            loc     => "http://$query->{domain}$url->{href}",
                            caption => $url->{data},
                            title   => substr( $url->{title}, 0, 100 ),
                        }
                      ]
                      if $url->{is_image};

                    # Truncate descriptions
                    my $desc    = substr( $url->{data}, 0, 2048 ) || '';
                    my $href    = $url->{href}                    || '';
                    my $preview = $url->{preview}                 || '';
                    my $domain  = $query->{domain}                || '';
                    $out{videos} = [
                        {
                            content_loc   => "http://$domain$href",
                            thumbnail_loc => "http://$domain$preview",
                            title         => substr( $url->{title}, 0, 100 ) || '',
                            description   => $desc,
                        }
                      ]
                      if $url->{is_video};
                }

                $sm->add(%out);
            }
        }
        my $xml = $sm->as_xml();
        require IO::String;
        my $buf = IO::String->new();
        my $ct  = 'application/xml';
        $xml->toFH( $buf, 0 );
        seek $buf, 0, 0;

        if ( $in->{compressed} ) {
            require IO::Compress::Gzip;
            my $compressed = IO::String->new();
            IO::Compress::Gzip::gzip( $buf => $compressed );
            $ct  = 'application/gzip';
            $buf = $compressed;
            seek $compressed, 0, 0;
        }

        #XXX This is one of the few exceptions where we don't use finish_render, as it *requires* gzip.
        return [ 200, [ "Content-type" => $ct, 'ETag' => $etag ], $buf ];
    }

    @to_map = sort @to_map unless $is_index;
    my $styles = ['sitemap.css'];

    $query->{title}      = "$query->{domain} : Sitemap";
    $query->{template}   = 'sitemap.tx';
    $query->{to_map}     = \@to_map;
    $query->{is_index}   = $is_index;
    $query->{route_type} = $route_type;
    $query->{warning}    = $warning;
    $query->{etag}       = $etag;

    return Trog::Routes::HTML::index( $query, undef, $styles );
}

=head2 manual($query)

Implements the /manual and /lib/* routes.  Admin only.

Basically a thin wrapper around Pod::Html.

    my $response = Trog::Routes::HTML::manual($query);

=over 4

=item query - HashRef - the request.  It reads C<user> and C<user_acls>, to
see whether the user is an admin, C<tpsgi>, and C<< input->{module} >>, the
path of a module under a directory of @INC, without C<.pm>.  A C<.html> at the
end is dropped.  With no module, it shows tCMS/Manual.pod.  Each other key
goes on to the template.

=back

Returns ArrayRef, a PSGI response: the page of the POD, 404 when no directory
of @INC holds the file, or the response of a request that is not from an
admin.

=cut

sub manual ($query) {
    if ( my $denied = check_user_is_admin($query) ) { return $denied }

    require Pod::Html;
    require Capture::Tiny;

    #Fix links from Pod::HTML
    my $module = ( $query->{input}{module} // '' ) =~ s/\.html$//gr;
    $query->{failure} //= -1;

    my $infile = $module ? "$module.pm" : 'tCMS/Manual.pod';
    my $found  = 0;
    foreach my $libdir (@INC) {
        $found = $libdir if -f "$libdir/$infile";    ## no critic (ProhibitFiletest_f) -- which @INC dir supplies the pod
        last             if $found;
    }
    return $query->{tpsgi}->notfound($query) unless $found;

    my $content = capture { Pod::Html::pod2html( qw{--podpath=lib --podroot=.}, "--infile=$found/$infile" ) };

    return Trog::Routes::HTML::index(
        {
            title     => 'tCMS Manual',
            theme_dir => Trog::Themes::td(),
            content   => $content,
            template  => 'manual.tx',
            is_admin  => 1,
            %$query,
        },
        undef,
        ['post.css'],
    );
}

=head2 processed()

Implements /processed.

The "we got it, go check your email" page, shown after a request that finishes
out of band -- password and TOTP resets, chiefly.  Deliberately says nothing
about whether the account existed.  It reads nothing of the query.

    my $response = Trog::Routes::HTML::processed();

Returns ArrayRef, the PSGI response of the page.

=cut

sub processed {
    return Trog::Routes::HTML::index(
        {
            title     => "Your request has been processed",
            theme_dir => Trog::Themes::td(),
        },
        "Your request has been processed.<br /><br />You will recieve subsequent communications about this matter via means you have provided earlier.",
        ['post.css']
    );
}

=head2 metrics($query)

Implements /metrics.  Admin only.

Renders the request metrics dashboard.  The page pulls its actual numbers from
/api/requests_per over XHR and draws them with chart.js, so there's nothing to
compute here.

    my $response = Trog::Routes::HTML::metrics($query);

=over 4

=item query - HashRef - the request.  It reads C<user> and C<user_acls>, to
see whether the user is an admin, and C<failure>, which defaults to -1.  Each
other key goes on to the template.

=back

Returns ArrayRef, a PSGI response: the page, or the response of a request that
is not from an admin.

=cut

sub metrics ($query) {
    if ( my $denied = check_user_is_admin($query) ) { return $denied }

    $query->{failure} //= -1;

    return Trog::Routes::HTML::index(
        {
            title     => 'tCMS Metrics',
            theme_dir => Trog::Themes::td(),
            template  => 'metrics.tx',
            is_admin  => 1,
            %$query,
        },
        undef,
        ['post.css'],
    );
}

=head2 sessions($query)

Implements /sessions.  Admin only.

The session audit log: logins, logouts and failures, most recent first.
Filterable by username and event type via the filter_user and filter_event
parameters, and capped by limit (100 by default).

Timestamps are formatted here rather than in the template, and session ids are
truncated to their first 8 characters -- there's no reason to put a live
session id on a page.

    my $response = Trog::Routes::HTML::sessions($query);

=over 4

=item query - HashRef - the request.  It reads C<user> and C<user_acls>, to
see whether the user is an admin, and these keys of C<input>: C<limit>,
C<filter_user> and C<filter_event>.  Each other key goes on to the template.

=back

Returns ArrayRef, a PSGI response: the page, or the response of a request that
is not from an admin.

=cut

sub sessions ($query) {
    if ( my $denied = check_user_is_admin($query) ) { return $denied }

    my $in     = $query->{input};
    my $limit  = int( $in->{limit} // 100 );
    my $events = Trog::Auth::audit_log(
        limit      => $limit,
        username   => $in->{filter_user}  // '',
        event_type => $in->{filter_event} // '',
    );

    # Format timestamps for display
    @$events = map {
        my $e = {%$_};
        my @t = localtime( $e->{event_time} );
        $e->{event_ts}      = sprintf( '%04d-%02d-%02d %02d:%02d:%02d', $t[5] + 1900, $t[4] + 1, $t[3], $t[2], $t[1], $t[0] );
        $e->{session_short} = $e->{session_id} ? substr( $e->{session_id}, 0, 8 ) . '...' : '';
        $e
    } @$events;

    return Trog::Routes::HTML::index(
        {
            title        => 'tCMS Session Audit Log',
            theme_dir    => Trog::Themes::td(),
            template     => 'sessions.tx',
            is_admin     => 1,
            events       => $events,
            limit        => $limit,
            filter_user  => $in->{filter_user}  // '',
            filter_event => $in->{filter_event} // '',
            %$query,
        },
        undef,
        ['post.css'],
    );
}

=head2 jobs($query)

Implements /admin/jobs.  Admin only.

The jobs of the queue, newest first, capped by limit (100 by default): the task
and the state, the file that the job is for, when it was made, started and
finished, and for a job that failed, why.

    my $response = Trog::Routes::HTML::jobs($query);

=over 4

=item query - HashRef - the request.  It reads C<user> and C<user_acls>, to
see whether the user is an admin, and C<< input->{limit} >>.  Each other key
goes on to the template.

=back

Returns ArrayRef, a PSGI response: the page, or the response of a request that
is not from an admin.

=cut

sub jobs ($query) {
    if ( my $denied = check_user_is_admin($query) ) { return $denied }

    my $limit = int( $query->{input}{limit} // 100 );

    my @jobs = map {
        local ($_) = $_;
        +{
            id       => $_->{id},
            task     => $_->{task},
            state    => $_->{state},
            file     => $_->{notes}{href} // $_->{args}[0] // '',
            created  => $_->{created}     // '',
            started  => $_->{started}     // '',
            finished => $_->{finished}    // '',
            error    => $_->{state} eq 'failed' ? ( ref $_->{result} ? JSON::MaybeXS::encode_json( $_->{result} ) : $_->{result} // '' ) : '',
        }
    } @{ Trog::Jobs::list_jobs($limit) };

    return Trog::Routes::HTML::index(
        {
            title     => 'tCMS Jobs',
            theme_dir => Trog::Themes::td(),
            template  => 'jobs.tx',
            is_admin  => 1,
            jobs      => \@jobs,
            limit     => $limit,
            %$query,
        },
        undef,
        ['post.css'],
    );
}

=head2 jobs_retry($query)

Implements /admin/jobs/retry.  Admin only.

Puts the failed job C<id> back in the queue, as C<retry_failed()> of L<Trog::Jobs>
does, and goes back to /admin/jobs, which says whether it did.

    my $response = Trog::Routes::HTML::jobs_retry($query);

=over 4

=item query - HashRef - the request.  It reads C<user> and C<user_acls>, to
see whether the user is an admin, C<tpsgi>, and C<< input->{id} >>, the number
of the job, a Str or an ArrayRef of which the last one counts.

=back

Returns ArrayRef, a PSGI response: a redirect to /admin/jobs with the outcome
in the feedback cookie, or the response of a request that is not from an
admin.  The outcome is a failure when C<id> is not a number, or when the job
is not a failed job.

=cut

sub jobs_retry ($query) {
    if ( my $denied = check_user_is_admin($query) ) { return $denied }

    my $id = $query->{input}{id};
    $id = $id->[-1] if ref $id eq 'ARRAY';
    return feedback_redirect( $query, '/admin/jobs', 1, 'That is not the number of a job.' ) unless defined $id && $id =~ m/\A\d+\z/;

    my $ok = Trog::Jobs::retry_failed($id);
    return feedback_redirect( $query, '/admin/jobs', $ok ? 0 : 1, $ok ? "Job $id is in the queue again." : "Job $id is not a failed job, so it was not retried." );
}

# The canned includes the wizard is willing to splice into a generated form.
# Deliberately a whitelist keyed on the checkbox name -- the include name ends
# up interpolated straight into a template file, so it can never come from the
# submitted data.
our %wizard_includes = (
    inc_preview     => 'preview.tx',
    inc_visibility  => 'visibility.tx',
    inc_acls        => 'acls.tx',
    inc_tags        => 'tags.tx',
    inc_aliases     => 'aliases.tx',
    inc_attachments => 'attachments.tx',
);

# Emitted in this order, so generated forms read like the hand-written ones.
our @wizard_include_order = qw{inc_preview inc_visibility inc_acls inc_tags inc_aliases inc_attachments};

# Every checkbox on the wizard, and which of them start out ticked.
# Every post has a title, a visibility and a set of acls, so a type does not
# get to decide whether its editor collects them -- see post_wizard_save.
our @wizard_mandatory = qw{inc_title_input inc_visibility inc_acls};

our @wizard_optional_includes = grep {
    my $include = $_;
    List::Util::none { $include eq $_ } @wizard_mandatory
} @wizard_include_order;

# The checkboxes which are not editor includes: the wrapper div, and the two
# canned blocks a type splices into its display half.  Read back out of the
# template by wizard_display_of(), since %wizard_includes covers only the
# blocks that go into the editor.
our @wizard_display_checkboxes = qw{wrapper inc_post_title inc_post_tags};

our @wizard_checkboxes         = ( @wizard_display_checkboxes, @wizard_optional_includes, 'overwrite' );
our %wizard_checked_by_default = map { $_ => 1 } qw{wrapper inc_post_title inc_post_tags inc_preview inc_tags inc_aliases};

# Which HTML input the wizard emits, and what that field is in the sidecar's
# OpenAPIv3 schema.  No 'file': process() in Trog::DataModule only knows how to
# turn the four hardcoded upload fields into hrefs, so a custom file field would
# store an HTTP::Body::OctetStream that nothing ever picks up.  Point folks at
# the attachment uploader instead.
our %wizard_field_types = (
    relation => { type => 'relation' },
    text     => { type => 'string' },
    url      => { type => 'string' },
    date     => { type => 'string' },
    textarea => { type => 'string' },
    number   => { type => 'integer' },
    checkbox => { type => 'boolean' },
);

# Field names which aren't in %schema but would still collide with something.
our @wizard_reserved = qw{app to form data_is_array addpost extra_tags is_image is_video is_audio is_profile content_type version};

# The hypervisor post a guest route was asked about.  Looked up rather than
# taken from the request: the connection URI is not something a form gets to
# hand us.
my sub guest_hypervisor ( $query, $id ) {
    return undef unless $id;
    my @found = post_helper( { id => $id }, [], $query->{user_acls} );
    return undef unless @found && ( $found[0]{conn_uri} // '' );
    return $found[0];
}

=head2 guest_screenshot($query)

Implements GET /guest/screenshot/$hypervisor/$guest.  Admin only.

Served as its own route rather than inlined into the guest listing, so that a
page of guests renders immediately and the browser fetches the console
captures in parallel instead of us taking them one after another.

    my $response = Trog::Routes::HTML::guest_screenshot($query);

=over 4

=item query - HashRef - the request.  It reads C<user> and C<user_acls>, to
see whether the user is an admin and to find the hypervisor post; these keys
of C<input>: C<hypervisor>, the id of the hypervisor post, and C<guest>, the
name of the guest; and C<tpsgi>, C<route>, C<start>, C<streaming>, C<ranges>,
C<last_fetched> and C<deflate>, to serve the file.

=back

Returns ArrayRef, a PSGI response: the screenshot, 404 when there is no such
hypervisor or the screenshot fails, or the response of a request that is not
from an admin.

=cut

sub guest_screenshot ($query) {
    if ( my $denied = check_user_is_admin($query) ) { return $denied }

    my $in         = $query->{input};
    my $hypervisor = guest_hypervisor( $query, $in->{hypervisor} );
    return $query->{tpsgi}->notfound($query) unless $hypervisor;

    require Trog::DataSource::Virt;
    my ( $path, $why ) = Trog::DataSource::Virt::screenshot( $hypervisor, $in->{guest} );
    if ( !$path ) {
        WARN("Could not screenshot '$in->{guest}': $why");
        return $query->{tpsgi}->notfound($query);
    }

    return $query->{tpsgi}->serve(
        $query->{route},  $path, $query->{start}, $query->{streaming},
        $query->{ranges}, $query->{last_fetched}, $query->{deflate},
    );
}

=head2 guest_act($query)

Implements POST /guest/act.  Admin only.

Powering a guest on or off, snapshotting it, or destroying it.  Separate from
everything that merely reads a guest, and the only route which reaches
Trog::DataSource::Virt::act.

    my $response = Trog::Routes::HTML::guest_act($query);

=over 4

=item query - HashRef - the request.  It reads C<user> and C<user_acls>,
C<tpsgi>, C<to>, the path to go back to, which defaults to /, and these keys
of C<input>: C<action>, C<hypervisor>, the id of the hypervisor post, and
C<guest>, the name of the guest.

=back

Returns ArrayRef, a PSGI response: a redirect to C<to> with the outcome in the
feedback cookie, or the response of a request that is not from an admin.

=cut

sub guest_act ($query) {
    if ( my $denied = check_user_is_admin($query) ) { return $denied }

    my $to = $query->{to} || '/';
    my $in = $query->{input};

    my $hypervisor = guest_hypervisor( $query, $in->{hypervisor} );
    return feedback_redirect( $query, $to, 1, 'No such hypervisor.' ) unless $hypervisor;

    require Trog::DataSource::Virt;

    my ( $ok, $message ) = Trog::DataSource::Virt::act(
        $in->{action}, $hypervisor->{conn_uri}, $in->{guest}, $query->{user},
    );

    return feedback_redirect( $query, $to, $ok ? 0 : 1, "$in->{guest}: $message" );
}

=head2 guest_reprovision($query)

Implements POST /guest/reprovision.  Admin only.

Rebuilding a guest from the recipe it was provisioned with: bin/provision in
trog-provisioner.  The only route which reaches
Trog::DataSource::ProvisionedVirt::reprovision.

This is not a recoverable operation, so read that function before changing
anything here.  It refuses for the guest tCMS is itself running on.

What the provisioner needs arrives with the request and never lands in this hash:
the passphrase to its secrets database, the sudo password on the hypervisor if
that login has no passwordless sudo, or a TOTP code which is spent and exchanged
for whichever of those they kept last time.

    my $response = Trog::Routes::HTML::guest_reprovision($query);

=over 4

=item query - HashRef - the request.  It reads C<user> and C<user_acls>,
C<tpsgi>, C<to>, the path to go back to, which defaults to /, and these keys
of C<input>: C<guest>, C<passphrase>, C<sudo>, C<totp> and C<remember>.  It
deletes C<passphrase>, C<sudo> and C<totp> from C<input>.

=back

Returns ArrayRef, a PSGI response: a redirect to C<to> with the outcome in the
feedback cookie, or the response of a request that is not from an admin.

=cut

sub guest_reprovision ($query) {
    if ( my $denied = check_user_is_admin($query) ) { return $denied }

    my $to = $query->{to} || '/';
    my $in = $query->{input};

    require Trog::DataSource::ProvisionedVirt;

    my ( $ok, $message ) = Trog::DataSource::ProvisionedVirt::reprovision(
        domain     => $in->{guest},
        user       => $query->{user},
        passphrase => $in->{passphrase},
        sudo       => $in->{sudo},
        totp       => $in->{totp},
        remember   => $in->{remember},
    );

    # Deleted rather than merely unused: this hash is cloned, logged around and
    # handed to renderers, and neither of these has any business in any of that.
    # The code as much as the passphrase -- it is spent by now, but a spent code
    # in a log is still a code somebody wrote down.
    delete $in->{$_} foreach qw{passphrase sudo totp};

    return feedback_redirect( $query, $to, $ok ? 0 : 1, ( $in->{guest} // 'guest' ) . ": $message" );
}

=head2 guest_reprovision_log($query)

Implements GET /guest/reprovision/log/$guest.  Admin only.

The whole log of a guest's last reprovision, which the listing shows only the
tail of.  Nobody is waiting on the process which writes it, so this is the only
account of what happened there is.

Admin only and served rather than linked directly, because it lives in logs/
rather than under www/ -- and because the output of a provisioner is a
reasonable place for a hostname, an IP plan or a package list to turn up.

    my $response = Trog::Routes::HTML::guest_reprovision_log($query);

=over 4

=item query - HashRef - the request.  It reads C<user> and C<user_acls>,
C<tpsgi>, and C<< input->{guest} >>, the name of the guest.  Each other key
goes on to the template.

=back

Returns ArrayRef, a PSGI response: the log as plain text with status 200, 404
when the guest has no log, or the response of a request that is not from an
admin.

=cut

=head2 captions($query)

The route C</video/{id}/captions.vtt>, and its C</secure> copy: the WebVTT
captions of the video post $id, from the transcript post that it names.  The
reader gets them only if the reader can see both posts.  An unlisted post
counts as seen, as on the page of a post, because its link is the way to it.

=over 4

=item query - HashRef - the request.  It reads C<id> in C<input>, and
C<user_acls>.

=back

Returns ArrayRef, a PSGI response: the captions as C<text/vtt> with status
200, or 404 when the video, its transcript or its captions are not there for
this reader.

=cut

sub captions ($query) {
    state $data;
    $data //= Trog::Data->new( Trog::Config::get() );

    my $id = $query->{input}{id} // '';
    return $query->{tpsgi}->notfound($query) unless $id =~ m/\A[[:xdigit:]-]+\z/;

    my @acls = viewer_acls( $query, 1 );
    my ($video) = $data->get( id => $id, limit => 0, acls => \@acls );
    return $query->{tpsgi}->notfound($query) unless $video && ( $video->{form} // '' ) eq 'file.tx';

    enrich_posts( [$video], { %$query, user_acls => \@acls } );
    my $vtt = ref $video->{transcript_post} eq 'HASH' ? $video->{transcript_post}{vtt} : undef;
    return $query->{tpsgi}->notfound($query) if !defined $vtt || $vtt eq '';

    return Trog::Renderer->render(
        template    => 'captions.tx',
        contenttype => 'text/vtt',
        code        => 200,
        data        => { %$query, body => $vtt },
    );
}

sub guest_reprovision_log ($query) {
    if ( my $denied = check_user_is_admin($query) ) { return $denied }

    require Trog::DataSource::ProvisionedVirt;

    my $log = Trog::DataSource::ProvisionedVirt::log_for( $query->{input}{guest} );
    return $query->{tpsgi}->notfound($query) unless defined $log;

    return Trog::Renderer->render(
        template    => 'reprovision_log.tx',
        contenttype => 'text/plain',
        code        => 200,
        data        => { %$query, body => $log },
    );
}

# Repeated params arrive as arrayrefs; anywhere we want one string, insist on one string.
my sub wizard_scalar ( $value = '' ) {
    return '' if !defined $value || ref $value;
    return $value;
}

=head2 post_wizard($query)

Implements /admin/wyzzerdd.  Admin only.

The post type wizard: lists the post types which currently exist and offers a
form for building a new one.  See post_wizard_save() for what happens when that
form comes back.

Re-rendered by post_wizard_save() on both success and failure, so it keeps the
submitted values and checkbox states rather than making the admin retype
everything after a rejected submission.

    my $response = Trog::Routes::HTML::post_wizard($query);

=over 4

=item query - HashRef - the request.  It reads C<user> and C<user_acls>, to
see whether the user is an admin; C<wizard_submitted>, which post_wizard_save()
sets; C<failure>, which defaults to -1, C<message> and C<to>; and these keys
of C<input>: each checkbox, C<description>, C<datasource>, C<name>,
C<title_placeholder>, C<body_form> and C<display>.  Each other key goes on to
the template.

=back

Returns ArrayRef, a PSGI response: the page of the wizard, or the response of
a request that is not from an admin.

=cut

sub post_wizard ($query) {
    if ( my $denied = check_user_is_admin($query) ) { return $denied }

    $query->{failure} //= -1;

    # Get the existing post types
    my $forms = Trog::Themes::themed_templates_in_dir( "forms", 'text/html', 1 );

    # Sticky checkboxes.  Nothing is submitted on a fresh GET, so fall back to
    # the defaults rather than rendering everything unticked.
    my $in      = $query->{input} // {};
    my %checked = map { $_ => ( $query->{wizard_submitted} ? $in->{$_} : $wizard_checked_by_default{$_} ) ? 'checked' : '' } @wizard_checkboxes;

    return Trog::Routes::HTML::index(
        {
            %$query,
            title             => 'tCMS Post Wizard',
            theme_dir         => Trog::Themes::td(),
            template          => 'post_wizard.tx',
            is_admin          => 1,
            forms             => $forms,
            forms_dir         => Trog::Themes::forms_dir(),
            types             => wizard_types_json($forms),
            type_names        => [ map { ( $_ =~ s/\.tx$//r ) } @$forms ],
            description       => wizard_description( $in->{description} ),
            datasources       => get_datasources(),
            datasource        => wizard_scalar( $in->{datasource} ),
            checked           => \%checked,
            name              => wizard_scalar( $in->{name} ),
            title_placeholder => wizard_scalar( $in->{title_placeholder} ),
            body_form         => wizard_scalar( $in->{body_form} ),
            display           => wizard_scalar( $in->{display} ),
            failure           => $query->{failure},
            message           => $query->{message} // '',
            to                => $query->{to}      // '',
        },
        undef,
        ['post.css'],
    );
}

=head2 wizard_reindex($name, $fields)

Bring the data model's idea of which custom fields are queryable into line with
what the post types on disk declare.

Every type's indexed fields, not just the one that was saved: two types can
declare a field of the same name, so reconciling against one of them alone would
have saving that type drop the other's index.

The type being saved is taken from the field list in hand rather than by reading
back the sidecar just written.  schema_for() caches on the mtime of the forms
directory, which has one second of resolution, so a read here can legitimately
land on the generation before this save.

Returns the error if there was one, and nothing if all was well.  A failure to
index is not a failure to create the post type: the type is written by this
point, works, and is only missing an optimization.

=cut

my sub wizard_reindex ( $name, $fields ) {    ## no critic (ProhibitSingleUseLexicalSubs) -- 22 lines, which would overcomplicate post_wizard_save()
    my %indexed = map { $_->{name} => 1 } grep { $_->{indexed} } @$fields;

    my $this_type = "$name.tx";
    foreach my $form ( @{ Trog::Themes::themed_templates_in_dir( 'forms', 'text/html', 1 ) } ) {
        next if $form eq $this_type;
        $indexed{$_} = 1 foreach @{ Trog::DataModule::indexed_fields_for($form) };
    }

    local $@;
    eval {
        my $data = Trog::Data->new( Trog::Config::get() );
        $data->index_fields( sort keys %indexed );
        1;
    } or do {
        my $error = $@;
        WARN("Could not reconcile custom field indexes: $error");
        return $error;
    };

    return;
}

my sub wizard_fail ( $query, $message ) {
    WARN($message);
    return post_wizard(
        {
            %$query,
            wizard_submitted => 1,
            failure          => 1,
            message          => $message,
        }
    );
}

my sub wizard_field_html ($field) {    ## no critic (ProhibitSingleUseLexicalSubs) -- 23 lines, which would overcomplicate wizard_template()
    my ( $n, $t, $l, $p ) = @$field{qw{name type label placeholder}};
    my $required = $field->{required} ? 'required ' : '';

    if ( $t eq 'relation' ) {

        # 'all' relations aren't stored, so there is nothing to edit.
        return '' if $field->{relation_mode} eq 'all';

        # Left empty on purpose: post_relations.js fills it from
        # /api/posts_of_form, so the picker can't go stale against the
        # generated template.
        return qq|            $l<br /><select ${required}class="cooltext relation-picker" name="$n" data-relation-form="$field->{relation_form}" data-selected="<: \$post.$n :>"></select>\n|;
    }

    return qq|            $l<br /><textarea ${required}class="cooltext" name="$n" placeholder="$p"><: \$post.$n :></textarea>\n|
      if $t eq 'textarea';

    return qq|            <label for="<: \$post.id :>-$n">$l<input id="<: \$post.id :>-$n" class="coolcb" type="checkbox" name="$n" value="1" <: if ( \$post.$n ) { "checked" } :> /></label><br />\n|
      if $t eq 'checkbox';

    return qq|            $l<br /><input ${required}class="cooltext" type="$t" name="$n" placeholder="$p" value="<: \$post.$n :>" />\n|;
}

=head2 wizard_template

Assemble the actual .tx file, following the shape of the hand-written forms:
a display half guarded by !$post.addpost, and an edit half guarded by $can_edit.

=cut

my sub wizard_template ( $query, $fields, $includes, $body_form, $datasource = '' ) {    ## no critic (ProhibitSingleUseLexicalSubs) -- 54 lines, which would overcomplicate post_wizard_save()
    my $placeholder = kolon_safe( $query->{title_placeholder} ) || 'Iowa Man Destroys Moon';

    # NOT escaped, on purpose.  Letting an admin write template code is the
    # entire point of the wizard, and it is no more privileged than the data
    # field of any post, which already gets run through render_it().  Both
    # sides of this route are behind the admin ACL.
    my $display = wizard_scalar( $query->{display} );

    my $out = "<!-- Generated by the tCMS Post Type Wizard.  Regenerating this type will overwrite any hand edits. -->\n";

    # A series can ask for its children to be tiled, which is a layout the
    # wrapper has to carry -- see how file.tx and series.tx do it.  Harmless
    # when the series hasn't asked, and it means a generated type gets tiling
    # for free rather than being the one kind of post that ignores the setting.
    $out .= qq|<div class="post <: \$style :> <: \$tiled ? 'tile' : '' :>">\n| if $query->{wrapper};
    $out .= qq|    : if ( !\$post.addpost ) {\n|;
    $out .= qq|        : include "post_title.tx";\n| if $query->{inc_post_title};
    $out .= qq|        : include "post_tags.tx";\n|  if $query->{inc_post_tags};
    $out .= "$display\n"                             if $display;
    $out .= qq|    : }\n|;

    # A datasource can say its posts are built rather than written, in which
    # case an editor would be a form saving something nobody can edit -- and
    # for Trog::DataSource::Virt, one that writes a real post to sit alongside
    # the synthesized ones and collide with them.
    if ( !datasource_editable($datasource) ) {
        $out .= qq|</div>\n| if $query->{wrapper};
        return $out;
    }

    $out .= qq|\n|;
    $out .= qq|    : if ( \$can_edit ) {\n|;
    $out .= qq|        <div class="postedit">\n|;
    $out .= qq|        : include "edit_head.tx";\n|;
    $out .= qq|        <form class="Submissions" action="/post/save" method="POST" enctype="multipart/form-data">\n|;
    $out .= qq|            Title *<br /><input required class="cooltext" type="text" name="title" placeholder="$placeholder" value="<: \$post.title :>" />\n|
      if $query->{inc_title_input};
    foreach my $field (@$fields) { $out .= wizard_field_html($field) }

    foreach my $include (@$includes) {
        $out .= qq|            : include "$wizard_includes{$include}";\n|;
    }

    # Always last, and never optional: this is what carries the post body, the
    # app/to/id/form hiddens and the submit button.
    $out .= qq|            : include "$body_form";\n|;
    $out .= qq|        </form>\n|;
    $out .= qq|        : include "edit_foot.tx";\n|;
    $out .= qq|        </div>\n|;
    $out .= qq|    : }\n|;
    $out .= qq|</div>\n| if $query->{wrapper};
    return $out;
}

=head2 post_wizard_save($query)

Implements POST /admin/wyzzerdd/save.  Admin only.

Writes a new post type template into whichever forms directory is currently in
use, along with a JSON sidecar naming its custom fields so that
Trog::DataModule::schema_for will merge it over the base post schema, so the
type's own fields survive validation at save time.

    my $response = Trog::Routes::HTML::post_wizard_save($query);

=over 4

=item query - HashRef - the request.  It reads C<user> and C<user_acls>,
C<tpsgi>, and C<input>, the form of the wizard: C<name>, C<overwrite>,
C<datasource>, C<description>, C<display>, C<title_placeholder>,
C<body_form>, the checkboxes, and the C<param_*> arrays that wizard_fields()
reads.  It always ticks the checkboxes of a title, a visibility and acls.

=back

Returns ArrayRef, a PSGI response: the page of post_wizard() with the outcome,
or the response of a request that is not from an admin.  A failure, such as a
name that is not valid, a type that exists without C<overwrite>, a datasource
that is not on disk, or a write that fails, shows the page with the reason.

=cut

sub post_wizard_save ($query) {
    if ( my $denied = check_user_is_admin($query) ) { return $denied }

    # Anchored capture rather than a substitution, so anything containing a '/'
    # or a '..' simply fails to match instead of being silently scrubbed into
    # something that still escapes the directory.
    # Not up for discussion, so set whatever the form sent.  A post with no
    # visibility gets an undef pushed into its tags by process, which is a tag
    # nothing matches -- so the post is invisible to everyone but an admin, for
    # no reason anybody chose.  A title and a set of acls are equally
    # non-negotiable: every other form has them, and a type whose editor cannot
    # set them produces posts nobody can title or restrict.
    my %form = ( %{ $query->{input} }, map { $_ => 1 } @wizard_mandatory );

    my ($name) = wizard_scalar( $form{name} ) =~ m/^([\w-]+)$/;
    return wizard_fail( $query, "Post type names may only contain letters, numbers, '-' and '_'." ) unless $name;

    # Whichever forms dir is in use: the theme's if it has one, the stock one
    # otherwise.  Never mkdir it -- silently conjuring a forms/ dir inside a
    # theme is not something an admin asked for by pressing this button.
    my $dir = Trog::Themes::forms_dir();

    # -d only.  A -w here would check mode bits against our uid, which says
    # nothing about read-only mounts, ACLs or immutable flags -- and it is the
    # files, not the directory, that get written.  The eval around the two
    # spew_utf8 calls below reports the real errno when a write actually fails.
    return wizard_fail( $query, "Forms directory '$dir' does not exist." ) unless -d $dir;

    my $tx_file   = "$dir/$name.tx";
    my $json_file = "$dir/$name.json";

    my $overwriting = -e $tx_file;
    return wizard_fail( $query, "Post type '$name.tx' already exists.  Tick 'Overwrite' if you meant to replace it." )
      if $overwriting && !$form{overwrite};

    # Whitelisted against what is actually on disk: this name goes into a
    # sidecar and is require()d later, so a regex is not enough.
    my $datasource = wizard_scalar( $form{datasource} );
    if ( $datasource && List::Util::none { $_ eq $datasource } @{ get_datasources() } ) {
        return wizard_fail( $query, "'$datasource' is not a datasource I can find." );
    }

    my $fields = wizard_fields( \%form );

    my @includes  = grep { $form{$_} } @wizard_include_order;
    my $body_form = wizard_scalar( $form{body_form} ) eq 'form_multi.tx' ? 'form_multi.tx' : 'form_common.tx';

    my $spec = wizard_sidecar(
        $name, $fields, \@includes, $body_form, $datasource,
        {
            description       => wizard_description( $form{description} ),
            display           => wizard_scalar( $form{display} ),
            title_placeholder => wizard_scalar( $form{title_placeholder} ),
            map { $_ => $form{$_} ? 1 : 0 } qw{wrapper inc_post_title inc_post_tags},
        }
    );

    local $@;
    eval {
        Path::Tiny::path($tx_file)->spew_utf8( wizard_template( \%form, $fields, \@includes, $body_form, $datasource ) );
        Path::Tiny::path($json_file)->spew_utf8( JSON::MaybeXS->new( pretty => 1, canonical => 1 )->encode($spec) );
        1;
    } or return wizard_fail( $query, "Failed to write post type '$name': $@" );

    INFO("Post type '$name' written to $tx_file by $query->{user}");

    # Whatever the data model makes of an indexed field, it wants the whole
    # picture rather than this type's share of it -- see wizard_reindex.
    my $index_error = wizard_reindex( $name, $fields );
    return wizard_fail( $query, "Post type '$name' was written, but indexing its fields failed: $index_error" ) if $index_error;

    # Nothing else is needed to publish a new type: themed_templates_in_dir()
    # re-reads
    # the directory every call, and Xslate resolves includes lazily, so both the
    # wizard's own list and the series child_form dropdown pick it up on the
    # next request without a restart.  Overwriting an *existing* type is another
    # matter -- that changes how already-rendered anonymous pages should look.
    if ($overwriting) {
        $query->{tpsgi}->add_post_close_callback(
            sub {
                $query->{tpsgi}->invalidate_renders('html');
            }
        );
    }

    return post_wizard(
        {
            %$query,
            wizard_submitted => 1,
            failure          => 0,
            message          => "Created post type '$name.tx'.",
            to               => '/admin/wyzzerdd',
        }
    );
}

=head2 short_error($error)

An error as a person should see it: the first line, without the file and line
number Perl glued onto the end.

    my $why = join( "\n", map { short_error($_) } @errors );

=over 4

=item error - Str - the error, or an object that becomes one as a string.  It
defaults to an empty string.

=back

add() dies with an arrayref of validation errors precisely so that they arrive
clean, but a failure further down -- a write that could not land, say -- is an
ordinary string die, and Carp::Always decorates those with the entire call
stack.  That whole thing used to go to the user.

The undecorated original is logged; this is only what reaches the banner.

Returns Str, the first line of the error, without its location.

=cut

sub short_error ( $error = '' ) {
    $error = "$error";
    $error =~ s/\n.*//s;
    $error =~ s/\s+at\s+\S+\s+line\s+\d+\.?\s*$//;
    return $error;
}

# What a type's template says about the parts of it the wizard emits itself
# rather than through %wizard_includes: the wrapper div, and the two canned
# blocks which go in the display half rather than in the editor.
#
# Undef when the template cannot be read at all, which is what leaves the
# sidecar as the fallback rather than making it a second opinion.  The template
# is what actually renders, so where the two disagree it is the template which
# is telling the truth.
my sub wizard_display_of ($form) {    ## no critic (ProhibitSingleUseLexicalSubs) -- 26 lines, which would overcomplicate wizard_types()
    my $path = Trog::Themes::themed_file_in_dir( 'forms', $form, 'text/html', 1 );
    return undef unless $path;

    my $template = eval { File::Slurper::read_text($path) };
    return undef unless defined $template;

    my %shown = (
        inc_post_title => $template =~ m/^\s*:\s*include\s+"post_title\.tx"/m ? 1 : 0,
        inc_post_tags  => $template =~ m/^\s*:\s*include\s+"post_tags\.tx"/m  ? 1 : 0,
        wrapper        => 0,
    );

    # The wrapper is the first thing a type that has one emits, ahead of any
    # Kolon at all -- see wizard_template.  So only the first line with
    # anything on it is asked, and a type which opens with its own markup or its
    # own directive is one that ticked the box off.
    foreach my $line ( split( /\n/, $template ) ) {
        next                if $line =~ m/^\s*$/;
        next                if $line =~ m/^\s*<!--/;
        $shown{wrapper} = 1 if $line =~ m/^\s*<div\s+class="post\b/;
        last;
    }

    return \%shown;
}

# The custom fields of a type, as rows the wizard would have submitted.
my sub wizard_fields_of ( $schema, $meta, $includes = {} ) {    ## no critic (ProhibitSingleUseLexicalSubs) -- 72 lines, which would overcomplicate wizard_types()
    my $properties = $schema->{properties} // {};
    my %required   = map { $_ => 1 } @{ $schema->{required} // [] };
    my $relations  = $meta->{'x-tcms-relations'};
    $relations = {} unless Ref::Util::is_hashref($relations);

    # Whatever the canned blocks this type includes already collect.  These are
    # real fields of the type and really are in its schema, but nobody typed
    # them into the wizard, and offering them back as custom fields is how
    # ticking 'Preview image upload' and listing 'preview' as a text field came
    # to be the same thing said twice.
    my %canned;
    foreach my $include ( keys(%$includes) ) {
        my $collects = Trog::DataModule::include_schema_for($include)->{properties};
        next unless Ref::Util::is_hashref($collects);
        $canned{$_} = 1 foreach keys(%$collects);
    }

    my @fields;
    foreach my $name ( sort keys(%$properties) ) {

        # Only what this type added.  Everything in the base post schema belongs
        # to every post and was never a wizard field, and everything a canned
        # block collects belongs to the block rather than to the type.
        next if exists $Trog::DataModule::post_schema{properties}{$name};
        next if $canned{$name};

        my $property = $properties->{$name};
        next unless Ref::Util::is_hashref($property);

        push(
            @fields,
            {
                name          => $name,
                type          => $property->{'x-tcms-input'}       // 'text',
                label         => $property->{'x-tcms-label'}       // '',
                placeholder   => $property->{'x-tcms-placeholder'} // '',
                required      => $required{$name}              ? 1 : 0,
                private       => $property->{'x-tcms-private'} ? 1 : 0,
                indexed       => $property->{'x-tcms-indexed'} ? 1 : 0,
                relation_form => $property->{'x-tcms-relation-form'} // '',
                relation_mode => 'one',
            }
        );
    }

    # A relation pulling in every post of its target type stores nothing, so it
    # has no property to have been found above -- it exists only as a relations
    # entry with no 'from'.
    foreach my $name ( sort keys(%$relations) ) {
        my $relation = $relations->{$name};
        next unless Ref::Util::is_hashref($relation);
        next if $relation->{from};

        push(
            @fields,
            {
                name          => $name,
                type          => 'relation',
                label         => '',
                placeholder   => '',
                required      => 0,
                private       => 0,
                indexed       => 0,
                relation_form => $relation->{form} // '',
                relation_mode => 'all',
            }
        );
    }

    return \@fields;
}

=head2 wizard_display_from_template($form)

Recover a generated type's display template from the template itself.

For types written before the wizard started recording it in the sidecar.  Only
attempted for a file carrying the generated marker, and only between the two
lines wizard_template puts around it, so this either finds exactly what was
submitted or finds nothing.  A hand-written type finds nothing, which is correct:
there is no wizard form that produces one.

=cut

my sub wizard_display_from_template ($form) {    ## no critic (ProhibitSingleUseLexicalSubs) -- 33 lines, which would overcomplicate wizard_types()
    my $path = Trog::Themes::themed_file_in_dir( 'forms', $form, 'text/html', 1 );
    return '' unless $path;

    my $template = eval { File::Slurper::read_text($path) };
    return '' unless defined $template;

    my @lines = split( /\n/, $template );

    # CORE::index because this package has an index() of its own -- the route
    # that renders every page.
    return '' if !@lines || CORE::index( $lines[0], 'Generated by the tCMS Post Type Wizard' ) == -1;

    my ( @display, $inside );
    foreach my $line (@lines) {
        if ( !$inside ) {
            $inside = 1 if $line =~ m/^\s*:\s*if\s*\(\s*!\$post\.addpost\s*\)\s*\{\s*$/;
            next;
        }

        last if $line =~ m/^\s*:\s*\}\s*$/;

        # The includes the wizard emitted, which are checkboxes rather than
        # anything the admin typed into the display box.
        next if $line =~ m/^\s*:\s*include\s+"/;

        push( @display, $line );
    }

    my $display = join( "\n", @display );
    $display =~ s/^\s+|\s+$//g;
    return $display;
}

=head2 wizard_types($forms)

Every post type on disk, in the shape the wizard's form is in.

    my $types = Trog::Routes::HTML::wizard_types($forms);

=over 4

=item forms - ArrayRef[Str] - the templates of the post types, such as
C<blog.tx>

=back

Returns HashRef, by template, of HashRef: the state of the form of the wizard
for that type.

This is the other direction from wizard_sidecar: it reads a type back out and
says what the wizard would have had to be told to produce it, so that picking one
from the dropdown can put the form into that state.

Everything but the display template and the canned includes comes out of the
sidecar.  The display comes out of the sidecar too for anything written since it
started being recorded there, and is read back out of the template itself
otherwise -- see wizard_display_from_template, and note that a hand-written type
will often yield nothing, which is honest: there is no wizard form that produces
it.

The includes always come out of the template, via
Trog::DataModule::includes_for(), since only a generated sidecar ever recorded
them.  That is also what tells the field list apart from the checkboxes: a
preview image is a field of every type which includes preview.tx, so it is that
box being ticked rather than a custom field somebody added.

=cut

sub wizard_types ($forms) {
    my %types;

    foreach my $form (@$forms) {
        my $schema = Trog::DataModule::schema_for($form);
        my $meta   = Trog::DataModule::type_meta_for($form);
        my $type   = $meta->{'x-tcms-post-type'};
        $type = {} unless Ref::Util::is_hashref($type);

        # What the editor actually splices in, which for a hand-written type is
        # the only account there is -- nothing but a generated sidecar records
        # the list.  Keyed on the template name, which is what %wizard_includes
        # maps a checkbox to.
        my %includes = map { $_ => 1 } @{ Trog::DataModule::includes_for($form) };

        my $display = $type->{display};
        $display = wizard_display_from_template($form) unless $display;

        # The wrapper div and the two blocks which belong to a type's display
        # half rather than to its editor.  Same reading as the includes, and for
        # the same reason: a hand-written type recorded none of it, and the
        # generated ones written before these were recorded did not either.
        my $shown = wizard_display_of($form) // { map { $_ => $type->{$_} ? 1 : 0 } @wizard_display_checkboxes };

        $types{$form} = {
            name        => ( $form =~ s/\.tx$//r ),
            description => $type->{description} // '',
            display     => $display             // '',

            # An include like any other -- see the bottom of wizard_template.  The
            # sidecar is the fallback, for a datasource type with no editor at all.
            body_form         => ( List::Util::first { $includes{$_} } qw{form_multi.tx form_common.tx} ) // $type->{body_form} // 'form_common.tx',
            datasource        => $meta->{'x-tcms-datasource'} // '',
            title_placeholder => $type->{title_placeholder}   // '',
            generated         => $type->{generated} ? 1 : 0,

            # The wizard's own checkboxes, every one of them an answer about
            # what the template does rather than about what the sidecar says.
            %$shown,
            ( map { $_ => $includes{ $wizard_includes{$_} } ? 1 : 0 } @wizard_optional_includes ),

            fields => wizard_fields_of( $schema, $meta, \%includes ),
        };
    }

    return \%types;
}

=head2 wizard_types_json($forms)

wizard_types() as JSON, safe to drop into a script element.

    my $json = wizard_types_json($forms);

=over 4

=item forms - ArrayRef[Str] - the templates of the post types

=back

Returns Str, the JSON.  Returns C<{}>, with a warning, when the types cannot be
described.

Every '<' is escaped, which is still valid JSON and means the string cannot
close the element it is sitting in -- a display template is full of markup, and
one containing the characters that end a script tag would otherwise end it.

=cut

sub wizard_types_json ($forms) {
    my $json = eval { JSON::MaybeXS->new( canonical => 1 )->encode( wizard_types($forms) ) };
    if ( !defined $json ) {
        WARN("Could not describe the existing post types: $@");
        return '{}';
    }

    $json =~ s/</\\u003c/g;
    return $json;
}

=head2 wizard_description($description)

A post type's description, as it goes into the sidecar.

Free text rather than template source: it is shown to whoever picks the type in
the wizard, and rendered as text, so the only thing to do to it is keep it a
sane length and stop it being something other than a string.

    my $description = wizard_description( $in->{description} );

=over 4

=item description - Str - the description.  It defaults to an empty string.
A reference, such as the ArrayRef of a repeated field, becomes an empty string.

=back

Returns Str, the description, cut to $wizard_description_max characters.

=cut

our $wizard_description_max = 2048;

sub wizard_description ( $description = '' ) {
    $description = wizard_scalar($description);
    $description = substr( $description, 0, $wizard_description_max ) if length($description) > $wizard_description_max;
    return $description;
}

=head2 kolon_safe($string)

Make a submitted string safe to splice into a generated Kolon template.
Newlines have to go, as a ':' at the start of a line is a Kolon directive, and
the angle brackets have to go so that '<:' can never be reassembled.  It also
escapes C<&> and C<">.

    my $label = kolon_safe( $labels->[$index] );

=over 4

=item string - Str - the submitted string.  It defaults to an empty string.  A
reference becomes an empty string.

=back

Returns Str, the string with each run of newlines as one space, and C<&>,
C<< < >>, C<< > >> and C<"> as HTML entities.

=cut

sub kolon_safe ( $string = '' ) {
    $string = wizard_scalar($string);
    $string =~ s/[\r\n]+/ /g;
    $string =~ s/&/&amp;/g;
    $string =~ s/</&lt;/g;
    $string =~ s/>/&gt;/g;
    $string =~ s/"/&quot;/g;
    return $string;
}

=head2 wizard_fields($query)

Zip the parallel param_* arrays submitted by the wizard back into a list of
field definitions.  Every row always submits exactly one of each param, so the
arrays stay aligned even when a row is left blank.

    my $fields = wizard_fields( \%form );

=over 4

=item query - HashRef - the form of the wizard, not the request.  It reads
C<param_name>, C<param_type>, C<param_label>, C<param_placeholder>,
C<param_required>, C<param_relation_form>, C<param_relation_mode>,
C<param_private> and C<param_indexed>, each a Str or an ArrayRef.

=back

A row is dropped when its name is blank or not valid, when the name came
before, or when it is the name of a core attribute of a post or a reserved
name.  A type that is not known becomes C<text>, and so does a relation with
no valid target type.

Returns ArrayRef[HashRef], the fields, each with the keys C<name>, C<type>,
C<label>, C<placeholder>, C<required>, C<relation_form>, C<relation_mode>,
C<private> and C<indexed>.

=cut

sub wizard_fields ($query) {
    my $names   = Trog::Utils::coerce_array( $query->{param_name} );
    my $types   = Trog::Utils::coerce_array( $query->{param_type} );
    my $labels  = Trog::Utils::coerce_array( $query->{param_label} );
    my $phs     = Trog::Utils::coerce_array( $query->{param_placeholder} );
    my $reqs    = Trog::Utils::coerce_array( $query->{param_required} );
    my $rforms  = Trog::Utils::coerce_array( $query->{param_relation_form} );
    my $rmodes  = Trog::Utils::coerce_array( $query->{param_relation_mode} );
    my $private = Trog::Utils::coerce_array( $query->{param_private} );
    my $indexed = Trog::Utils::coerce_array( $query->{param_indexed} );

    my ( @fields, %seen );
    foreach my $index ( 0 .. $#$names ) {
        my ($fname) = lc( wizard_scalar( $names->[$index] ) ) =~ m/^([[:lower:]][[:lower:]\d_]{0,31})$/;

        # Blank and bogus rows just get dropped.
        next unless $fname;
        next if $seen{$fname}++;

        # Never let a custom field shadow a core post attribute.
        next if exists $Trog::DataModule::post_schema{properties}{$fname};
        next if List::Util::any { $fname eq $_ } @wizard_reserved;

        my $type = wizard_scalar( $types->[$index] );
        $type = 'text' unless $wizard_field_types{$type};

        # A relation is only a relation if it names a target type that looks
        # like one; anything else falls back to being a plain text field.
        my ($rform) = wizard_scalar( $rforms->[$index] ) =~ m/^([\w-]+\.tx)$/;
        my $rmode = wizard_scalar( $rmodes->[$index] ) eq 'all' ? 'all' : 'one';
        $type = 'text' if $type eq 'relation' && !$rform;

        push(
            @fields,
            {
                name          => $fname,
                type          => $type,
                label         => kolon_safe( $labels->[$index] ) || ucfirst($fname),
                placeholder   => kolon_safe( $phs->[$index] ),
                required      => wizard_scalar( $reqs->[$index] ) ? 1 : 0,
                relation_form => $rform,
                relation_mode => $rmode,
                private       => wizard_scalar( $private->[$index] ) ? 1 : 0,
                indexed       => wizard_scalar( $indexed->[$index] ) ? 1 : 0,
            }
        );
    }
    return \@fields;
}

=head2 wizard_sidecar($name, $fields, $includes, $body_form, $datasource, $extra)

Turn the wizard's field list into the post type's JSON sidecar: an OpenAPIv3
object schema describing what this type ingests, with the wizard's own UI
metadata hung off x- extension keys so there's only one file to keep in sync.

Trog::DataModule::schema_for() merges this over the base post schema.

    my $spec = wizard_sidecar( $name, $fields, \@includes, $body_form, $datasource, \%extra );

=over 4

=item name - Str - the name of the post type, without C<.tx>

=item fields - ArrayRef[HashRef] - the fields, as wizard_fields() returns them

=item includes - ArrayRef[Str] - the checkboxes of the includes that are
ticked, such as C<inc_tags>

=item body_form - Str - C<form_common.tx> or C<form_multi.tx>

=item datasource - Str - the name of a Trog::DataSource module, or an empty
string, which is the default, for none

=item extra - HashRef - what else the wizard was told: C<description>,
C<display>, C<title_placeholder>, C<wrapper>, C<inc_post_title> and
C<inc_post_tags>.  It defaults to an empty HashRef.

=back

Returns HashRef, the sidecar, ready to encode as JSON.

=cut

sub wizard_sidecar ( $name, $fields, $includes, $body_form, $datasource = '', $extra = {} ) {
    my %properties;
    my @required;

    my %relations;

    foreach my $field (@$fields) {

        # A relation pulling in every post of its target type isn't a field the
        # post stores at all -- it is purely something injected at render, so
        # it gets a relations entry and no property.
        if ( $field->{type} eq 'relation' && $field->{relation_mode} eq 'all' ) {
            $relations{ $field->{name} } = { form => $field->{relation_form} };
            next;
        }

        my $property = { %{ $wizard_field_types{ $field->{type} } } };
        $property->{'x-tcms-input'}       = $field->{type};
        $property->{'x-tcms-label'}       = $field->{label};
        $property->{'x-tcms-placeholder'} = $field->{placeholder} if ( $field->{placeholder} // q{} ) ne q{};

        # Only written when it is true: a field is public unless it says so,
        # and a sidecar full of x-tcms-private:false reads like the opposite.
        $property->{'x-tcms-private'} = JSON::MaybeXS::true() if $field->{private};

        # Likewise unindexed unless asked for.  The sidecar is the declaration;
        # post_wizard_save() reconciles the data model against it.
        $property->{'x-tcms-indexed'} = JSON::MaybeXS::true() if $field->{indexed};

        if ( $field->{type} eq 'relation' ) {
            $property->{'x-tcms-relation-form'} = $field->{relation_form};

            # The stored field holds a UUID; the resolved post lands beside it.
            $relations{"$field->{name}_post"} = { form => $field->{relation_form}, from => $field->{name} };
        }

        $properties{ $field->{name} } = $property;
        push( @required, $field->{name} ) if $field->{required};
    }

    # Everything the wizard was told, so that picking this type again puts the
    # form back the way it was.  It all lives under x-tcms-post-type, which
    # schema_for() strips before validation -- the validator sees properties and
    # required and nothing else, so none of this can affect whether a post saves.
    my %spec = (
        'x-tcms-post-type' => {
            name        => $name,
            generated   => JSON::MaybeXS::true(),
            generator   => 'Trog::Routes::HTML::post_wizard_save',
            body_form   => $body_form,
            includes    => [ map { $wizard_includes{$_} } @$includes ],
            description => $extra->{description} // '',
            display     => $extra->{display}     // '',

            # The checkboxes which are not includes, and so are not recoverable
            # from the list above.
            wrapper           => $extra->{wrapper}        ? JSON::MaybeXS::true() : JSON::MaybeXS::false(),
            inc_post_title    => $extra->{inc_post_title} ? JSON::MaybeXS::true() : JSON::MaybeXS::false(),
            inc_post_tags     => $extra->{inc_post_tags}  ? JSON::MaybeXS::true() : JSON::MaybeXS::false(),
            title_placeholder => $extra->{title_placeholder} // '',
        },
        type       => 'object',
        properties => \%properties,
    );
    $spec{required}            = \@required  if @required;
    $spec{'x-tcms-relations'}  = \%relations if %relations;
    $spec{'x-tcms-datasource'} = $datasource if $datasource;

    return \%spec;
}

# basically a file rewrite rule for themes

=head2 icon($query)

Implements the /img/icon/* routes.

Serves a themed icon, falling back to the stock one.  A rewrite rule with extra
steps, essentially, so that themes can replace individual icons.

    my $response = Trog::Routes::HTML::icon($query);

=over 4

=item query - HashRef - the request.  It reads C<route>, the path of the icon
under img/icon, C<tpsgi>, and C<start>, C<streaming>, C<ranges>,
C<last_fetched> and C<deflate>, to serve the file.

=back

Returns ArrayRef, the PSGI response of the file, from TPSGI's serve().

=cut

sub icon ($query) {
    my $path  = $query->{route};
    my $tpath = Trog::Themes::themed( 'img/icon' . $path );
    return $query->{tpsgi}->serve( $path, $tpath, $query->{start}, $query->{streaming}, $query->{ranges}, $query->{last_fetched}, $query->{deflate} );
}

=head2 bundle($query)

Implements /bundle/{version}/{names}.js, the scripts of a page as one response.
See Trog::Bundle.

The body of a bundle is the same at a given href, so the browser keeps it.  An
href with an old version is redirected to the current one, so a page that was
cached before a script changed still gets its scripts.

It serves only a list that a route declared, and is a 404 for any other list,
even one of real scripts.  TCMS::build_routes() declares the C<scripts> and
C<authenticated_scripts> of every route at startup, and finish_render() declares
the list of each page that it links.  Both take the lists from the routing
table, so a URL cannot name a list for this route to build.

    my $response = Trog::Routes::HTML::bundle($query);

=over 4

=item query - HashRef - the request.  It reads C<< input->{names} >>, the
names of the scripts without C<.js>, joined by C<+>; C<route>, to compare with
the current href of the bundle; and C<tpsgi>.

=back

Returns ArrayRef, a PSGI response: the JavaScript with status 200, a redirect
to the current href, or 404 for a list that no route declared.

=cut

sub bundle ($query) {
    my $bundle = Trog::Bundle::served( map { "$_.js" } split( /[+]/, $query->{input}{names} ) );
    return $query->{tpsgi}->notfound($query) unless $bundle;
    return $query->{tpsgi}->redirect( $bundle->{href} ) if $query->{route} ne $bundle->{href};
    return [
        200,
        [
            'Content-type'  => 'text/javascript',
            'Cache-Control' => $Trog::Vars::cache_control{static},
        ],
        [ $bundle->{body} ],
    ];
}

=head2 totp_qr($query)

Implements the /totp/* routes.

Serves the QR code generated when a user enables TOTP.  These live outside
www/, so they go out through serve() rather than the static file handler --
handing someone else's enrollment QR out to the world would be handing them the
shared secret.

    my $response = Trog::Routes::HTML::totp_qr($query);

=over 4

=item query - HashRef - the request.  It reads C<route>, whose last part is
the name of the file under totp/, C<tpsgi>, and C<start>, C<streaming>,
C<ranges>, C<last_fetched> and C<deflate>, to serve the file.

=back

Returns ArrayRef, the PSGI response of the file, from TPSGI's serve().

=cut

sub totp_qr ($query) {
    my $fname = basename( $query->{route} );

    # For authenticated content, we have to now do a serve().
    return $query->{tpsgi}->serve(
        "totp/$fname",
        "totp/$fname",
        $query->{start},
        $query->{streaming},
        $query->{ranges},
        $query->{last_fetched},
        $query->{deflate},
    );
}

=head2 rss_style($query)

Implements /styles/rss-style.xsl.

The XSL stylesheet which makes the RSS feed legible in a browser.

rss-style.tx pulls the header and footer in with component(), which works here
where an include directive would not: the output is XSL rather than HTML, so
the two are rendered separately and composed, and the header is asked for
without a doctype.

    my $response = Trog::Routes::HTML::rss_style($query);

=over 4

=item query - HashRef - the request.  It reads C<port>, which it changes to
start with C<:>, and C<lang>.  Each other key goes on to the template.

=back

Returns ArrayRef, a PSGI response with status 200, whose body is the XSL.

=cut

sub rss_style ($query) {
    $query->{port} = ":$query->{port}" if $query->{port};
    return Trog::Renderer->render(
        template    => 'rss-style.tx',
        contenttype => 'text/xsl',
        data        => { %$query, title_select => 'rss/channel/title', lang => $query->{lang} },
        code        => 200,
    );
}

=head2 finish_render($template, $vars, %headers)

Render a full page, as opposed to a component.

Fills in the defaults every page needs (lang, title, status code, content type,
cache control), resolves stylesheet and script names through the theme, makes
their paths absolute, and hands the lot to Trog::Renderer.

The page's own template asks for the header and footer with component(), so the
resolved stylesheet and script lists are passed on to Trog::Component::Header
rather than being rendered into a string here.

Just about everything in this module ends up here; index() is the usual way in.

    return finish_render( $tmpl, \%vars, %headers );

=over 4

=item template - Str - the template of the page, such as C<index.tx>

=item vars - HashRef - the data for the template.  It reads and sets C<lang>,
C<title>, C<stylesheets>, C<print_styles>, C<contenttype>, C<cachecontrol>
and C<code>, which default as above.  It reads C<dispatcher>, the route, for
its scripts, C<user>, and C<tpsgi>.  It sets C<scripts>.

=item headers - Hash - more headers of the response

=back

Returns ArrayRef, the PSGI response of the page.

=cut

sub finish_render ( $template, $vars, %headers ) {

    #XXX default vars that need to be pulled from config
    $vars->{lang}         //= 'en-US';
    $vars->{title}        //= 'tCMS';
    $vars->{stylesheets}  //= [];
    $vars->{print_styles} //= [qw{structure.css print.css}];

    # Theme-ize the paths
    $vars->{stylesheets}  = [ @{ build_themed_styles( $vars->{stylesheets} ) } ];
    $vars->{print_styles} = [ @{ build_themed_styles( $vars->{print_styles} ) } ];

    # From the route, and never from the request.
    my $route  = $vars->{dispatcher} // {};
    my $bundle = Trog::Bundle::scripts( Trog::Bundle::page_scripts( @{ $route->{'x-tcms-scripts'} // [] }, $vars->{user} ? @{ $route->{'x-tcms-authenticated_scripts'} // [] } : () ) );
    $vars->{scripts} = [ $bundle->{href} ];
    Trog::Bundle::save( $vars->{tpsgi}, $bundle );

    # Add in avatars.css, it's special
    push( @{ $vars->{stylesheets} }, "/styles/avatars.css" );

    # Absolute-ize the paths for stylesheets
    @{ $vars->{stylesheets} }  = map { CORE::index( $_, '/' ) == 0 ? $_ : "/$_" } @{ $vars->{stylesheets} };
    @{ $vars->{print_styles} } = map { CORE::index( $_, '/' ) == 0 ? $_ : "/$_" } @{ $vars->{print_styles} };

    # TODO Smash together the stylesheets and minify

    $vars->{contenttype}  //= $Trog::Vars::content_types{html};
    $vars->{cachecontrol} //= $Trog::Vars::cache_control{revalidate};

    $vars->{code} ||= 200;

    # %headers was accepted and then ignored, which nothing noticed because
    # nothing passed any.  index() passes one now, to expire the feedback cookie
    # once its message has been rendered.
    return Trog::Renderer->render(
        template    => $template,
        data        => $vars,
        contenttype => 'text/html',
        code        => $vars->{code},
        ( %headers ? ( headers => \%headers ) : () ),
    );
}

1;
