package Plugins::PresetList::Plugin;

# Preset Lists for Lyrion Music Server
#
# A preset button normally plays whatever is saved on it. For the preset
# slots chosen in this plugin's settings, the button instead opens a list of
# the folder or playlist saved on it; the listener picks one item to play.
#
# How it works: every preset button on every player ends up in the server's
# button function "playPreset" (remote 1-9/0 held, Boom and Radio preset
# keys, Touch preset buttons). The plugin replaces that function and calls
# the original for all slots it does not handle.
#
# Squeezebox Radio, Touch and other SqueezePlay players draw their own
# screens, so the server cannot open a list there. For them the plugin offers
# the "PresetList" applet (jive/PresetList), installable from the player's
# Settings > Advanced > Applet Installer. The applet asks "presetlist check"
# on each preset key press and opens "presetlistslotN items" for list slots,
# or its own big-cover view ("presetlistfolder items" for an album's tracks).
#
# Folder lists are cached in memory (per folder, checked against the folder's
# modification time, cleared on every library rescan) and prepared in the
# background for the folders on list presets.

use strict;
use base qw(Slim::Plugin::OPMLBased);

use File::Basename qw(dirname);
use File::Spec::Functions qw(catfile);
use Digest::MD5 qw(md5_hex);
use Scalar::Util qw(blessed);
use Storable ();
use Time::HiRes;

use Slim::Buttons::Common;
use Slim::Control::Jive;
use Slim::Control::Request;
use Slim::Control::XMLBrowser;
use Slim::Formats::XML;
use Slim::Music::Info;
use Slim::Player::Client;
use Slim::Utils::Log;
use Slim::Utils::Prefs;
use Slim::Utils::Misc;
use Slim::Utils::Strings qw(cstring);
use Slim::Utils::Timers;

use Plugins::PresetList::Spotify;

my $log = Slim::Utils::Log->addLogCategory({
	category     => 'plugin.presetlist',
	defaultLevel => 'WARN',
	description  => 'PLUGIN_PRESETLIST',
});

my $prefs       = preferences('plugin.presetlist');
my $serverPrefs = preferences('server');

$prefs->init({
	listSlots => [],    # preset numbers 1..10 that show a list
	bigCovers  => 1,        # Radio/Touch: show albums/files as big covers
	coverStyle => 'large',  # 'large': cover only, full height; 'titled': smaller cover with title
	press      => 'play',   # cover view, knob press: 'play' the album, or 'open' its tracks
	filters    => {},       # preset number => "Folge, -Kinofilm" (album name filter)
	episodes   => {},       # preset number => episode list, one per line (chooses and orders)
});

use constant MAX_COVERS      => 500;    # entries sent to the Radio's cover view
use constant WARM_DELAY      => 0.05;   # seconds between folders while warming the cache
use constant WARM_SUBFOLDERS => 1;      # warm the preset folder and this many levels below

use constant SAVE_DELAY       => 10;           # seconds: write the cache file this long after a change
use constant REFRESH_EVERY    => 6 * 3600;     # check the lists (Spotify, folders) in the background this often
use constant COVER_WARM_DELAY => 0.2;          # seconds between covers while preparing them
use constant CACHE_VERSION    => 1;
use constant ANNOUNCE_DELAY   => 2;            # seconds: tell the players this long after a change

my %folderCache;     # folder URL => { mtime => ..., entries => [ ... ] }
my %sourceType;      # preset URL => 'folder' | 'playlist' | '' (so answers never touch the disks)
my @coverQueue;      # paths of covers to prepare at the players' size
my %coverQueued;
my %coverWarmed;
my $coverBusy;
my $coverAuthWarned;
my @warmQueue;       # [ folder URL, depth ]
my %warmQueued;

my $originalPlayPreset;

use constant APPLET_NAME    => 'PresetList';
use constant APPLET_VERSION => '2.3.0';
use constant APPLET_PATH    => 'presetlist/PresetListApplet.zip';

sub initPlugin {
	my $class = shift;

	$originalPlayPreset = $Slim::Buttons::Common::functions{'playPreset'};
	Slim::Buttons::Common::setFunction('playPreset', \&playPreset);

	# list presets are set on the settings page only: holding a preset
	# button (Radio, other players, apps) must not save something else on them
	_guardPresets();

	if (main::WEBUI) {
		require Plugins::PresetList::Settings;
		Plugins::PresetList::Settings->new;
	}

	# For the Radio applet: does a preset show a list?
	Slim::Control::Request::addDispatch(['presetlist', 'check'], [1, 1, 1, \&cliCheck]);

	# For the Radio applet: the stamps of all list presets of a player. The
	# Radio subscribes to it and gets it again whenever a list changed.
	Slim::Control::Request::addDispatch(['presetlist', 'changes'], [1, 1, 1, \&cliChanges]);
	# (a notification without a player, so that nothing else reacts to it:
	# the player's own status updates react to anything sent for a player)
	Slim::Control::Request::addDispatch(['presetlist', 'changed', '_playerid'], [0, 0, 0, undef]);

	# The Radio reports what it has stored (shown on the settings page). Sent
	# without a player, so that nothing else on the server reacts to it.
	Slim::Control::Request::addDispatch(['presetlist', 'status'], [0, 0, 1, \&cliStatus]);

	# One list command per preset, so the Radio can browse into subfolders.
	for my $slot (1 .. 10) {
		my $cmd   = "presetlistslot$slot";
		my $query = sub {
			Slim::Control::XMLBrowser::cliQuery($cmd, sub { presetFeed($_[0], $_[1], $_[2], { slot => $slot }) }, $_[0]);
		};
		Slim::Control::Request::addDispatch([$cmd, 'items', '_index', '_quantity'], [1, 1, 1, $query]);
		Slim::Control::Request::addDispatch([$cmd, 'playlist', '_method'],          [1, 1, 1, $query]);
	}

	# The tracks of one folder, for the Radio's cover view.
	my $folderQuery = sub {
		Slim::Control::XMLBrowser::cliQuery('presetlistfolder', \&folderParamFeed, $_[0]);
	};
	Slim::Control::Request::addDispatch(['presetlistfolder', 'items', '_index', '_quantity'], [1, 1, 1, $folderQuery]);
	Slim::Control::Request::addDispatch(['presetlistfolder', 'playlist', '_method'],          [1, 1, 1, $folderQuery]);

	# The tracks of one Spotify album, for the Radio's cover view.
	my $spotifyQuery = sub {
		Slim::Control::XMLBrowser::cliQuery('presetlistspotify', \&Plugins::PresetList::Spotify::albumFeed, $_[0]);
	};
	Slim::Control::Request::addDispatch(['presetlistspotify', 'items', '_index', '_quantity'], [1, 1, 1, $spotifyQuery]);
	Slim::Control::Request::addDispatch(['presetlistspotify', 'playlist', '_method'],          [1, 1, 1, $spotifyQuery]);

	# Cache: clear after a rescan, prepare the preset folders when players connect.
	Slim::Control::Request::subscribe(\&_onRescanDone, [['rescan'], ['done']]);
	Slim::Control::Request::subscribe(\&_onClient,     [['client'], ['new', 'reconnect']]);
	Slim::Utils::Timers::setTimer(undef, Time::HiRes::time() + 30, sub { warmCache() });

	# Keep the lists across restarts, refresh them now and then in the background.
	_loadCache();
	Plugins::PresetList::Spotify::onChange(\&_cacheChanged);

	# Tell the Radios when what they show changes.
	$serverPrefs->setChange(sub { _announce() }, 'presets');
	$prefs->setChange(sub { _announce() }, qw(listSlots bigCovers coverStyle press filters episodes));
	Slim::Utils::Timers::setTimer(undef, Time::HiRes::time() + REFRESH_EVERY, \&_refresh);

	# Offer the Radio applet in the players' Applet Installer.
	Slim::Control::Jive::registerExtensionProvider('presetlist', \&appletProvider);
	if (main::WEBUI) {
		require Slim::Web::Pages;
		Slim::Web::Pages->addRawDownload('^' . APPLET_PATH, catfile(dirname(__FILE__), 'jive', 'PresetListApplet.zip'), 'binary');
		Slim::Web::Pages->addPageFunction(qr{^plugins/PresetList/folders\.json}, \&Plugins::PresetList::Settings::foldersJSON);
	}

	# Also offer the lists under My Apps (web UI, apps, Radio/Touch menus).
	$class->SUPER::initPlugin(
		feed   => \&topLevel,
		tag    => 'presetlist',
		menu   => 'apps',
		is_app => 1,
		weight => 50,
	);
}

sub shutdownPlugin {
	Slim::Buttons::Common::setFunction('playPreset', $originalPlayPreset) if $originalPlayPreset;
	Slim::Control::Request::unsubscribe(\&_onRescanDone);
	Slim::Control::Request::unsubscribe(\&_onClient);
	_saveCache();
}

sub getDisplayName { 'PLUGIN_PRESETLIST' }

# ---------------------------------------------------------------------------
# Button

sub playPreset {
	my ($client, $button, $digit) = @_;

	my $slot   = (defined $digit && $digit =~ /^\d+$/) ? ($digit == 0 ? 10 : $digit) : 0;
	my $preset = $slot ? _preset($client, $slot) : undef;
	my $source = isListSlot($client, $slot) ? _listSource($preset) : undef;

	if (!$source) {
		return $originalPlayPreset->(@_) if $originalPlayPreset;
		return;
	}

	my $title = $preset->{text} || cstring($client, 'PLUGIN_PRESETLIST_PRESET') . " $slot";
	main::INFOLOG && $log->info("Showing preset $slot ($source) as a list: $preset->{URL}");

	# Players whose screen is drawn by the player itself (Radio, Touch,
	# Controller, piCorePlayer/Jivelite): the server cannot open a list on
	# them. With the PresetList applet installed this is never reached for
	# list presets (the applet opens the list); without it, give a hint.
	if ($client->display->isa('Slim::Display::NoDisplay')) {
		$client->showBriefly({
			line => [ $title, cstring($client, 'PLUGIN_PRESETLIST_OPEN_IN_APPS') ],
			jive => {
				type => 'popupplay',
				text => [ $title, cstring($client, 'PLUGIN_PRESETLIST_OPEN_IN_APPS') ],
			},
		}, { duration => 5 });
		return;
	}

	Slim::Buttons::Common::pushModeLeft($client, 'xmlbrowser', {
		title    => $title,
		modeName => "PresetList$slot",
		url      => \&presetFeed,
		item     => { passthrough => [ { slot => $slot } ] },
	});
}

# ---------------------------------------------------------------------------
# Feeds (used by the button on players with a server-drawn display, and by
# My Apps everywhere)

sub topLevel {
	my ($client, $cb) = @_;

	my @items;

	for my $slot (sort { $a <=> $b } @{ playerPref($client, 'listSlots') || [] }) {
		my $preset = _preset($client, $slot) || next;
		my $source = _listSource($preset)    || next;
		my $name   = cstring($client, 'PLUGIN_PRESETLIST_PRESET') . " $slot: " . ($preset->{text} || $preset->{URL});

		push @items, {
			name        => $name,
			type        => $source eq 'link' ? 'link' : 'playlist',
			url         => \&presetFeed,
			passthrough => [ { slot => $slot } ],
		};
	}

	@items = ({ name => cstring($client, 'PLUGIN_PRESETLIST_NOTHING'), type => 'text' }) unless @items;

	$cb->({ items => \@items });
}

sub presetFeed {
	my ($client, $cb, $args, $pt) = @_;

	my $slot   = $pt->{slot};
	my $preset = _preset($client, $slot);
	my $source = _listSource($preset) || '';

	if ($source eq 'folder') {
		return folderFeed($client, sub {
			my $feed  = shift;
			my @items = grep { $_->{type} ne 'text' } @{ $feed->{items} || [] };
			@items    = @{ selectEntries($client, $slot, \@items) };
			@items    = ({ name => cstring($client, 'PLUGIN_PRESETLIST_EMPTY'), type => 'text' }) unless @items;
			$cb->({ %$feed, items => \@items });
		}, $args, { url => $preset->{URL} });
	}
	if ($source eq 'spotify') {
		return spotifyFeed($client, $cb, $slot, $preset->{URL});
	}
	if ($source eq 'playlist') {
		return playlistFeed($client, $cb, $args, { url => $preset->{URL} });
	}

	if ($source eq 'link') {
		return Slim::Formats::XML->getFeedAsync(
			sub { $cb->($_[0]) },
			sub { $cb->({ items => [ { name => $_[0], type => 'text' } ] }) },
			{
				url    => $preset->{URL},
				client => $client,
				($preset->{parser} ? (parser => $preset->{parser}) : ()),
			},
		);
	}

	$cb->({ items => [ {
		name => sprintf(cstring($client, 'PLUGIN_PRESETLIST_NO_LIST'), $slot),
		type => 'text',
	} ] });
}

# ---------------------------------------------------------------------------
# Radio applet support

# presetlist check slot:N [stamp:...] [large_size:N small_size:N]
#   -> list:1 cmd:presetlistslotN title:... stamp:... [view:covers item_loop...]
#   -> list:1 same:1 stamp:...    when the Radio's copy (stamp) is still right
#   -> list:0
# The Radio keeps the lists it got and opens them at once on the next press;
# it asks with the stamp of its copy, and gets the list only if it changed.
sub cliCheck {
	my $request = shift;
	my $client  = $request->client;
	my $slot    = $request->getParam('slot') || 0;

	adoptLegacy($client);
	_rememberSizes($client, $request->getParam('large_size'), $request->getParam('small_size'));

	my $answer = checkAnswer($client, $slot);
	my $stamp  = $request->getParam('stamp');

	if ($answer->{list} && !$answer->{pending} && defined $stamp && $stamp eq $answer->{stamp}) {
		$request->addResult('list',  1);
		$request->addResult('same',  1);
		$request->addResult('stamp', $answer->{stamp});
		return $request->setStatusDone;
	}

	for my $key (qw(list cmd title stamp pending view count cover_style press)) {
		$request->addResult($key, $answer->{$key}) if defined $answer->{$key};
	}

	my $i = 0;
	for my $entry (@{ $answer->{items} || [] }) {
		for my $field (grep { defined $entry->{$_} } qw(name type url coverid icon open_cmd open_key open_value)) {
			$request->addResultLoop('item_loop', $i, $field, $entry->{$field});
		}
		$i++;
	}

	$request->setStatusDone;
}

# What the Radio gets for a preset: { list, cmd, title, stamp, and for the
# cover view: view, items, count, cover_style, press }; pending: the covers are
# still being prepared (the Radio shows the plain list this time).
# Answers at once from the cache, and prepares what is missing.
sub checkAnswer {
	my ($client, $slot) = @_;

	my $preset = ($slot =~ /^\d+$/ && $slot >= 1 && $slot <= 10) ? _preset($client, $slot) : undef;
	my $source = isListSlot($client, $slot) ? _listSource($preset) : undef;

	return { list => 0, stamp => '0' } unless $source;

	my %answer = (
		list  => 1,
		cmd   => "presetlistslot$slot",
		title => $preset->{text} || cstring($client, 'PLUGIN_PRESETLIST_PRESET') . " $slot",
	);

	if ($prefs->get('bigCovers') && $source =~ /^(?:folder|spotify)$/) {
		my $entries;

		if ($source eq 'folder') {
			$entries = _cachedEntries($preset->{URL});
			_queueWarm($preset->{URL}, 0) unless $entries;
			$entries = $entries && [ map { _coverEntry($_) } @$entries ];
		}
		else {
			my $albums = Plugins::PresetList::Spotify::cachedAlbums($client, $preset->{URL}, hasEpisodes($client, $slot));
			$entries = $albums && [ map { _spotifyEntry($_) } @$albums ];
		}

		if (!$entries) {
			$answer{pending} = 1;
		}
		else {
			my @covers = @{ selectEntries($client, $slot, [ grep { $_->{type} =~ /^(?:folder|track|album)$/ } @$entries ]) };

			# albums or single files (e.g. audio books) with covers
			if (grep { $_->{coverid} || $_->{icon} } @covers) {
				splice @covers, MAX_COVERS if @covers > MAX_COVERS;
				$answer{view}        = 'covers';
				$answer{items}       = \@covers;
				$answer{count}       = scalar @covers;
				$answer{cover_style} = $prefs->get('coverStyle') || 'large';
				$answer{press}       = $prefs->get('press') || 'play';

				_warmCovers($client, \@covers, $answer{cover_style});
			}
		}
	}

	$answer{stamp} = _stamp(\%answer);

	return \%answer;
}

# a short fingerprint of an answer: changes whenever anything shown changes
sub _stamp {
	my $answer = shift;

	my @parts = map { "$_=" . ($answer->{$_} // '') } qw(list cmd title pending view cover_style press);
	for my $entry (@{ $answer->{items} || [] }) {
		push @parts, join("\x1e", map { $entry->{$_} // '' } qw(name type url coverid icon open_cmd open_key open_value));
	}

	my $text = join("\x1f", @parts);
	utf8::encode($text) if utf8::is_utf8($text);

	return substr(md5_hex($text), 0, 16);
}

# a cover view entry for a folder entry (folders open as lists)
sub _coverEntry {
	my $entry = shift;

	return $entry unless $entry->{type} eq 'folder';

	return {
		%$entry,
		open_cmd   => 'presetlistfolder',
		open_key   => 'folder',
		open_value => $entry->{url},
	};
}

sub _spotifyEntry {
	my $album = shift;

	return {
		name       => $album->{name},
		type       => 'album',
		url        => $album->{uri},
		($album->{image} ? (icon => _proxiedImage($album->{image})) : ()),
		open_cmd   => 'presetlistspotify',
		open_key   => 'uri',
		open_value => $album->{uri},
	};
}

# remote images through this server's image proxy: the players' own
# fallback (mysqueezebox.com) is gone
sub _proxiedImage {
	my $url = shift;

	return $url unless main::WEBUI && $url && $url =~ /^https?:/;

	require Slim::Web::ImageProxy;
	my $proxied = Slim::Web::ImageProxy::proxiedImage($url);

	# resized covers as JPEG: much smaller and quicker for the Radio than PNG
	$proxied =~ s{/image\.(?:png|gif)$}{/image.jpg};

	return $proxied;
}

# the plain list of a Spotify artist's albums
sub spotifyFeed {
	my ($client, $cb, $slot, $uri) = @_;

	my $press = $prefs->get('press') || 'play';

	Plugins::PresetList::Spotify::albums($client, $uri, sub {
		my $albums = selectEntries($client, $slot, shift || []);

		my @items = map {
			my $album = $_;
			$press eq 'open'
				? {
					name          => $album->{name},
					type          => 'playlist',
					url           => \&Plugins::Spotty::OPML::album,
					passthrough   => [ { uri => $album->{uri} } ],
					favorites_url => $album->{uri},
					($album->{image} ? (image => $album->{image}) : ()),
				}
				: {
					name  => $album->{name},
					type  => 'audio',
					url   => $album->{uri},
					play  => $album->{uri},
					($album->{image} ? (image => $album->{image}) : ()),
				};
		} @$albums;

		@items = ({ name => cstring($client, 'PLUGIN_PRESETLIST_EMPTY'), type => 'text' }) unless @items;

		$cb->({ items => \@items });
	}, hasEpisodes($client, $slot));
}

# What a preset shows, from all its entries (anything with a name): with an
# episode list, exactly the listed entries in the list's order; otherwise the
# entries passing the name filter.
sub selectEntries {
	my ($client, $slot, $entries) = @_;

	if (hasEpisodes($client, $slot)) {
		my ($selected) = matchEpisodes($entries, episodesText($client, $slot));
		return $selected;
	}

	my $filter = nameFilter($client, $slot);
	return [ grep { $filter->($_->{name}) } @$entries ];
}

sub episodesText {
	my ($client, $slot) = @_;
	return (playerPref($client, 'episodes') || {})->{$slot // ''} // '';
}

sub hasEpisodes {
	my ($client, $slot) = @_;
	return scalar episodeLines(episodesText($client, $slot)) ? 1 : 0;
}

# Settings of each player's preset buttons (which show a list, filters,
# episode lists) are kept per player, and apply to that player only: a
# player nobody set up here keeps its presets exactly as they were.
sub playerPref {
	my ($client, $name) = @_;
	return $client ? $prefs->client($client)->get($name) : undef;
}

# Versions before 1.5 had one set of settings for all players. They belong
# to the Radio with the add-on: it gets them when it first asks for its
# lists (no other player is given them).
sub adoptLegacy {
	my $client = shift || return;

	my $slots = $prefs->get('listSlots');
	return unless ref $slots eq 'ARRAY' && @$slots;

	my $own = $prefs->client($client);
	if (!defined $own->get('listSlots')) {
		main::INFOLOG && $log->info('Moving the settings of older versions to ' . $client->name);
		$own->set(listSlots => $slots);
		$own->set(filters   => $prefs->get('filters')  || {}) unless defined $own->get('filters');
		$own->set(episodes  => $prefs->get('episodes') || {}) unless defined $own->get('episodes');
	}

	$prefs->set(listSlots => []);
	$prefs->set(filters   => {});
	$prefs->set(episodes  => {});
}

sub setPlayerPref {
	my ($client, $name, $value) = @_;
	return unless $client;    # never plugin-wide: that would reach other players
	return $prefs->client($client)->set($name, $value);
}

# the lines of an episode list: trimmed, without empty lines and # comments
sub episodeLines {
	my $text = shift // '';
	return grep { $_ ne '' && !/^#/ } map { s/^\s+|\s+$//gr } split /\r?\n/, $text;
}

# Match the lines of an episode list against entries (albums, folders,
# files) by name. A line matches: the entry with the same name (ignoring case
# and punctuation); else the entry with the same episode number ("Folge 12",
# "12: ...", "12"), the best title match among several; else the entry whose
# name contains the line's words. Returns ([ matched entries in line order ],
# [ lines without a match ], [ [ line, matched entry or undef ] per line ]).
sub matchEpisodes {
	my ($entries, $text) = @_;

	my @named = map { { entry => $_, norm => _normName($_->{name}), num => _episodeNumber($_->{name}) } }
		grep { defined $_->{name} } @$entries;

	my (@selected, @missing, @perLine);

	for my $line (episodeLines($text)) {
		my $entry = _matchLine(\@named, $line);

		if ($entry) { push @selected, $entry }
		else        { push @missing, $line }

		push @perLine, [ $line, $entry ];
	}

	return (\@selected, \@missing, \@perLine);
}

sub _matchLine {
	my ($named, $line) = @_;
	my @named = @$named;

	{
		my $norm = _normName($line);

		if (my ($exact) = grep { $_->{norm} eq $norm } @named) {
			return $exact->{entry};
		}

		my @words = grep { length($_) >= 3 && !/^\d+$/ } split / /, $norm;

		my $num = _episodeNumber($line);
		if (defined $num) {
			my @same = grep { defined $_->{num} && $_->{num} == $num } @named;
			if (@same) {
				my ($best) = sort { _overlap($b, \@words) <=> _overlap($a, \@words) } @same;
				return $best->{entry};
			}
		}

		if (@words) {
			my @all = grep { _overlap($_, \@words) == @words } @named;
			if (@all) {
				my ($best) = sort { length($a->{norm}) <=> length($b->{norm}) } @all;
				return $best->{entry};
			}
		}
	}

	return;
}

sub _normName {
	my $name = lc(shift // '');
	$name =~ s/[^\p{L}\p{N}]+/ /g;
	$name =~ s/^ +| +$//g;
	return $name;
}

# "Folge 12: ...", "Episode 12", "12 - ...", "12" -> 12
sub _episodeNumber {
	my $name = shift // '';
	return $1 + 0 if $name =~ /(?:folge|episode|teil|band|fall|nr|no|#)\s*\.?\s*(\d+)/i;
	return $1 + 0 if $name =~ /^\s*(\d+)\b/;
	return;
}

sub _overlap {
	my ($named, $words) = @_;
	my %have = map { $_ => 1 } split / /, $named->{norm};
	return scalar grep { $have{$_} } @$words;
}

# A preset's album name filter, from the settings: comma-separated words;
# "-word" hides names containing it; other words: only names containing one
# of them. Case is ignored.
sub nameFilter {
	my ($client, $slot) = @_;

	my $text = (playerPref($client, 'filters') || {})->{$slot // ''};
	return sub { 1 } unless defined $text && $text =~ /\S/;

	my (@only, @hide);
	for my $word (map { s/^\s+|\s+$//gr } split /,/, $text) {
		next if $word eq '' || $word eq '-';
		if ($word =~ /^-\s*(.+)/) { push @hide, lc $1 }
		else                       { push @only, lc $word }
	}

	return sub {
		my $name = lc(shift // '');
		return 0 if grep { index($name, $_) >= 0 } @hide;
		return 1 unless @only;
		return scalar grep { index($name, $_) >= 0 } @only;
	};
}

sub appletProvider {
	my $args = shift;

	my @res;

	if ($args->{type} eq 'applet') {
		push @res, {
			name    => APPLET_NAME,
			version => APPLET_VERSION,
			title   => Slim::Utils::Strings::string('PLUGIN_PRESETLIST'),
			desc    => Slim::Utils::Strings::string('PLUGIN_PRESETLIST_APPLET_DESC'),
			creator => 'PresetList',
			url     => Slim::Utils::Network::serverURL() . '/' . APPLET_PATH,
			relurl  => '/' . APPLET_PATH,
		};
	}

	$args->{cb}->(@{ $args->{pt} }, \@res);
}

sub folderFeed {
	my ($client, $cb, $args, $pt) = @_;

	folderEntries($pt->{url}, sub {
		my $entries = shift;
		my @items;

		for my $entry (@$entries) {
			my $image = $entry->{coverid} ? "/music/$entry->{coverid}/cover" : undef;

			if ($entry->{type} eq 'folder') {
				push @items, {
					name        => $entry->{name},
					type        => 'playlist',
					url         => \&folderFeed,
					passthrough => [ { url => $entry->{url} } ],
					($image ? (image => $image) : ()),
				};
			}
			elsif ($entry->{type} eq 'playlist') {
				push @items, {
					name        => $entry->{name},
					type        => 'playlist',
					url         => \&playlistFeed,
					passthrough => [ { url => $entry->{url} } ],
				};
			}
			elsif ($entry->{type} eq 'track') {
				push @items, {
					name  => $entry->{name},
					($entry->{artist} ? (line2 => $entry->{artist}) : ()),
					type  => 'audio',
					url   => $entry->{url},
					play  => $entry->{url},
					($image ? (image => $image) : ()),
				};
			}
		}

		@items = ({ name => cstring($client, 'PLUGIN_PRESETLIST_EMPTY'), type => 'text' }) unless @items;

		$cb->({ items => \@items });
	});
}

# presetlistfolder items folder:<url> - the list of one folder (Radio cover view)
sub folderParamFeed {
	my ($client, $cb, $args) = @_;

	my $url = $args->{params}->{folder};

	if (!$url || $url !~ /^(?:file|tmp):/i || !($folderCache{$url} || Slim::Music::Info::isDir($url))) {
		return $cb->({ items => [ { name => cstring($client, 'PLUGIN_PRESETLIST_EMPTY'), type => 'text' } ] });
	}

	folderFeed($client, sub {
		my $feed = shift;
		$feed->{query} = { folder => $url };    # keep the folder when browsing deeper
		$cb->($feed);
	}, $args, { url => $url });
}

# ---------------------------------------------------------------------------
# Folder cache

# The entries of a folder: [ { name, type (folder|track|playlist), url,
# coverid, artist } ], from the cache if there. The cache is not checked
# against the disk (that would wake sleeping disks): folders are read again
# after a library rescan and with "Prepare all lists and covers now".
sub folderEntries {
	my ($url, $cb) = @_;

	if (my $entries = _cachedEntries($url)) {
		return $cb->($entries);
	}

	my $mtime = _mtime($url);

	my $request = Slim::Control::Request::executeRequest(
		undef, [ 'musicfolder', 0, 10_000, "url:$url", 'tags:cu' ]
	);

	my $done = sub {
		my $loop = $_[0]->getResult('folder_loop') || [];
		my @entries;

		for my $entry (@$loop) {
			my $type      = $entry->{type} || '';
			my $entryUrl  = $entry->{url}  || next;

			if ($type eq 'folder') {
				push @entries, {
					name    => $entry->{filename},
					type    => 'folder',
					url     => $entryUrl,
					coverid => _firstCoverIn($entryUrl),
				};
			}
			elsif ($type eq 'playlist') {
				push @entries, { name => $entry->{filename}, type => 'playlist', url => $entryUrl };
			}
			elsif ($type eq 'track') {
				my $track = Slim::Schema->objectForUrl({ url => $entryUrl });
				push @entries, {
					name    => (blessed($track) && $track->can('title') && $track->title) || $entry->{filename},
					type    => 'track',
					url     => $entryUrl,
					coverid => $entry->{coverid} || (blessed($track) && $track->can('coverid') ? $track->coverid : undef),
					artist  => blessed($track) && $track->can('artistName') ? $track->artistName : undef,
				};
			}
		}

		if (defined $mtime) {
			$folderCache{$url} = { mtime => $mtime // 0, entries => \@entries };
			_cacheChanged();
		}

		$cb->(\@entries);
	};

	if ($request->isStatusProcessing) {
		$request->callbackFunction(sub { $done->($_[0]) });
	}
	else {
		$done->($request);
	}
}

sub _cachedEntries {
	my $url    = shift;
	my $cached = $folderCache{$url};
	return $cached ? $cached->{entries} : undef;
}

# forget what the presets are (after changes in the settings, a rescan)
sub forgetSources {
	%sourceType = ();
}

# Queue the folders on list presets of all connected players (and the folders
# below them) to be read into the cache, one at a time, in the background.
sub warmCache {
	my %seen;

	for my $client (Slim::Player::Client::clients()) {
		for my $slot (@{ playerPref($client, 'listSlots') || [] }) {
			my $preset = _preset($client, $slot) || next;
			my $source = _listSource($preset) || next;

			if ($source eq 'spotify') {
				Plugins::PresetList::Spotify::cachedAlbums($client, $preset->{URL}, hasEpisodes($client, $slot));
				next;
			}

			next unless $source eq 'folder';
			next if $seen{ $preset->{URL} }++;
			_queueWarm($preset->{URL}, 0);
		}
	}

	# once the lists are read, prepare their covers at the players' size
	Slim::Utils::Timers::killTimers(undef, \&_warmAllCovers);
	Slim::Utils::Timers::setTimer(undef, Time::HiRes::time() + 60, \&_warmAllCovers);
}

sub _warmAllCovers {
	for my $client (Slim::Player::Client::clients()) {
		checkAnswer($client, $_) for @{ playerPref($client, 'listSlots') || [] };
	}
}

sub _refresh {
	warmCache();
	Slim::Utils::Timers::killTimers(undef, \&_refresh);
	Slim::Utils::Timers::setTimer(undef, Time::HiRes::time() + REFRESH_EVERY, \&_refresh);
}

# ---------------------------------------------------------------------------
# Covers prepared at the size the Radio shows them: the server resizes each
# cover once and keeps it in its artwork cache, so the Radio gets small
# images at once (and never has to scale big ones itself).

# the Radio says which sizes it shows (large: cover only; small: with title)
sub _rememberSizes {
	my ($client, $large, $small) = @_;

	return unless $client;

	my %sizes;
	$sizes{large} = $large if defined $large && $large =~ /^\d{2,4}$/;
	$sizes{small} = $small if defined $small && $small =~ /^\d{2,4}$/;
	return unless %sizes;

	my $old = $prefs->client($client)->get('coverSizes') || {};
	return unless grep { ($old->{$_} // '') ne $sizes{$_} } keys %sizes;

	$prefs->client($client)->set('coverSizes', { %$old, %sizes });
}

sub _coverSize {
	my ($client, $style) = @_;
	my $sizes = $client && $prefs->client($client)->get('coverSizes') || {};
	return ($style || 'large') eq 'large' ? $sizes->{large} : $sizes->{small};
}

# The path the Radio asks for a cover at a size (as SqueezePlay builds it).
sub coverPath {
	my ($entry, $size) = @_;

	return unless $size;

	if (defined $entry->{coverid} && $entry->{coverid} =~ /^[0-9A-Fa-f-]+$/) {
		return "/music/$entry->{coverid}/cover_${size}x${size}_m";
	}

	if (defined $entry->{icon} && $entry->{icon} =~ m{^/}) {
		(my $path = $entry->{icon}) =~ s/^(.+)(\.[A-Za-z]+)/$1_${size}x${size}_m$2/;
		return $path;
	}

	return;
}

sub _warmCovers {
	my ($client, $entries, $style) = @_;

	return unless main::WEBUI;

	my $size = _coverSize($client, $style) || return;

	for my $entry (@$entries) {
		my $path = coverPath($entry, $size) || next;
		next if $coverWarmed{$path} || $coverQueued{$path}++;
		push @coverQueue, $path;
	}

	return if $coverBusy || !@coverQueue;

	$coverBusy = 1;
	Slim::Utils::Timers::setTimer(undef, Time::HiRes::time() + COVER_WARM_DELAY, \&_warmNextCover);
}

sub _warmNextCover {
	my $path = shift @coverQueue;

	if (!defined $path) {
		$coverBusy = 0;
		return;
	}

	delete $coverQueued{$path};

	my $next = sub {
		$coverWarmed{$path} = 1;
		Slim::Utils::Timers::setTimer(undef, Time::HiRes::time() + COVER_WARM_DELAY, \&_warmNextCover);
	};

	require Slim::Networking::SimpleAsyncHTTP;

	Slim::Networking::SimpleAsyncHTTP->new(
		sub {
			my $http = shift;
			main::DEBUGLOG && $log->is_debug && $log->debug("Prepared cover $path");
			$next->();
		},
		sub {
			my ($http, $error) = @_;
			if (($error // '') =~ /401/ && !$coverAuthWarned++) {
				$log->warn("Can't prepare the covers in advance: the server's web pages need a password");
			}
			main::INFOLOG && $log->is_info && $log->info("Could not prepare cover $path: " . ($error // ''));
			$next->();
		},
		{ timeout => 60 },
	)->get('http://127.0.0.1:' . ($serverPrefs->get('httpport') || 9000) . $path);
}

# ---------------------------------------------------------------------------
# The cache file: the lists survive a restart of the server

sub _cacheFile {
	my $dir = $serverPrefs->get('cachedir');
	return $dir && -d $dir ? catfile($dir, 'presetlist.cache') : undef;
}

sub _lastScan {
	my $time = eval { Slim::Music::Import->lastScanTime };
	return $time // '';
}

sub _loadCache {
	my $file = _cacheFile() || return;
	return unless -f $file;

	my $data = eval { Storable::retrieve($file) };

	if (!$data || ref $data ne 'HASH' || ($data->{version} || 0) != CACHE_VERSION) {
		$log->warn("Ignoring the cache file $file: " . ($@ || 'old format'));
		return;
	}

	# the folders' covers are only right for the library they were read from
	if (($data->{scan} // '') eq _lastScan() && ref $data->{folders} eq 'HASH') {
		%folderCache = %{ $data->{folders} };
		%sourceType  = %{ $data->{sources} } if ref $data->{sources} eq 'HASH';
	}

	Plugins::PresetList::Spotify::restore($data->{spotify});

	main::INFOLOG && $log->info('Loaded ' . scalar(keys %folderCache) . ' folders from the cache file');
}

sub _cacheChanged {
	Slim::Utils::Timers::killTimers(undef, \&_saveCache);
	Slim::Utils::Timers::setTimer(undef, Time::HiRes::time() + SAVE_DELAY, \&_saveCache);
	_announce();
}

# ---------------------------------------------------------------------------
# Pushing changes to the Radios

# presetlist changes [subscribe:0]
#   -> slot_loop: { slot, stamp, [pending] } for each list preset of the player
# The Radio fetches the lists whose stamp differs from its copy. Subscribed,
# it is sent again when "presetlist changed" is announced for the player.
sub cliChanges {
	my $request = shift;
	my $client  = $request->client;

	adoptLegacy($client);

	my $i = 0;
	for my $slot (1 .. 10) {
		next unless isListSlot($client, $slot);
		my $answer = checkAnswer($client, $slot);
		next unless $answer->{list};
		$request->addResultLoop('slot_loop', $i, 'slot',  $slot);
		$request->addResultLoop('slot_loop', $i, 'stamp', $answer->{stamp});
		$request->addResultLoop('slot_loop', $i, 'pending', 1) if $answer->{pending};
		$i++;
	}
	$request->addResult('count', $i);

	if (defined $request->getParam('subscribe')) {
		$request->registerAutoExecute(0, \&_changesFilter);
	}

	$request->setStatusDone;
}

# presetlist status player:ID version:V bytes:N sN:stored,total,failed,stamp ...
my %radioStatus;    # player id => { time, version, bytes, slots => { n => { stored, total, failed, stamp } } }

sub cliStatus {
	my $request = shift;

	my $id     = $request->getParam('player') // '';
	my $client = $id ne '' ? Slim::Player::Client::getClient($id) : undef;

	if ($client) {
		my %slots;
		for my $slot (1 .. 10) {
			my $value = $request->getParam("s$slot") // next;
			my ($stored, $total, $failed, $stamp) = split /,/, $value, 4;
			next unless defined $total && "$stored$total" =~ /^\d+$/;
			$slots{$slot} = {
				stored => $stored + 0,
				total  => $total + 0,
				failed => ($failed // '') =~ /^\d+$/ ? $failed + 0 : 0,
				stamp  => ($stamp // '') =~ /^(\w{1,32})$/ ? $1 : '',
			};
		}
		my $version = $request->getParam('version') // '';
		my $bytes   = $request->getParam('bytes') // '';
		$radioStatus{ $client->id } = {
			time    => time(),
			version => $version =~ /^([\d.]{1,16})$/ ? $1 : '',
			bytes   => $bytes =~ /^\d{1,12}$/ ? $bytes + 0 : 0,
			slots   => \%slots,
		};
	}

	$request->setStatusDone;
}

# what the Radio last reported for a player (or undef)
sub radioStatus {
	my $client = shift;
	return $client ? $radioStatus{ $client->id } : undef;
}

sub _changesFilter {
	my ($subscription, $notification) = @_;

	return 0 unless $notification->isCommand([['presetlist'], ['changed']]);

	my $for  = $notification->getParam('_playerid') // '';
	my $mine = $subscription->clientid // '';
	return 0 if $for ne $mine;

	return 1.2;    # a little later, so several changes come as one
}

my %announced;    # client id => the stamps the Radio was last told about

# ---------------------------------------------------------------------------
# Presets that show a list are protected: holding a preset button on the
# Radio (or any player or app) saves the playing track as a preset through
# $client->setPreset. That is refused for list presets; the settings page
# sets them (with $ownWrite). All other presets are saved as usual.

our $ownWrite;
my $originalSetPreset;

sub _guardPresets {
	return if $originalSetPreset || !Slim::Player::Client->can('setPreset');

	$originalSetPreset = \&Slim::Player::Client::setPreset;

	no warnings 'redefine';
	*Slim::Player::Client::setPreset = sub {
		my ($client, $args) = @_;

		if (!$ownWrite && $client && ref $args && $args->{slot} && isListSlot($client, $args->{slot})) {
			$log->info("preset $args->{slot} of " . $client->name . " shows a list: not overwritten with " . ($args->{text} // ''));
			Slim::Utils::Timers::setTimer($client, Time::HiRes::time() + 0.5, sub {
				my $client = shift;
				$client->showBriefly({
					line => [ $client->string('PLUGIN_PRESETLIST'), sprintf($client->string('PLUGIN_PRESETLIST_PROTECTED'), $args->{slot}) ],
					jive => { type => 'popupplay', text => [ sprintf($client->string('PLUGIN_PRESETLIST_PROTECTED'), $args->{slot}) ] },
				}, { duration => 3 });
			});
			return;
		}

		return $originalSetPreset->(@_);
	};
}


# soon: tell each player whose lists changed (only those)
sub _announce {
	Slim::Utils::Timers::killTimers(undef, \&_announceNow);
	Slim::Utils::Timers::setTimer(undef, Time::HiRes::time() + ANNOUNCE_DELAY, \&_announceNow);
}

sub _announceNow {
	for my $client (Slim::Player::Client::clients()) {
		my $stamps = join(',', map {
			my $answer = checkAnswer($client, $_);
			"$_:" . ($answer->{list} ? $answer->{stamp} : '-');
		} grep { isListSlot($client, $_) } 1 .. 10);

		next if defined $announced{ $client->id } && $announced{ $client->id } eq $stamps;
		$announced{ $client->id } = $stamps;

		main::INFOLOG && $log->info('Lists changed for ' . $client->name . ', telling the player');
		Slim::Control::Request::notifyFromArray(undef, ['presetlist', 'changed', $client->id]);
	}
}

# ---------------------------------------------------------------------------
# "Prepare all lists and covers now" (settings page)

sub rebuildCache {
	main::INFOLOG && $log->info('Preparing all lists and covers again');

	%folderCache = ();
	%sourceType  = ();
	%coverWarmed = ();
	Plugins::PresetList::Spotify::clearCache();
	_cacheChanged();

	warmCache();

	# the Spotify albums and folders arrive in the background; then the covers
	Slim::Utils::Timers::killTimers(undef, \&_warmAllCovers);
	Slim::Utils::Timers::setTimer(undef, Time::HiRes::time() + 15, \&_warmAllCovers);
}

# for the settings page: what is prepared
sub cacheStatus {
	return {
		folders      => scalar keys %folderCache,
		spotify      => Plugins::PresetList::Spotify::cachedCount(),
		covers       => scalar keys %coverWarmed,
		coversQueued => scalar @coverQueue,
		busy         => (@warmQueue || @coverQueue) ? 1 : 0,
	};
}

sub _saveCache {
	Slim::Utils::Timers::killTimers(undef, \&_saveCache);

	my $file = _cacheFile() || return;

	my $ok = eval {
		Storable::nstore({
			version => CACHE_VERSION,
			scan    => _lastScan(),
			folders => \%folderCache,
			sources => \%sourceType,
			spotify => Plugins::PresetList::Spotify::snapshot(),
		}, "$file.tmp");
		rename("$file.tmp", $file) or die "$!\n";
		1;
	};

	$log->warn("Could not write the cache file $file: $@") unless $ok;
}

sub _queueWarm {
	my ($url, $depth) = @_;

	return if $warmQueued{$url}++;
	push @warmQueue, [ $url, $depth ];

	Slim::Utils::Timers::killTimers(undef, \&_warmNext);
	Slim::Utils::Timers::setTimer(undef, Time::HiRes::time() + WARM_DELAY, \&_warmNext);
}

sub _warmNext {
	my $next = shift @warmQueue;

	if (!$next) {
		%warmQueued = ();
		return;
	}

	my ($url, $depth) = @$next;

	folderEntries($url, sub {
		if ($depth < WARM_SUBFOLDERS) {
			_queueWarm($_->{url}, $depth + 1) for grep { $_->{type} eq 'folder' } @{ $_[0] };
		}

		Slim::Utils::Timers::setTimer(undef, Time::HiRes::time() + WARM_DELAY, \&_warmNext);
	});
}

sub _onRescanDone {
	main::INFOLOG && $log->info('Library rescanned, clearing the folder cache');
	%folderCache = ();
	%sourceType  = ();
	_cacheChanged();
	warmCache();
}

sub _onClient {
	Slim::Utils::Timers::setTimer(undef, Time::HiRes::time() + 5, sub { warmCache() });
}

sub _mtime {
	my $url  = shift;
	my $path = Slim::Utils::Misc::pathFromFileURL($url);
	return defined $path ? (stat $path)[9] : undef;
}

# the cover of the first track (by path) in a folder or its subfolders
sub _firstCoverIn {
	my $url = shift;

	# GLOB (case-sensitive) can use the index on tracks.url; escape its
	# wildcards * ? [ by putting them in brackets
	(my $prefix = $url) =~ s{/*$}{/};
	$prefix =~ s/([*?\[])/[$1]/g;

	my $coverid = eval {
		my $sth = Slim::Schema->dbh->prepare_cached(
			q{SELECT coverid FROM tracks WHERE url GLOB ? AND coverid IS NOT NULL AND coverid != '' ORDER BY url LIMIT 1}
		);
		$sth->execute($prefix . '*');
		my ($id) = $sth->fetchrow_array;
		$sth->finish;
		$id;
	};

	$log->warn("Cover lookup failed for $url: $@") if $@;

	return $coverid;
}

sub playlistFeed {
	my ($client, $cb, $args, $pt) = @_;

	my $playlist = Slim::Schema->objectForUrl({ url => $pt->{url}, playlist => 1 });
	my @tracks   = (blessed($playlist) && $playlist->can('tracks')) ? $playlist->tracks : ();

	my @items = map {
		_trackItem($_, $_->url, Slim::Music::Info::fileName($_->url), $_->can('coverid') ? $_->coverid : undef)
	} grep { blessed($_) } @tracks;

	@items = ({ name => cstring($client, 'PLUGIN_PRESETLIST_EMPTY'), type => 'text' }) unless @items;

	$cb->({ items => \@items });
}

# ---------------------------------------------------------------------------
# Helpers

sub isListSlot {
	my ($client, $slot) = @_;
	return 0 unless $slot;
	return scalar grep { $_ == $slot } @{ playerPref($client, 'listSlots') || [] };
}

sub _preset {
	my ($client, $slot) = @_;
	return unless $client && $slot;
	my $presets = $serverPrefs->client($client)->get('presets') || [];
	return $presets->[ $slot - 1 ];
}

# What a preset can be listed as: 'folder' (a folder of the music library),
# 'playlist' (a local playlist file), 'link' (a browsable menu, e.g. a radio
# directory), 'spotify' (a Spotify artist, with Spotty). Anything else (a single track or stream) keeps playing.
sub _listSource {
	my $preset = shift || return;
	my $url    = $preset->{URL} || return;

	if ($url =~ /^(?:file|tmp):/i) {
		# looked at once (that may wake the disk), then known: answers to the
		# Radio never wait for sleeping disks
		my $type = $folderCache{$url} ? 'folder' : $sourceType{$url};
		if (!defined $type) {
			$type = Slim::Music::Info::isDir($url) ? 'folder'
				: Slim::Music::Info::isPlaylist($url) ? 'playlist' : '';
			$sourceType{$url} = $type;
			_cacheChanged();
		}
		return $type || undef;
	}

	return 'spotify' if Plugins::PresetList::Spotify::isArtist($url) && Plugins::PresetList::Spotify::available();
	return 'link' if ($preset->{type} || '') =~ /^(?:link|opml)$/;
	return;
}

sub _trackItem {
	my ($track, $url, $fallbackName, $coverid) = @_;

	my $name = (blessed($track) && $track->can('title') && $track->title) || $fallbackName || $url;
	my $artist = blessed($track) && $track->can('artistName') ? $track->artistName : undef;

	return {
		name  => $name,
		($artist ? (line2 => $artist) : ()),
		type  => 'audio',
		url   => $url,
		play  => $url,
		($coverid ? (image => "/music/$coverid/cover") : ()),
	};
}

1;
