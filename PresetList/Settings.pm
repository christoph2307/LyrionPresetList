package Plugins::PresetList::Settings;

# Settings page: per preset, a folder of the music library (saved onto the
# selected player's preset by this page, because a folder cannot be saved as
# a preset from the normal browse menus) and whether the button shows a list.

use strict;
use base qw(Slim::Web::Settings);

use Encode ();
use POSIX ();
use File::Basename qw(basename dirname);
use File::Spec::Functions qw(catdir);

use Slim::Player::Client;
use Slim::Utils::Misc;
use Slim::Utils::Prefs;
use Slim::Utils::Strings qw(string);
use Slim::Utils::Timers;
use Time::HiRes;
use Slim::Utils::Unicode;

use Plugins::PresetList::Spotify;

use constant MAX_FOLDER_SUGGESTIONS => 2000;

my $prefs       = preferences('plugin.presetlist');
my $serverPrefs = preferences('server');

sub name {
	return Slim::Web::HTTP::CSRF->protectName('PLUGIN_PRESETLIST');
}

sub page {
	return Slim::Web::HTTP::CSRF->protectURI('plugins/PresetList/settings/basic.html');
}

use constant ANSWER_TIMEOUT => 20;    # seconds to wait for Spotify before showing the page

sub handler {
	my ($class, $client, $params, $callback, @args) = @_;

	my @warnings;
	my @tasks;      # steps that wait for Spotify or the disk, run one after another
	my %listing;    # preset number => [ { line, found, name, image } ] for the checklist

	# "Prepare all lists and covers now" also saves what was entered
	$params->{saveSettings} ||= 1 if $params->{pref_rebuild};

	if ($params->{saveSettings}) {
		Plugins::PresetList::Plugin::setPlayerPref($client, 'listSlots', [ grep { $params->{"pref_slot$_"} } 1 .. 10 ]);
		$prefs->set('bigCovers', $params->{pref_bigCovers} ? 1 : 0);
		$prefs->set('coverStyle', ($params->{pref_coverStyle} || '') eq 'titled' ? 'titled' : 'large');
		$prefs->set('press',      ($params->{pref_press} || '') eq 'open' ? 'open' : 'play');
		Plugins::PresetList::Plugin::setPlayerPref($client, 'filters', {
			map  { $_ => $params->{"pref_filter$_"} }
			grep { defined $params->{"pref_filter$_"} && $params->{"pref_filter$_"} =~ /\S/ } 1 .. 10
		});
		my %episodes;
		for my $slot (1 .. 10) {
			my $text = _withoutRemoved($params, $slot, $params->{"pref_episodes$slot"});
			$episodes{$slot} = $text if defined $text && $text =~ /\S/;
		}
		Plugins::PresetList::Plugin::setPlayerPref($client, 'episodes', \%episodes);

		if ($client) {
			for my $slot (1 .. 10) {
				my $path = $params->{"pref_folder$slot"};
				next unless defined $path;

				$path =~ s/^\s+|\s+$//g;
				$path =~ s{(?<=.)[/\\]+$}{};    # no trailing slash

				my $current = presetFolder($client, $slot);

				# field emptied: remove the folder or artist from the preset, and
				# its list (a preset of a track or stream shows an empty field: kept)
				if ($path eq '') {
					_removePreset($client, $slot) if defined $current && $current ne '';
					next;
				}

				next if defined $current && $current eq $path;

				# a Spotify artist (link or URI), played through Spotty
				my ($spotifyType, $spotifyUri) = Plugins::PresetList::Spotify::parseLink($path);
				if ($spotifyType) {
					if (!$spotifyUri) {
						push @warnings, sprintf(string('PLUGIN_PRESETLIST_SPOTIFY_ARTIST_ONLY'), $slot);
					}
					elsif (!Plugins::PresetList::Spotify::available()) {
						push @warnings, sprintf(string('PLUGIN_PRESETLIST_SPOTTY_MISSING'), $slot);
					}
					else {
						push @tasks, sub { _setSpotifyPreset($client, $slot, $spotifyUri, undef, $_[0]) };
					}
					next;
				}

				if (defined(my $fsPath = _folderOnDisk($path))) {
					local $Plugins::PresetList::Plugin::ownWrite = 1;
					$client->setPreset({
						slot => $slot,
						URL  => Slim::Utils::Misc::fileURLFromPath($fsPath),
						text => basename(_forDisplay($fsPath)),
						type => 'audio',
					});
				}
				# not a path: a series title, to find as a Spotify artist
				elsif ($path !~ m{^(?:[/\\]|[A-Za-z]:)} && Plugins::PresetList::Spotify::available()) {
					push @tasks, sub {
						my $done = shift;
						Plugins::PresetList::Spotify::searchArtist($client, $path, sub {
							my $artist = shift;
							if ($artist) {
								_setSpotifyPreset($client, $slot, $artist->{uri}, $artist->{name}, $done);
							}
							else {
								push @warnings, sprintf(string('PLUGIN_PRESETLIST_ARTIST_NOT_FOUND'), $slot, $path);
								$done->();
							}
						});
					};
				}
				else {
					push @warnings, sprintf(string('PLUGIN_PRESETLIST_NOT_A_FOLDER'), $slot, $path);
				}
			}

			for my $slot (grep { $params->{"pref_generate$_"} } 1 .. 10) {
				push @tasks, sub { _generateEpisodes($client, $slot, \@warnings, $_[0]) };
			}
		}
	}

	# the checklist of each episode list (also when just opening the page)
	if ($client) {
		for my $slot (1 .. 10) {
			push @tasks, sub { _listEpisodes($client, $slot, \%listing, $_[0]) };
		}
	}

	my $finish = sub {
		if ($params->{pref_rebuild}) {
			Plugins::PresetList::Plugin::rebuildCache();
			$params->{rebuilding} = 1;
		}
		elsif ($params->{saveSettings}) {
			Plugins::PresetList::Plugin::forgetSources();
			Plugins::PresetList::Plugin::warmCache();
		}
		_fillParams($client, $params, \@warnings, \%listing);
		return $class->SUPER::handler($client, $params);
	};

	return $finish->() unless @tasks;

	# Run the steps; answer at once if they all finished right away, else
	# when the last one finished (or Spotify took too long).
	my ($returned, $finished, $body);

	my $complete = sub {
		return if $finished++;
		Slim::Utils::Timers::killTimers($params, \&_noAnswer);
		my $page = $finish->();
		if ($returned) { $callback->($client, $params, $page, @args) }
		else           { $body = $page }
	};

	Slim::Utils::Timers::setTimer($params, Time::HiRes::time() + ANSWER_TIMEOUT, \&_noAnswer, sub {
		push @warnings, string('PLUGIN_PRESETLIST_NO_ANSWER');
		$complete->();
	});

	my $next;
	$next = sub {
		return if $finished;
		my $task = shift @tasks;
		return $complete->() unless $task;
		$task->(sub { $next->() });
	};
	$next->();

	$returned = 1;
	return $body;
}

sub _noAnswer {
	my ($params, $giveUp) = @_;
	$giveUp->();
}

sub _fillParams {
	my ($client, $params, $warnings, $listing) = @_;

	$params->{bigCovers}  = $prefs->get('bigCovers') ? 1 : 0;
	$params->{coverStyle} = $prefs->get('coverStyle') || 'large';
	$params->{press}      = $prefs->get('press') || 'play';
	$params->{spotty}     = Plugins::PresetList::Spotify::available();
	$params->{cache}      = Plugins::PresetList::Plugin::cacheStatus();

	my %on      = map { $_ => 1 } @{ Plugins::PresetList::Plugin::playerPref($client, 'listSlots') || [] };
	my $presets = $client ? ($serverPrefs->client($client)->get('presets') || []) : [];

	$params->{slots} = [ map {
		my @lines = Plugins::PresetList::Plugin::episodeLines(Plugins::PresetList::Plugin::episodesText($client, $_));
		{
			num      => $_,
			on       => $on{$_} ? 1 : 0,
			text     => $presets->[$_ - 1] ? $presets->[$_ - 1]->{text} : '',
			folder   => $client ? (presetFolder($client, $_) // '') : '',
			filter   => (Plugins::PresetList::Plugin::playerPref($client, 'filters') || {})->{$_} // '',
			episodes => Plugins::PresetList::Plugin::episodesText($client, $_),
			count    => scalar @lines,
			listing  => $listing->{$_} || [],
			contents => ($listing->{contents} || {})->{$_},
			shown    => scalar grep { !$_->{hidden} } @{ ($listing->{contents} || {})->{$_} || [] },
		}
	} 1 .. 10 ];

	# what the Radio reported it has stored, per preset
	my $radio = Plugins::PresetList::Plugin::radioStatus($client);
	if ($radio) {
		my $at = eval { Slim::Utils::DateTime::timeF($radio->{time}) } || POSIX::strftime('%H:%M', localtime($radio->{time}));
		$params->{radio} = {
			text    => sprintf(string('PLUGIN_PRESETLIST_RADIO_AT'), $at, sprintf('%.1f', ($radio->{bytes} || 0) / 1024 / 1024)),
			version => $radio->{version},
		};
		for my $s (@{ $params->{slots} }) {
			next unless $s->{on};
			my $report = $radio->{slots}->{ $s->{num} } || { missing => 1 };
			my $answer = $report->{missing} ? {} : Plugins::PresetList::Plugin::checkAnswer($client, $s->{num});
			my $old = (!$report->{missing} && $answer->{stamp} && $report->{stamp} && $answer->{stamp} ne $report->{stamp}) ? 1 : 0;
			my $text =
				  $report->{missing} ? string('PLUGIN_PRESETLIST_RADIO_MISSING')
				: $report->{total}   ? sprintf(string('PLUGIN_PRESETLIST_RADIO_COVERS'), $report->{stored}, $report->{total})
				:                      string('PLUGIN_PRESETLIST_RADIO_LIST');
			$text .= ', ' . sprintf(string('PLUGIN_PRESETLIST_RADIO_FAILED'), $report->{failed}) if $report->{failed};
			$s->{radio} = {
				text => $text,
				old  => $old,
				warn => ($report->{missing} || $report->{failed} || $old || ($report->{stored} // 0) < ($report->{total} // 0)) ? 1 : 0,
			};
		}
	}
	$params->{jive} = ($client && eval { $client->isa('Slim::Player::SqueezePlay') }) ? 1 : 0;

	$params->{playerid}   = $client ? $client->id : '';
	$params->{playername} = $client ? $client->name : '';
	$params->{players}    = [
		map  { { id => $_->id, name => $_->name } }
		sort { lc($a->name) cmp lc($b->name) } Slim::Player::Client::clients()
	];
	$params->{folders} = folderSuggestions();

	$params->{warning} = join('<br>', map { _html($_) } @$warnings) if @$warnings;
}

# The episode text from the form, without the lines ticked "Remove" in the
# checklist (pref_dropN_i = the line). The text field may have been edited
# too, so lines are removed by their text.
sub _withoutRemoved {
	my ($params, $slot, $text) = @_;

	return $text unless defined $text;
	$text =~ s/\r\n?/\n/g;

	my %drop;
	$drop{ $params->{$_} =~ s/^\s+|\s+$//gr }++
		for grep { /^pref_drop${slot}_\d+$/ && defined $params->{$_} } keys %$params;

	return $text unless %drop;

	return join("\n", grep {
		my $line = s/^\s+|\s+$//gr;
		!($drop{$line} && $drop{$line}--);
	} split /\n/, $text);
}

# Everything a preset can list (all albums of a Spotify artist, or the
# subfolders and files of a folder); cb gets [ { name, image } ], or nothing.
sub _sourceEntries {
	my ($client, $slot, $all, $cb) = @_;

	my $presets = $serverPrefs->client($client)->get('presets') || [];
	my $preset  = $presets->[$slot - 1];
	my $source  = Plugins::PresetList::Plugin::_listSource($preset) || '';

	if ($source eq 'spotify') {
		return Plugins::PresetList::Spotify::albums($client, $preset->{URL}, sub {
			$cb->([ map { { name => $_->{name}, image => $_->{image} } } @{ $_[0] || [] } ]);
		}, $all);
	}

	if ($source eq 'folder') {
		return Plugins::PresetList::Plugin::folderEntries($preset->{URL}, sub {
			$cb->([
				map  { { name => $_->{name}, type => $_->{type}, ($_->{coverid} ? (image => "/music/$_->{coverid}/cover_50x50_o") : ()) } }
				grep { $_->{type} =~ /^(?:folder|track|playlist)$/ } @{ $_[0] || [] }
			]);
		});
	}

	$cb->();
}

# "Fill in all albums": write the names into the preset's episode list
# (the artist's own albums, or the folder's entries; with the name filter)
sub _generateEpisodes {
	my ($client, $slot, $warnings, $done) = @_;

	_sourceEntries($client, $slot, 0, sub {
		my $entries = shift;

		if (!$entries || !@$entries) {
			push @$warnings, sprintf(string('PLUGIN_PRESETLIST_GENERATE_NOTHING'), $slot);
			return $done->();
		}

		my $filter = Plugins::PresetList::Plugin::nameFilter($client, $slot);
		my %episodes = %{ Plugins::PresetList::Plugin::playerPref($client, 'episodes') || {} };
		$episodes{$slot} = join("\n", grep { $filter->($_) } map { $_->{name} } @$entries);
		Plugins::PresetList::Plugin::setPlayerPref($client, 'episodes', \%episodes);

		$done->();
	});
}

# the checklist of a preset's episode list: each line with the album it
# matches (name, cover), or not found
sub _listEpisodes {
	my ($client, $slot, $listing, $done) = @_;

	my $text = Plugins::PresetList::Plugin::episodesText($client, $slot);

	# no episode list: for a folder, show what is in it (as the Radio shows it)
	if (!Plugins::PresetList::Plugin::episodeLines($text)) {
		my $presets = $serverPrefs->client($client)->get('presets') || [];
		my $source  = Plugins::PresetList::Plugin::_listSource($presets->[$slot - 1]) || '';
		return $done->() unless $source eq 'folder';

		# only what the server has read already: opening the page does not
		# wake sleeping disks (folders are read on Save, rescan or Prepare)
		my $entries = Plugins::PresetList::Plugin::_cachedEntries($presets->[$slot - 1]->{URL});
		my $filter  = Plugins::PresetList::Plugin::nameFilter($client, $slot);
		$listing->{contents}{$slot} = [ map {
			{
				name   => $_->{name},
				type   => $_->{type},
				hidden => $filter->($_->{name}) ? 0 : 1,
				($_->{coverid} ? (image => "/music/$_->{coverid}/cover_50x50_o") : ()),
			}
		} grep { ($_->{type} // '') =~ /^(?:folder|track|playlist)$/ } @{ $entries || [] } ];
		return $done->();
	}

	_sourceEntries($client, $slot, 1, sub {
		my $entries = shift || [];
		my (undef, undef, $perLine) = Plugins::PresetList::Plugin::matchEpisodes($entries, $text);

		$listing->{$slot} = [ map {
			my ($line, $entry) = @$_;
			{
				line  => $line,
				found => $entry ? 1 : 0,
				name  => $entry ? $entry->{name} : '',
				image => $entry ? $entry->{image} : undef,
			}
		} @$perLine ];

		$done->();
	});
}

sub _html {
	my $text = shift;
	$text =~ s/&/&amp;/g;
	$text =~ s/</&lt;/g;
	$text =~ s/>/&gt;/g;
	$text =~ s/"/&quot;/g;
	return $text;
}

# A folder name from the web form is a character string; the disk wants
# bytes in the server's locale. Returns the path as bytes if it is a folder.
sub _folderOnDisk {
	my $path = shift;

	my @candidates = (
		Slim::Utils::Unicode::encode_locale($path),
		Encode::encode('UTF-8', $path),
	);

	# a name that was UTF-8 bytes shown as Latin-1 ("HÃ¶rbÃ¼cher")
	if ($path =~ /[\x80-\xff]/ && $path !~ /[^\x00-\xff]/) {
		push @candidates, Encode::encode('latin1', $path);
	}

	for my $candidate (@candidates) {
		return $candidate if defined $candidate && -d $candidate;
	}

	return;
}

# plugins/PresetList/folders.json?path=... - the subfolders of a folder of
# the music library, for the folder picker on the settings page. Without a
# path (or outside the music folders): the music folders themselves.
sub foldersJSON {
	my ($client, $params, $callback, $httpClient, $response) = @_;

	my @roots = map { my $r = $_; $r =~ s{(?<=.)[/\\]+$}{}; $r } @{ Slim::Utils::Misc::getMediaDirs('audio') || [] };

	my $want = $params->{dir};    # ("path" is the page's own path in the web server)
	$want =~ s/^\s+|\s+$//g if defined $want;

	my $dir = (defined $want && $want ne '') ? _folderOnDisk($want) : undef;
	$dir =~ s{(?<=.)[/\\]+$}{} if defined $dir;
	$dir = undef if defined $dir && !grep { _inside($dir, $_) } @roots;

	my (@folders, $parent);

	if (defined $dir) {
		if (opendir(my $dh, $dir)) {
			@folders = map { { name => _forDisplay($_), path => _forDisplay(catdir($dir, $_)) } }
				grep { !/^\./ && -d catdir($dir, $_) } readdir($dh);
			closedir($dh);
		}
		my $up = dirname($dir);
		$parent = (grep { $_ eq $dir } @roots) ? '' : _forDisplay($up);
	}
	else {
		@folders = map { { name => _forDisplay($_), path => _forDisplay($_) } } @roots;
	}

	@folders = sort { lc($a->{name}) cmp lc($b->{name}) } @folders;

	my $body = _json({
		path    => defined $dir ? _forDisplay($dir) : '',
		parent  => $parent,
		folders => \@folders,
	});

	$response->header('Content-Type' => 'application/json; charset=utf-8') if $response && $response->can('header');

	return \$body;
}

sub _inside {
	my ($dir, $root) = @_;
	return 1 if $dir eq $root;
	(my $prefix = $root) =~ s{[/\\]*$}{/};
	(my $d = $dir) =~ s{\\}{/}g;
	$prefix =~ s{\\}{/}g;
	return index("$d/", $prefix) == 0;
}

# a small JSON writer (strings, arrays, hashes), as UTF-8 bytes
sub _json {
	my $value = shift;

	my $out;
	if (ref $value eq 'HASH') {
		$out = '{' . join(',', map { _jsonString($_) . ':' . _jsonText($value->{$_}) } sort keys %$value) . '}';
	}
	elsif (ref $value eq 'ARRAY') {
		$out = '[' . join(',', map { _jsonText($_) } @$value) . ']';
	}
	else {
		$out = _jsonText($value);
	}

	utf8::encode($out) if utf8::is_utf8($out);
	return $out;
}

sub _jsonText {
	my $v = shift;
	return 'null' unless defined $v;
	if (ref $v) {
		my $text = _json($v);
		utf8::decode($text);
		return $text;
	}
	return _jsonString($v);
}

sub _jsonString {
	my $s = shift;
	$s =~ s/(["\\])/\\$1/g;
	$s =~ s/\n/\\n/g;
	$s =~ s/\r/\\r/g;
	$s =~ s/\t/\\t/g;
	$s =~ s/([\x00-\x1f])/sprintf('\\u%04x', ord $1)/ge;
	return qq{"$s"};
}

# Remove a preset and its list (episodes and filter of that preset too).
sub _removePreset {
	my ($client, $slot) = @_;

	my $cprefs  = $serverPrefs->client($client);
	my $presets = $cprefs->get('presets') || [];
	$presets->[$slot - 1] = undef;
	$cprefs->set(presets => $presets);

	Plugins::PresetList::Plugin::setPlayerPref($client, 'listSlots',
		[ grep { $_ != $slot } @{ Plugins::PresetList::Plugin::playerPref($client, 'listSlots') || [] } ]);

	for my $pref (qw(filters episodes)) {
		my %own = %{ Plugins::PresetList::Plugin::playerPref($client, $pref) || {} };
		next unless exists $own{$slot};
		delete $own{$slot};
		Plugins::PresetList::Plugin::setPlayerPref($client, $pref, \%own);
	}
}

# a path read from disk (bytes) as characters, for the web page and the player
sub _forDisplay {
	return Slim::Utils::Unicode::utf8decode_locale($_[0]);
}

# Save a Spotify artist on a preset, with the artist's name ($name, or
# asked from Spotify); then $done.
sub _setSpotifyPreset {
	my ($client, $slot, $uri, $name, $done) = @_;

	$done ||= sub {};

	my $save = sub {
		local $Plugins::PresetList::Plugin::ownWrite = 1;
		$client->setPreset({ slot => $slot, URL => $uri, text => $_[0] || 'Spotify', type => 'playlist' });
		$done->();
	};

	return $save->($name) if $name;

	Plugins::PresetList::Spotify::artistName($client, $uri, $save);
}

# what the folder field shows for a preset: its folder as a path
# (characters), or its Spotify artist URI, or undef
sub presetFolder {
	my ($client, $slot) = @_;

	my $presets = $serverPrefs->client($client)->get('presets') || [];
	my $url     = $presets->[$slot - 1] ? $presets->[$slot - 1]->{URL} : undef;

	return $url if Plugins::PresetList::Spotify::isArtist($url);
	return unless $url && $url =~ /^file:/i;

	my $path = Slim::Utils::Misc::pathFromFileURL($url);
	return unless defined $path && -d $path;

	$path =~ s{(?<=.)[/\\]+$}{};
	return _forDisplay($path);
}

# the music folders and two levels of folders below them, for the input fields
sub folderSuggestions {
	my @found;
	my @todo = map { [ $_, 0 ] } @{ Slim::Utils::Misc::getMediaDirs('audio') || [] };

	while (my $entry = shift @todo) {
		my ($dir, $depth) = @$entry;
		push @found, $dir;
		last if @found >= MAX_FOLDER_SUGGESTIONS;
		next if $depth >= 2;

		opendir(my $dh, $dir) or next;
		my @subdirs = sort grep { !/^\./ && -d catdir($dir, $_) } readdir($dh);
		closedir($dh);

		push @todo, map { [ catdir($dir, $_), $depth + 1 ] } @subdirs;
	}

	return [ sort map { _forDisplay($_) } @found ];
}

1;
