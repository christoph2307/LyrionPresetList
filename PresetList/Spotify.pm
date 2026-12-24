package Plugins::PresetList::Spotify;

# Spotify artists on presets, through the Spotty plugin: the list of an
# artist's albums (only real albums: no singles, compilations or guest
# appearances), sorted by name with numbers in order ("Folge 2" before
# "Folge 10"), cached per player (kept in the plugin's cache file across
# restarts, and refreshed in the background twice a day).
#
# Only Spotty's public-looking entry points are used:
# Plugins::Spotty::Plugin->getAPIHandler($client), its artistAlbums/artist
# calls, and Plugins::Spotty::OPML::album for an album's tracks.

use strict;

use Time::HiRes;

use Slim::Utils::Cache;
use Slim::Utils::Log;
use Slim::Utils::Timers;
use Slim::Utils::PluginManager;
use Slim::Utils::Strings qw(cstring);

use constant CACHE_TTL     => 12 * 3600;   # refresh an artist's albums (in the background) after this
use constant ALBUM_GROUPS  => 'album';     # Spotify include_groups: albums only
use constant EXTRA_GROUPS  => 'single,compilation';    # also, for episode lists
use constant MAX_ALBUMS    => 500;         # per artist and kind (Spotty asks 50 per request)
use constant RETRY_FIRST   => 60;          # an empty answer: ask again after this, then twice as long ...
use constant RETRY_MAX     => 3600;        # ... up to an hour
use constant GAP           => 3;           # seconds between two artists asked from Spotify
use constant LIMIT_PAUSE   => 120;         # pause after Spotify's "rate limit exceeded"

# Spotify allows only a few requests in a short time, and Spotty asks for
# all pages of an artist's albums at once. So artists are asked one after
# another with a pause between them, each artist's albums are kept for all
# players, and after an empty answer or a rate limit the waits get longer.

my $log = logger('plugin.presetlist');

my %cache;       # "|$uri|$groups" => { time => ..., albums => [ { name, uri, image } ], fails => n }
my %fetching;    # same key => [ callbacks ]
my @queue;       # [ client, uri, groups ], asked one after another
my $busy;        # an artist is being asked now
my $pausedUntil = 0;
my $onChange;    # called when the cache changed (to save it)

sub onChange { $onChange = shift }

# the cache, to be saved: only real answers (not empty ones kept for a retry)
sub snapshot {
	return { map { $_ => $cache{$_} } grep { @{ $cache{$_}->{albums} || [] } } keys %cache };
}

sub restore {
	my $saved = shift;

	return unless ref $saved eq 'HASH';

	for my $key (keys %$saved) {
		my $entry = $saved->{$key};
		next unless ref $entry eq 'HASH' && ref $entry->{albums} eq 'ARRAY' && $entry->{time};
		next unless $key =~ /^\|/;    # (older caches were kept per player)
		$cache{$key} ||= $entry;
	}
}

sub available {
	return 0 unless Slim::Utils::PluginManager->isEnabled('Plugins::Spotty::Plugin');
	return Plugins::Spotty::Plugin->can('getAPIHandler') ? 1 : 0;
}

sub isArtist {
	my $url = shift || return 0;
	return $url =~ /^spotify:artist:[A-Za-z0-9]+$/ ? 1 : 0;
}

# a Spotify link or URI, as typed or pasted in the settings
# ("https://open.spotify.com/intl-de/artist/ID?si=..." or "spotify:artist:ID")
# -> ('artist', 'spotify:artist:ID'), or (type, undef) for other kinds
sub parseLink {
	my $text = shift;

	return unless defined $text;

	if ($text =~ m{open\.spotify\.com/(?:[^/]+/)*?(artist|album|playlist|track|show|episode)/([A-Za-z0-9]+)}i
		|| $text =~ /^\s*spotify:(artist|album|playlist|track|show|episode):([A-Za-z0-9]+)\s*$/i) {
		my ($type, $id) = (lc $1, $2);
		return ($type, $type eq 'artist' ? "spotify:artist:$id" : undef);
	}

	return;
}

sub _api {
	my $client = shift;
	return unless $client && available();
	return Plugins::Spotty::Plugin->getAPIHandler($client);
}

sub _key { join('|', '', $_[0], $_[1]) }

sub _stale {
	my $entry = shift;
	return !$entry || time() - $entry->{time} > CACHE_TTL;
}

# albums first, then the others, each in natural order (no album twice)
sub _combine {
	my %seen;
	my @all = grep { !$seen{ $_->{uri} }++ } map { @{ $_ || [] } } @_;
	return [ map { $_->[1] } sort { $a->[0] cmp $b->[0] } map { [ naturalKey($_->{name}), $_ ] } @all ];
}

# The albums of an artist, from the cache if there; cb gets
# [ { name, uri, image } ]. $all: also singles and compilations (to find
# the entries of an episode list).
sub albums {
	my ($client, $uri, $cb, $all) = @_;

	_get($client, $uri, ALBUM_GROUPS, sub {
		my $albums = shift;
		return $cb->($albums) unless $all;
		_get($client, $uri, EXTRA_GROUPS, sub { $cb->(_combine($albums, shift)) });
	});
}

# the albums if cached, else undef (and start fetching them)
sub cachedAlbums {
	my ($client, $uri, $all) = @_;

	my @groups = $all ? (ALBUM_GROUPS, EXTRA_GROUPS) : (ALBUM_GROUPS);
	my @lists;

	for my $groups (@groups) {
		my $cached = $cache{ _key($uri, $groups) };
		_queue($client, $uri, $groups) if _stale($cached);
		push @lists, $cached ? $cached->{albums} : undef;
	}

	return undef if grep { !defined } @lists;
	return $all ? _combine(@lists) : $lists[0];
}

sub _get {
	my ($client, $uri, $groups, $cb) = @_;

	my $cached = $cache{ _key($uri, $groups) };

	if ($cached) {
		$cb->($cached->{albums});
		_queue($client, $uri, $groups) if _stale($cached);    # refresh quietly
		return;
	}

	_queue($client, $uri, $groups, $cb);
}

# ask Spotify for an artist's albums, after the ones before
sub _queue {
	my ($client, $uri, $groups, $cb) = @_;

	my $key = _key($uri, $groups);

	if (!_api($client)) {
		$cb->([]) if $cb;
		return;
	}

	my $known = exists $fetching{$key};
	push @{ $fetching{$key} ||= [] }, $cb if $cb;
	return if $known;    # already waiting or on its way

	push @queue, [ $client, $uri, $groups ];
	_next();
}

sub _rateLimited {
	return 1 if time() < $pausedUntil;
	my $limited = eval { Slim::Utils::Cache->new->get('spotty_rate_limit_exceeded') };
	return $limited ? 1 : 0;
}

sub _next {
	return if $busy || !@queue;

	if (_rateLimited()) {
		my $wait = $pausedUntil > time() ? $pausedUntil - time() : LIMIT_PAUSE;
		$busy = 1;
		Slim::Utils::Timers::setTimer(undef, Time::HiRes::time() + $wait, sub { $busy = 0; _next() });
		return;
	}

	my ($client, $uri, $groups) = @{ shift @queue };
	my $key = _key($uri, $groups);
	my $api = _api($client);

	if (!$api) {
		$_->([]) for grep { $_ } @{ delete $fetching{$key} || [] };
		return _next();
	}

	$busy = 1;
	main::INFOLOG && $log->info("Asking Spotify for the $groups of $uri");

	$api->artistAlbums(sub {
		my $result = shift;

		my @albums = map {
			{ name => $_->{name}, uri => $_->{uri}, image => $_->{image} }
		} grep { ref $_ && $_->{uri} && defined $_->{name} } @{ ref $result eq 'ARRAY' ? $result : [] };

		@albums = map { $_->[1] } sort { $a->[0] cmp $b->[0] } map { [ naturalKey($_->{name}), $_ ] } @albums;

		my $old = $cache{$key};

		if (@albums) {
			$cache{$key} = { time => time(), albums => \@albums };
			$onChange->() if $onChange;
		}
		else {
			# empty: an error, a rate limit, or nothing there. Keep what we
			# had, and ask again later, each time waiting twice as long.
			my $fails = ($old && $old->{fails} || 0) + 1;
			my $delay = RETRY_FIRST * 2 ** ($fails - 1);
			$delay = RETRY_MAX if $delay > RETRY_MAX;
			$cache{$key} = {
				time   => time() - CACHE_TTL + $delay,
				albums => $old ? $old->{albums} : [],
				fails  => $fails,
			};
			if (_rateLimited() || (Plugins::Spotty::API->can('hasError429') && Plugins::Spotty::API->hasError429)) {
				$pausedUntil = time() + LIMIT_PAUSE;
				$log->warn("Spotify's rate limit was reached: waiting " . LIMIT_PAUSE . " s before asking again");
			}
		}

		my $albums = $cache{$key}->{albums};
		$_->($albums) for grep { $_ } @{ delete $fetching{$key} || [] };

		Slim::Utils::Timers::setTimer(undef, Time::HiRes::time() + GAP, sub { $busy = 0; _next() });
	}, {
		uri     => $uri,
		include => $groups,
		limit   => MAX_ALBUMS,
	});
}

# sort key: case-insensitive, numbers compared by value
sub naturalKey {
	my $key = lc(shift // '');
	$key =~ s/(\d+)/sprintf('%012d', $1)/ge;
	return $key;
}

# Find an artist by name (e.g. a series title); cb gets { name, uri } or
# nothing. Prefers an exact name match over Spotify's first hit.
sub searchArtist {
	my ($client, $name, $cb) = @_;

	my $api = _api($client) || return $cb->();

	$api->search(sub {
		my $result  = shift;
		my @artists = grep { ref $_ && $_->{uri} && isArtist($_->{uri}) } @{ ref $result eq 'ARRAY' ? $result : [] };

		my ($exact) = grep { lc($_->{name} // '') eq lc($name) } @artists;
		my $artist  = $exact || $artists[0];

		$cb->($artist ? { name => $artist->{name}, uri => $artist->{uri} } : undef);
	}, {
		query => $name,
		type  => 'artist',
		limit => 10,
	});
}

# the artist's name, for the preset's text
sub artistName {
	my ($client, $uri, $cb) = @_;

	my $api = _api($client) || return $cb->();

	$api->artist(sub {
		my $artist = shift;
		$cb->(ref $artist ? $artist->{name} : undef);
	}, { uri => $uri });
}

# presetlistspotify items uri:spotify:album:ID - the tracks of one album
sub albumFeed {
	my ($client, $cb, $args) = @_;

	my $uri = $args->{params}->{uri} || '';

	if ($uri !~ /^spotify:album:[A-Za-z0-9]+$/ || !available()) {
		return $cb->({ items => [ { name => cstring($client, 'PLUGIN_PRESETLIST_EMPTY'), type => 'text' } ] });
	}

	Plugins::Spotty::OPML::album($client, sub {
		my $feed = shift;
		$feed = { items => $feed } if ref $feed eq 'ARRAY';
		$feed->{query} = { uri => $uri };    # keep the album when browsing deeper
		$cb->($feed);
	}, {}, { uri => $uri });
}

sub clearCache { %cache = () }

# (for the tests)
sub _reset { %cache = (); %fetching = (); @queue = (); $busy = 0; $pausedUntil = 0 }

sub cachedCount { scalar grep { @{ $cache{$_}->{albums} || [] } } keys %cache }

1;
