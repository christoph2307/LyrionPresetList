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

use Slim::Utils::Log;
use Slim::Utils::PluginManager;
use Slim::Utils::Strings qw(cstring);

use constant CACHE_TTL     => 12 * 3600;   # refresh an artist's albums (in the background) after this
use constant ALBUM_GROUPS  => 'album';     # Spotify include_groups: albums only
use constant ALL_GROUPS    => 'album,single,compilation,appears_on';    # for episode lists
use constant MAX_ALBUMS    => 10_000;
use constant RETRY_EMPTY   => 60;          # seconds until an empty answer is asked again

my $log = logger('plugin.presetlist');

my %cache;       # "$clientId|$uri" => { time => ..., albums => [ { name, uri, image } ] }
my %fetching;    # same key => [ callbacks ]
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

sub _key { join('|', $_[0] ? $_[0]->id : '', $_[1], $_[2] || ALBUM_GROUPS) }

# The albums of an artist, from the cache if there; cb gets
# [ { name, uri, image } ]. $all: also singles, compilations and albums the
# artist appears on (to find the entries of an episode list).
sub albums {
	my ($client, $uri, $cb, $all) = @_;

	my $groups = $all ? ALL_GROUPS : ALBUM_GROUPS;
	my $cached = $cache{ _key($client, $uri, $groups) };

	if ($cached) {
		$cb->($cached->{albums});
		_fetch($client, $uri, undef, $groups) if time() - $cached->{time} > CACHE_TTL;    # refresh quietly
		return;
	}

	_fetch($client, $uri, $cb, $groups);
}

# the albums if cached, else undef (and start fetching them)
sub cachedAlbums {
	my ($client, $uri, $all) = @_;

	my $groups = $all ? ALL_GROUPS : ALBUM_GROUPS;
	my $cached = $cache{ _key($client, $uri, $groups) };

	if (!$cached || time() - $cached->{time} > CACHE_TTL) {
		_fetch($client, $uri, undef, $groups);
	}

	return $cached ? $cached->{albums} : undef;
}

sub _fetch {
	my ($client, $uri, $cb, $groups) = @_;

	$groups ||= ALBUM_GROUPS;
	my $key = _key($client, $uri, $groups);
	my $api = _api($client);

	if (!$api) {
		$cb->([]) if $cb;
		return;
	}

	my $waiting = $fetching{$key};
	push @{ $fetching{$key} ||= [] }, $cb if $cb;
	$fetching{$key} ||= [];
	return if $waiting;    # already on its way

	main::INFOLOG && $log->info("Fetching the albums of $uri");

	$api->artistAlbums(sub {
		my $result = shift;

		my @albums = map {
			{ name => $_->{name}, uri => $_->{uri}, image => $_->{image} }
		} grep { ref $_ && $_->{uri} && defined $_->{name} } @{ ref $result eq 'ARRAY' ? $result : [] };

		@albums = map { $_->[1] } sort { $a->[0] cmp $b->[0] } map { [ naturalKey($_->{name}), $_ ] } @albums;

		# an empty answer may be an error: keep what we had, and ask again
		# in a minute rather than after hours
		if (@albums) {
			$cache{$key} = { time => time(), albums => \@albums };
			$onChange->() if $onChange;
		}
		elsif (!$cache{$key}) {
			$cache{$key} = { time => time() - CACHE_TTL + RETRY_EMPTY, albums => [] };
		}

		my $albums = $cache{$key}->{albums};
		$_->($albums) for @{ delete $fetching{$key} || [] };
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

sub cachedCount { scalar grep { @{ $cache{$_}->{albums} || [] } } keys %cache }

1;
