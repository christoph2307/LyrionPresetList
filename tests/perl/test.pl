use strict; use warnings; BEGIN { *CORE::GLOBAL::time = sub () { $main::fakeTime // CORE::time() } } BEGIN { require './stubs.pl'; $INC{"Slim/$_.pm"}=1 for qw(Buttons/Common Control/Request Music/Info Utils/Log Utils/Prefs Utils/Strings Plugin/OPMLBased Web/Settings Control/Jive Control/XMLBrowser Formats/XML Web/Pages Utils/Network Utils/Misc Player/Client Utils/Unicode Utils/Timers Utils/Cache Utils/PluginManager Web/ImageProxy) }
use Test::More;
require Plugins::PresetList::Plugin; require Plugins::PresetList::Settings;
Plugins::PresetList::Plugin->initPlugin;
is(ref $main::opml->{feed}, 'CODE', 'registered My Apps feed');
my $c = bless {}, 'FakeClient';
my $sp = Slim::Utils::Prefs::preferences('server');
$sp->set(presets => [ { URL => 'file:///music/Folder/', text => 'My Folder', type => 'audio' }, { URL => 'file:///x.mp3', text => 'One', type=>'audio' } ]);
my $pp = $Slim::Buttons::Common::functions{playPreset};
$pp->($c, 'x', 1); is($main::played, 1, 'unticked slot plays as before');
Slim::Utils::Prefs::preferences("plugin.presetlist")->client($c)->set(listSlots => [1, 2]);
$main::played = undef; $pp->($c, 'x', 1);
ok(!defined $main::played, 'ticked folder slot does not play');
is($Slim::Buttons::Common::pushed[-1][1], 'xmlbrowser', 'opens list');
$pp->($c, 'x', 2); is($main::played, 2, 'single-track preset still plays');
$main::nodisplay = 1; $pp->($c, 'x', 1); like($main::brief->{line}[1], qr/OPEN_IN_APPS/, 'jive player gets hint'); $main::nodisplay = 0;
$Slim::Control::Request::loop = [ { type=>'folder', filename=>'Sub', url=>'file:///music/Folder/Sub/' }, { type=>'track', filename=>'a.mp3', url=>'file:///music/Folder/a.mp3', coverid=>7 }, {type=>'unknown', filename=>'x.txt', url=>'file:///x.txt'} ];
my $res; my $params = $Slim::Buttons::Common::pushed[0][2];
$params->{url}->($c, sub { $res = shift }, {}, @{ $params->{item}{passthrough} });
is(scalar @{$res->{items}}, 2, 'folder + track listed, unknown skipped');
is($res->{items}[1]{name}, 'T:a.mp3', 'track title'); is($res->{items}[1]{type}, 'audio');
$main::opml->{feed}->($c, sub { $res = shift }); is(scalar @{$res->{items}}, 1, 'My Apps lists the folder preset');
Plugins::PresetList::Plugin::playlistFeed($c, sub { $res = shift }, {}, { url => 'file:///p.m3u' }); is(scalar @{$res->{items}}, 2, 'playlist tracks');
my $chk = $Slim::Control::Request::disp{'presetlist check'}; my $r;
my $p = { saveSettings => 1, pref_slot3 => 1 }; Plugins::PresetList::Settings->handler($c, $p);
is_deeply(Slim::Utils::Prefs::preferences("plugin.presetlist")->client($c)->get("listSlots"), [3], 'settings save'); is($p->{slots}[0]{text}, 'My Folder');
use File::Temp qw(tempdir); my $music = tempdir(CLEANUP => 1); mkdir "$music/Rock"; mkdir "$music/Rock/Album"; mkdir "$music/Jazz";
@Slim::Utils::Misc::media = ($music);
$p = { saveSettings => 1, pref_slot4 => 1, pref_folder4 => " $music/Rock/ ", pref_folder5 => "$music/nope", pref_folder6 => '' };
Plugins::PresetList::Settings->handler($c, $p);
my $pr = $sp->get('presets');
is($pr->[3]{URL}, "file://$music/Rock", 'folder saved on preset 4'); is($pr->[3]{text}, 'Rock');
ok(!$pr->[4] && $p->{warning} =~ /NOT_A_FOLDER/, 'non-folder rejected with warning');
is($p->{slots}[3]{folder}, "$music/Rock", 'folder shown'); ok($p->{slots}[3]{on}, 'tick shown');
ok((grep { $_ eq "$music/Rock/Album" } @{$p->{folders}}), 'suggestions include 2 levels');
is($p->{players}[0]{name}, 'Radio');
Slim::Utils::Prefs::preferences("plugin.presetlist")->client($c)->set(listSlots => [4]);
$r = FakeReq->new({ slot => 4 }); $chk->($r); is($r->{r}{list}, 1, 'saved folder preset shows a list');

$r = FakeReq->new({ slot => 3 }); $chk->($r); is($r->{r}{list}, 0, 'slot 3 empty -> no list');
Slim::Utils::Prefs::preferences("plugin.presetlist")->client($c)->set(listSlots => [1, 2]);
$r = FakeReq->new({ slot => 1 }); $chk->($r); is($r->{r}{list}, 1, 'folder slot -> list'); is($r->{r}{cmd}, 'presetlistslot1'); is($r->{r}{title}, 'My Folder');
$r = FakeReq->new({ slot => 2 }); $chk->($r); is($r->{r}{list}, 0, 'single track -> play');
$r = FakeReq->new({ slot => 'x' }); $chk->($r); is($r->{r}{list}, 0, 'bad slot');
ok($Slim::Control::Request::disp{'presetlistslot10 items _index _quantity'}, 'slot command registered');
$Slim::Control::Request::disp{'presetlistslot1 items _index _quantity'}->('REQ');
my ($cmd, $feed) = @{ $Slim::Control::XMLBrowser::q[-1] }; is($cmd, 'presetlistslot1');
$feed->($c, sub { $res = shift }, {}); is(scalar @{$res->{items}}, 2, 'slot command lists the folder');
my $list; $Slim::Control::Jive::prov{presetlist}->({ type => 'applet', cb => sub { $list = $_[1] }, pt => [0] });
is($list->[0]{name}, 'PresetList'); is($list->[0]{relurl}, '/presetlist/PresetListApplet.zip');
$Slim::Control::Jive::prov{presetlist}->({ type => 'wallpaper', cb => sub { $list = $_[1] }, pt => [0] }); is(scalar @$list, 0, 'no wallpapers');
my ($re) = keys %Slim::Web::Pages::raw; ok('presetlist/PresetListApplet.zip' =~ /$re/ && -e $Slim::Web::Pages::raw{$re}, 'zip served from plugin folder');
$sp->set(presets => [ { URL => 'http://radio/opml', text => 'Radio', type => 'link' } ]);
Plugins::PresetList::Plugin::presetFeed($c, sub { $res = shift }, {}, { slot => 1 }); is($res->{items}[0]{name}, 'remote', 'link preset browses');

use Encode qw(decode encode);
my $bytes = encode('UTF-8', "Kinder H\x{f6}rb\x{fc}cher"); mkdir "$music/$bytes"; mkdir "$music/$bytes/Bibi Blocksberg";
my $chars = decode('UTF-8', "$music/$bytes/Bibi Blocksberg");
$p = {}; Plugins::PresetList::Settings->handler($c, $p);
ok((grep { $_ eq $chars } @{$p->{folders}}), 'suggestion decoded for the page');
$p = { saveSettings => 1, pref_folder7 => $chars }; Plugins::PresetList::Settings->handler($c, $p);
$pr = $sp->get('presets'); ok(!$p->{warning}, 'umlaut folder accepted') or diag $p->{warning};
is($pr->[6]{URL}, "file://$music/$bytes/Bibi Blocksberg", 'URL from disk bytes'); is($pr->[6]{text}, 'Bibi Blocksberg');
is($p->{slots}[6]{folder}, $chars, 'shown decoded');
my $moji = decode('latin1', "$music/$bytes"); # what the old page showed
$p = { saveSettings => 1, pref_folder8 => $moji }; Plugins::PresetList::Settings->handler($c, $p);
$pr = $sp->get('presets'); ok(!$p->{warning}, 'garbled name repaired'); is($pr->[7]{text}, "Kinder H\x{f6}rb\x{fc}cher", 'preset name with umlauts');
my $plain = "$music/$bytes"; utf8::decode($plain); utf8::downgrade($plain, 1); # chars without utf8 flag
$p = { saveSettings => 1, pref_folder9 => $plain }; Plugins::PresetList::Settings->handler($c, $p); ok(!$p->{warning}, 'unflagged latin1 chars');

# --- cache, covers, folder command
my $folderUrl = "file://$music/$bytes";
$sp->set(presets => [ { URL => $folderUrl, text => 'Kinder', type => 'audio' } ]);
Slim::Utils::Prefs::preferences("plugin.presetlist")->client($c)->set(listSlots => [1]);
Slim::Utils::Prefs::preferences('plugin.presetlist')->set(bigCovers => 1);
$Slim::Control::Request::loop = [ { type => 'folder', filename => 'Bibi Blocksberg', url => "$folderUrl/Bibi%20Blocksberg" }, { type => 'track', filename => 'x.mp3', url => "$folderUrl/x.mp3", coverid => 'c1' } ];
$Slim::Control::Request::execCount = 0;
my $runT = sub { while (my $t = shift @Slim::Utils::Timers::t) { $t->() } };
$r = FakeReq->new({ slot => 1 }); $chk->($r);
ok($r->{r}{list} && !$r->{r}{view} && !$r->{processing}, 'cold cache: plain list at once, no waiting');
is($Slim::Control::Request::execCount, 0, 'cold press reads nothing'); $runT->();
$Slim::Control::Request::execCount = 0;
$r = FakeReq->new({ slot => 1 }); $chk->($r);
is($r->{r}{view}, 'covers', 'folder of albums -> cover view'); is($r->{r}{count}, 2);
is($r->{r}{item_loop}[0]{coverid}, 'cov9', 'folder cover from first track'); is($r->{r}{item_loop}[0]{type}, 'folder');
like($main::likeArg, qr{Bibi%20Blocksberg/\*$}, 'GLOB prefix'); like($main::sql, qr/GLOB/);
is($r->{r}{item_loop}[1]{coverid}, 'c1', 'track cover');
is($Slim::Control::Request::execCount, 0, 'warm press served from cache');
utime(time + 100, time + 100, "$music/$bytes"); { no warnings 'redefine'; my $stats = 0; local *Plugins::PresetList::Plugin::_mtime = sub { $stats++; 0 }; local *Slim::Music::Info::isDir = sub { $stats++; 1 };
  $r = FakeReq->new({ slot => 1 }); $chk->($r); is($r->{r}{view}, 'covers', 'answer from the cache'); is($stats, 0, 'no disk access in the answer (sleeping disks stay asleep)');
  $Slim::Control::Request::execCount = 0; $Slim::Control::Request::subs{'rescan,done'}->(); $runT->(); ok($Slim::Control::Request::execCount > 0, 'folders read again after a rescan'); }
$r = FakeReq->new({ slot => 1 }); $chk->($r); is($r->{r}{view}, 'covers', 'and served again');
$Slim::Control::Request::subs{'rescan,done'}->(); $Slim::Control::Request::execCount = 0; $runT->(); ok($Slim::Control::Request::execCount >= 1, 'rescan clears and re-warms');
Slim::Utils::Prefs::preferences('plugin.presetlist')->set(bigCovers => 0);
$r = FakeReq->new({ slot => 1 }); $chk->($r); ok(!$r->{r}{view} && $r->{r}{list}, 'big covers off -> plain list');
Slim::Utils::Prefs::preferences('plugin.presetlist')->set(bigCovers => 1);
$Slim::Control::Request::disp{'presetlistfolder items _index _quantity'}->('REQ');
($cmd, $feed) = @{ $Slim::Control::XMLBrowser::q[-1] }; is($cmd, 'presetlistfolder');
$feed->($c, sub { $res = shift }, { params => { folder => $folderUrl } });
is($res->{query}{folder}, $folderUrl, 'folder kept for deeper browsing'); is($res->{items}[0]{image}, '/music/cov9/cover', 'folder shows cover in list');
$feed->($c, sub { $res = shift }, { params => { folder => 'http://evil' } }); is($res->{items}[0]{type}, 'text', 'only local folders');
my $run = sub { while (my $t = shift @Slim::Utils::Timers::t) { $t->() } }; $run->();
$Slim::Control::Request::subs{'rescan,done'}->(); ok(scalar @Slim::Utils::Timers::t, 'warm-up scheduled after rescan');
$Slim::Control::Request::execCount = 0; $run->();
is($Slim::Control::Request::execCount, 2, 'warm-up read preset folder and its subfolder');
$r = FakeReq->new({ slot => 1 }); $chk->($r); is($Slim::Control::Request::execCount, 2, 'press after warm-up needs no disk read');

# --- audio books: single files directly in the preset folder
mkdir "$music/Books"; my $books = "file://$music/Books";
$sp->set(presets => [ { URL => $books, text => 'Books', type => 'audio' } ]);
$Slim::Control::Request::loop = [ map { { type => 'track', filename => "$_.mp3", url => "$books/$_.mp3", coverid => "b$_" } } 1 .. 3 ];
$r = FakeReq->new({ slot => 1 }); $chk->($r); $runT->();
$r = FakeReq->new({ slot => 1 }); $chk->($r);
is($r->{r}{view}, 'covers', 'single files with covers -> cover view'); is($r->{r}{count}, 3);
is($r->{r}{item_loop}[2]{type}, 'track'); is($r->{r}{item_loop}[2]{url}, "$books/3.mp3");
mkdir "$music/NoArt"; my $noart = "file://$music/NoArt";
$sp->set(presets => [ { URL => $noart, text => 'NoArt', type => 'audio' } ]);
$Slim::Control::Request::loop = [ map { { type => 'track', filename => "$_.mp3", url => "$noart/$_.mp3" } } 1 .. 2 ];
{ no warnings 'redefine'; local *FakeTrack::coverid = sub { undef };
$r = FakeReq->new({ slot => 1 }); $chk->($r); $runT->();
$r = FakeReq->new({ slot => 1 }); $chk->($r); ok($r->{r}{list} && !$r->{r}{view}, 'files without covers -> plain list'); }

# --- Spotify artist via Spotty
my $pl = Slim::Utils::Prefs::preferences('plugin.presetlist');
is_deeply([ Plugins::PresetList::Spotify::parseLink('https://open.spotify.com/intl-de/artist/3lAbc12?si=xyz') ], [ 'artist', 'spotify:artist:3lAbc12' ], 'share link parsed');
is_deeply([ Plugins::PresetList::Spotify::parseLink(' spotify:artist:XyZ9 ') ], [ 'artist', 'spotify:artist:XyZ9' ]);
my @alb = Plugins::PresetList::Spotify::parseLink('https://open.spotify.com/album/Q1'); is($alb[0], 'album'); ok(!$alb[1], 'albums not accepted');
ok(!defined((Plugins::PresetList::Spotify::parseLink('/music/Rock'))[0]), 'folder is no link');
@FakeAPI::albums = map { { name => $_, uri => "spotify:album:" . (s/\W//gr), image => "https://i.scdn.co/" . (s/\W//gr) } } ('Folge 10: Die Zauberschule', 'Folge 2: Bibi im Dschungel', 'Der Kinofilm Folge 1', 'Weihnachten mit Bibi', 'folge 1: Der Anfang');
$p = { saveSettings => 1, pref_folder1 => 'https://open.spotify.com/artist/3lAbc12?si=1', pref_slot1 => 1, pref_filter1 => 'Folge, -Kinofilm', pref_press => 'play', pref_coverStyle => 'large', pref_bigCovers => 1 };
Plugins::PresetList::Settings->handler($c, $p);
$pr = $sp->get('presets'); is($pr->[0]{URL}, 'spotify:artist:3lAbc12', 'artist saved on preset'); is($pr->[0]{text}, 'Bibi Blocksberg', 'with the artist name'); is($pr->[0]{type}, 'playlist');
is($p->{slots}[0]{folder}, 'spotify:artist:3lAbc12', 'field shows the URI'); is($p->{slots}[0]{filter}, 'Folge, -Kinofilm');
$p = { saveSettings => 1, pref_folder2 => 'https://open.spotify.com/album/Q1' }; Plugins::PresetList::Settings->handler($c, $p); like($p->{warning}, qr/ARTIST_ONLY/, 'album link warned');
$pl->client($c)->set(filters => { 1 => 'Folge, -Kinofilm' }); $pl->client($c)->set(listSlots => [1]); $pl->set(bigCovers => 1); $pl->set(press => 'play'); $pl->set(coverStyle => 'large');
Plugins::PresetList::Spotify::clearCache();
$r = FakeReq->new({ slot => 1 }); $chk->($r);
ok($r->{r}{list} && !$r->{r}{view}, 'first press: plain list while albums load'); for (1 .. 5) { $runT->() }
is($FakeAPI::lastArgs->{include}, 'album', 'only real albums requested');
$r = FakeReq->new({ slot => 1 }); $chk->($r);
is($r->{r}{view}, 'covers'); is($r->{r}{cover_style}, 'large'); is($r->{r}{press}, 'play');
is_deeply([ map { $_->{name} } @{ $r->{r}{item_loop} } ], [ 'folge 1: Der Anfang', 'Folge 2: Bibi im Dschungel', 'Folge 10: Die Zauberschule' ], 'filtered and sorted by name with numbers');
is($r->{r}{item_loop}[0]{icon}, '/imageproxy/https://i.scdn.co/folge1DerAnfang/image.jpg', 'cover via own image proxy');
is($r->{r}{item_loop}[0]{url}, 'spotify:album:folge1DerAnfang'); is($r->{r}{item_loop}[0]{open_cmd}, 'presetlistspotify');
my $calls = $FakeAPI::albumCalls; $r = FakeReq->new({ slot => 1 }); $chk->($r); is($FakeAPI::albumCalls, $calls, 'cached');
Plugins::PresetList::Plugin::presetFeed($c, sub { $res = shift }, {}, { slot => 1 });
is(scalar @{$res->{items}}, 3, 'plain list filtered'); is($res->{items}[0]{type}, 'audio', 'press plays: album as playable item'); is($res->{items}[0]{play}, 'spotify:album:folge1DerAnfang');
$pl->set(press => 'open'); Plugins::PresetList::Plugin::presetFeed($c, sub { $res = shift }, {}, { slot => 1 });
is($res->{items}[0]{type}, 'playlist'); is($res->{items}[0]{url}, \&Plugins::Spotty::OPML::album, 'open: Spotty album list');
$Slim::Control::Request::disp{'presetlistspotify items _index _quantity'}->('REQ'); ($cmd, $feed) = @{ $Slim::Control::XMLBrowser::q[-1] };
$feed->($c, sub { $res = shift }, { params => { uri => 'spotify:album:Q1' } }); is($res->{items}[0]{name}, 'Track 1'); is($res->{query}{uri}, 'spotify:album:Q1');
$feed->($c, sub { $res = shift }, { params => { uri => 'spotify:artist:Q1' } }); is($res->{items}[0]{type}, 'text', 'only album URIs');
$Slim::Utils::PluginManager::spotty = 0; $r = FakeReq->new({ slot => 1 }); $chk->($r); is($r->{r}{list}, 0, 'no Spotty: preset plays as before'); $Slim::Utils::PluginManager::spotty = 1;
# folder filter on the top level
$pl->client($c)->set(filters => { 1 => '-Intro' }); $pl->set(press => 'play');
$sp->set(presets => [ { URL => $books, text => 'Books', type => 'audio' } ]);
$Slim::Control::Request::loop = [ { type => 'track', filename => 'Intro.mp3', url => "$books/Intro.mp3", coverid => 'i' }, { type => 'track', filename => 'B.mp3', url => "$books/B.mp3", coverid => 'b' } ];
$Slim::Control::Request::subs{'rescan,done'}->(); $runT->();
$r = FakeReq->new({ slot => 1 }); $chk->($r); is($r->{r}{count}, 1, 'folder entries filtered too');
{ my $pc = {}; Plugins::PresetList::Settings->handler($c, $pc); my $ct = $pc->{slots}[0]{contents};
  is_deeply([ map { [ $_->{name}, $_->{hidden} ] } @{ $ct || [] } ], [ [ 'T:Intro.mp3', 1 ], [ 'T:B.mp3', 0 ] ], 'settings page: folder contents shown, filtered ones marked');
  is($pc->{slots}[0]{shown}, 1, 'count of what the Radio shows'); ok(!defined $pc->{slots}[1]{contents}, 'not for other presets'); }
# an empty Spotify answer is retried soon, not kept for hours
$sp->set(presets => [ { URL => 'spotify:artist:Empty1', text => 'E', type => 'playlist' } ]); @FakeAPI::albums = (); Plugins::PresetList::Spotify::clearCache();
$r = FakeReq->new({ slot => 1 }); $chk->($r); $runT->() for 1 .. 5; my $before = $FakeAPI::albumCalls;
{ local $main::fakeTime = CORE::time() + 61;
  @FakeAPI::albums = ({ name => 'Folge 1', uri => 'spotify:album:E1', image => 'https://x/1' });
  $r = FakeReq->new({ slot => 1 }); $chk->($r); }
ok($FakeAPI::albumCalls > $before, 'empty answer asked again after a minute');

# --- episode lists
my $alist = [ map { { name => $_ } } ('Folge 1: Auf der Kuhweide', 'Folge 2: Der Hexengeburtstag', 'Folge 12: Bibi im Dschungel', 'Bibi Blocksberg - Das Kinofilm-Hörspiel', 'Folge 120: Die Zauberschule', 'Folge 21: Bibi im Dschungel (Remastered)') ];
my ($sel, $miss) = Plugins::PresetList::Plugin::matchEpisodes($alist, "Folge 2: Der Hexengeburtstag\n12\n# comment\n\nFolge 120\nkuhweide\nGibt es nicht\nfolge 1 auf der kuhweide!");
is_deeply([ map { $_->{name} } @$sel ], [ 'Folge 2: Der Hexengeburtstag', 'Folge 12: Bibi im Dschungel', 'Folge 120: Die Zauberschule', 'Folge 1: Auf der Kuhweide', 'Folge 1: Auf der Kuhweide' ], 'exact, number, words; list order kept');
is_deeply($miss, [ 'Gibt es nicht' ], 'unmatched line reported');
($sel) = Plugins::PresetList::Plugin::matchEpisodes($alist, "Bibi im Dschungel"); is($sel->[0]{name}, 'Folge 12: Bibi im Dschungel', 'words: shortest matching name');
# series title -> Spotify artist, fill in, edit, Radio shows exactly the list
@FakeAPI::artists = ({ name => 'Bibi & Tina', uri => 'spotify:artist:T1' }, { name => 'Bibi Blocksberg', uri => 'spotify:artist:B1' });
@FakeAPI::albums = map { { name => $_->{name}, uri => 'spotify:album:' . ($_->{name} =~ s/\W//gr), image => 'https://i/' . ($_->{name} =~ s/\W//gr) } } @$alist;
Plugins::PresetList::Spotify::clearCache(); $pl->client($c)->set(filters => {}); $pl->client($c)->set(episodes => {});
my ($cbBody, $page); my $cbf = sub { $cbBody = $_[2] };
$p = { saveSettings => 1, pref_folder3 => 'Bibi Blocksberg', pref_slot3 => 1, pref_generate3 => 1, pref_filter3 => '-Kinofilm', pref_bigCovers => 1, pref_press => 'play', pref_coverStyle => 'large' };
$page = Plugins::PresetList::Settings->handler($c, $p, $cbf); $runT->() for 1 .. 10;
is($FakeAPI::searchQuery->{query}, 'Bibi Blocksberg'); is($FakeAPI::searchQuery->{type}, 'artist');
$pr = $sp->get('presets'); is($pr->[2]{URL}, 'spotify:artist:B1', 'exact artist name preferred'); is($pr->[2]{text}, 'Bibi Blocksberg');
ok(($page // '') eq 'page' || defined $cbBody, 'page answered once Spotify answered');
my $gen = $pl->client($c)->get('episodes')->{3}; unlike($gen, qr/Kinofilm/, 'filled in with the filter applied'); like($gen, qr/^Folge 1: Auf der Kuhweide$/m);
is($p->{slots}[2]{count}, 5, 'line count shown');
$p = { saveSettings => 1, pref_slot3 => 1, pref_filter3 => '-Kinofilm', pref_episodes3 => "Folge 12\r\nFolge 2\r\nNicht da", pref_bigCovers => 1, pref_press => 'play', pref_coverStyle => 'large' };
Plugins::PresetList::Settings->handler($c, $p, $cbf); $runT->() for 1 .. 10;
is_deeply([ map { [ $_->{line}, $_->{found}, $_->{name} ] } @{ $p->{slots}[2]{listing} } ],
	[ [ 'Folge 12', 1, 'Folge 12: Bibi im Dschungel' ], [ 'Folge 2', 1, 'Folge 2: Der Hexengeburtstag' ], [ 'Nicht da', 0, '' ] ], 'checklist: match per line, not found marked');
like($p->{slots}[2]{listing}[0]{image}, qr{^https://i/}, 'checklist shows the cover');
my $view = {}; Plugins::PresetList::Settings->handler($c, $view, $cbf); is(scalar @{ $view->{slots}[2]{listing} }, 3, 'checklist also when just opening the page');
$r = FakeReq->new({ slot => 3 }); $chk->($r); $r = FakeReq->new({ slot => 3 }); $chk->($r);
is_deeply([ map { $_->{name} } @{ $r->{r}{item_loop} } ], [ 'Folge 12: Bibi im Dschungel', 'Folge 2: Der Hexengeburtstag' ], 'Radio shows exactly the episode list, in its order');
$p = { saveSettings => 1, pref_folder4 => 'Gibt es nicht' }; @FakeAPI::artists = (); Plugins::PresetList::Settings->handler($c, $p, $cbf); like($p->{warning}, qr/ARTIST_NOT_FOUND/, 'unknown series warned');
# a slow Spotify: page comes through the callback, later
{ no warnings 'redefine'; my $later; local *FakeAPI::search = sub { my ($s, $cb) = @_; $later = sub { $cb->([ { name => 'X', uri => 'spotify:artist:X1' } ]) } };
  $cbBody = undef; $p = { saveSettings => 1, pref_folder5 => 'X' };
  my $ret = Plugins::PresetList::Settings->handler($c, $p, $cbf); ok(!defined $ret && !defined $cbBody, 'waits for Spotify');
  $later->(); is($cbBody, 'page', 'page sent when Spotify answered'); is($sp->get('presets')->[4]{URL}, 'spotify:artist:X1'); }
{ no warnings 'redefine'; local *FakeAPI::search = sub {}; @Slim::Utils::Timers::t = ();
  $cbBody = undef; $p = { saveSettings => 1, pref_folder6 => 'Never' }; Plugins::PresetList::Settings->handler($c, $p, $cbf);
  ok(!defined $cbBody, 'no answer yet'); $runT->(); is($cbBody, 'page', 'page sent after timeout'); like($p->{warning}, qr/NO_ANSWER/); }
# per player: each player's preset buttons have their own lists; settings of
# old versions (plugin-wide) go to the first Radio asking, and to no other player
{ no warnings 'redefine'; my %cp;
  local *Slim::Utils::Prefs::client = sub { my ($s, $cl) = @_; return $s if $s->{n} ne 'plugin.presetlist'; $cp{$cl->{id}} ||= bless { n => 'cp', v => {} }, 'Slim::Utils::Prefs' };
  local *FakeClient::id = sub { $_[0]{id} // 1 };
  my $a = bless { id => 'A' }, 'FakeClient'; my $b = bless { id => 'B' }, 'FakeClient';
  $pl->set(listSlots => [2]); $pl->set(episodes => { 2 => 'old global' });
  is(Plugins::PresetList::Plugin::episodesText($b, 2), '', 'old plugin-wide list does not reach other players');
  ok(!Plugins::PresetList::Plugin::isListSlot($b, 2), 'their presets play as before');
  $sp->set(presets => [ undef, { URL => 'file:///x.mp3', text => 'One', type => 'audio' } ]); $main::played = undef;
  local *FakeClient::display = sub { bless {}, 'FakeDisplay' }; $Slim::Buttons::Common::functions{playPreset}->($b, 'x', 2); is($main::played, 2, 'other player: preset plays');
  local *FakeReq::client = sub { $a }; $chk->(FakeReq->new({ slot => 2 }));
  is(Plugins::PresetList::Plugin::episodesText($a, 2), 'old global', 'the Radio asking takes the old settings');
  is_deeply($pl->get('listSlots'), [], 'and they are gone from the plugin-wide settings');
  { local *FakeReq::client = sub { $b }; $chk->(FakeReq->new({ slot => 2 })); }
  is(Plugins::PresetList::Plugin::episodesText($b, 2), '', 'a second Radio does not get them');
  Plugins::PresetList::Plugin::setPlayerPref($a, 'episodes', { 1 => 'A list' });
  is(Plugins::PresetList::Plugin::episodesText($a, 1), 'A list'); is(Plugins::PresetList::Plugin::episodesText($b, 1), '', 'other player unaffected');
  Plugins::PresetList::Plugin::setPlayerPref(undef, 'listSlots', [1]); is_deeply($pl->get('listSlots'), [], 'never set plugin-wide'); }

# --- Remove in the checklist
$p = { saveSettings => 1, pref_slot3 => 1, pref_episodes3 => "Folge 1\nFolge 2\n Folge 12 \nFolge 2", pref_drop3_1 => 'Folge 2', pref_drop3_2 => 'Folge 12', pref_bigCovers => 1 };
Plugins::PresetList::Settings->handler($c, $p, $cbf);
is(Plugins::PresetList::Plugin::episodesText($c, 3), "Folge 1\nFolge 2", 'ticked lines removed, once each; other lines kept');
$p = { saveSettings => 1, pref_slot3 => 1, pref_episodes3 => "Folge 120\nFolge 1", pref_drop3_0 => 'Folge 2', pref_bigCovers => 1 };
Plugins::PresetList::Settings->handler($c, $p, $cbf);
is(Plugins::PresetList::Plugin::episodesText($c, 3), "Folge 120\nFolge 1", 'edited text wins: removing a line no longer there does nothing');
$p = { saveSettings => 1, pref_slot3 => 1, pref_episodes3 => "Folge 1", pref_drop3_0 => 'Folge 1', pref_bigCovers => 1 };
Plugins::PresetList::Settings->handler($c, $p, $cbf);
is(Plugins::PresetList::Plugin::episodesText($c, 3), '', 'all removed: list empty (all albums shown again)');
# --- 1.7: the Radio keeps its copy (stamp), covers prepared at its size, cache file
$sp->set(presets => [ { URL => 'spotify:artist:S7', text => 'Bibi', type => 'playlist' } ]); $pl->client($c)->set(listSlots => [1]); $pl->client($c)->set(episodes => {}); $pl->client($c)->set(filters => {});
$pl->client($c)->set(episodes => {}); $pl->client($c)->set(filters => {}); $pl->client($c)->set(listSlots => [1]);
@FakeAPI::albums = map { { name => "Folge $_", uri => "spotify:album:F$_", image => "https://i.scdn.co/image/ab$_" } } 1..3;
Plugins::PresetList::Spotify::clearCache(); @Slim::Utils::Timers::t = ();
$r = FakeReq->new({ slot => 1, stamp => 'old' }); $chk->($r);
ok($r->{r}{pending} && !$r->{r}{same}, 'not ready yet: pending, so the Radio does not keep it');
@Slim::Networking::SimpleAsyncHTTP::got = ();
$r = FakeReq->new({ slot => 1, large_size => 240, small_size => 120 }); $chk->($r);
is($r->{r}{view}, 'covers'); my $stamp = $r->{r}{stamp}; ok($stamp && !$r->{r}{pending}, 'stamped');
$runT->();
is_deeply(\@Slim::Networking::SimpleAsyncHTTP::got, [ map { "http://127.0.0.1:9000/imageproxy/https://i.scdn.co/image/ab$_/image_240x240_m.jpg" } 1..3 ], 'covers prepared at the Radio size, as JPEG');
is_deeply($pl->client($c)->get('coverSizes'), { large => 240, small => 120 }, 'sizes remembered');
$r = FakeReq->new({ slot => 1, stamp => $stamp }); $chk->($r);
ok($r->{r}{same} && $r->{r}{list} && !$r->{r}{item_loop}, 'unchanged: short answer');
@Slim::Networking::SimpleAsyncHTTP::got = (); $chk->(FakeReq->new({ slot => 1 })); $runT->();
is(scalar @Slim::Networking::SimpleAsyncHTTP::got, 0, 'covers prepared only once');
$pl->set(coverStyle => 'titled'); $r = FakeReq->new({ slot => 1, stamp => $stamp }); $chk->($r);
ok(!$r->{r}{same} && $r->{r}{item_loop}, 'style changed: new list sent'); isnt($r->{r}{stamp}, $stamp); $runT->();
like($Slim::Networking::SimpleAsyncHTTP::got[0], qr{/image_120x120_m\.jpg$}, 'titled style: small covers prepared');
$pl->set(coverStyle => 'large');
is(Plugins::PresetList::Plugin::coverPath({ coverid => 'ab12' }, 240), '/music/ab12/cover_240x240_m', 'library cover path');
$sp->set(presets => []); $r = FakeReq->new({ slot => 1, stamp => $stamp }); $chk->($r); ok(!$r->{r}{list} && !$r->{r}{same}, 'no longer a list');
# cache file: saved, and read back after a restart
my $cdir = tempdir(CLEANUP => 1); $sp->set(cachedir => $cdir);
Plugins::PresetList::Plugin::_saveCache(); ok(-s "$cdir/presetlist.cache", 'cache file written');
Plugins::PresetList::Spotify::clearCache(); my $n = $FakeAPI::albumCalls;
Plugins::PresetList::Plugin::_loadCache();
my $back = Plugins::PresetList::Spotify::cachedAlbums($c, 'spotify:artist:S7');
is(scalar @{ $back || [] }, 3, 'albums back from the file'); is($FakeAPI::albumCalls, $n, 'without asking Spotify');
# --- 1.8: changes pushed to the Radios; "prepare now" button
$sp->set(presets => [ { URL => 'spotify:artist:S7', text => 'Bibi', type => 'playlist' } ]); $pl->client($c)->set(listSlots => [1]);
my $changes = $Slim::Control::Request::disp{'presetlist changes'};
$r = FakeReq->new({ subscribe => 0 }); $changes->($r);
is($r->{r}{count}, 1); is($r->{r}{slot_loop}[0]{slot}, 1); ok($r->{r}{slot_loop}[0]{stamp}, 'stamp per list preset');
my $cs = FakeReq->new({ slot => 1 }); $chk->($cs); is($r->{r}{slot_loop}[0]{stamp}, $cs->{r}{stamp}, 'same stamp as check');
ok($r->{auto} && $r->{auto}[0] == 0, 'subscription registered');
my $filter = $r->{auto}[1];
ok($filter->($r, FakeNotif->new(undef, ['presetlist', 'changed', 1])), 'own player: sent again');
ok(!$filter->($r, FakeNotif->new($c, ['playlist', 'newsong'])), 'other notifications ignored');
ok(!$filter->($r, FakeNotif->new(undef, ['presetlist', 'changed', 2])), 'notification for another player ignored');
Plugins::PresetList::Plugin::_announceNow(); $sp->set(presets => [ { URL => 'spotify:artist:S7', text => 'Bibi neu', type => 'playlist' } ]); @Slim::Control::Request::notified = (); @Slim::Utils::Timers::t = ();
Plugins::PresetList::Plugin::_announceNow();
is_deeply(\@Slim::Control::Request::notified, [ [ undef, 'presetlist', 'changed', 1 ] ], 'player told, by a notification without a player (no status updates)');
Plugins::PresetList::Plugin::_announceNow(); is(scalar @Slim::Control::Request::notified, 1, 'nothing changed: nothing sent');
ok($Slim::Utils::Prefs::changes{'plugin.presetlist'}{episodes} && $Slim::Utils::Prefs::changes{server}{presets}, 'settings and presets watched');
$pl->set(coverStyle => 'titled'); $_->() for @{ $Slim::Utils::Prefs::changes{'plugin.presetlist'}{coverStyle} }; $runT->();
is(scalar @Slim::Control::Request::notified, 2, 'style changed: player told'); $pl->set(coverStyle => 'large');
# prepare now
@FakeAPI::albums = map { { name => "Folge $_", uri => "spotify:album:F$_", image => "https://i.scdn.co/image/ab$_" } } 1..4;
my $n0 = $FakeAPI::albumCalls; @Slim::Networking::SimpleAsyncHTTP::got = ();
$p = { pref_rebuild => 1, pref_slot1 => 1, pref_bigCovers => 1, pref_coverStyle => 'large', pref_press => 'play' };
Plugins::PresetList::Settings->handler($c, $p); $runT->();
ok($p->{rebuilding}, 'started'); ok($FakeAPI::albumCalls > $n0, 'Spotify asked again');
is(scalar(grep { m{/image_240x240_m\.jpg$} } @Slim::Networking::SimpleAsyncHTTP::got), 4, 'all covers prepared again');
is_deeply(Slim::Utils::Prefs::preferences("plugin.presetlist")->client($c)->get("listSlots"), [1], 'also saved the page');
my $st = Plugins::PresetList::Plugin::cacheStatus(); is($st->{spotify}, 1); is($st->{covers}, 4);
is($p->{cache}{spotify}, 1, 'status on the page');
# folder picker
{ my $fj = $Slim::Web::Pages::pagefn{qr{^plugins/PresetList/folders\.json}} || (values %Slim::Web::Pages::pagefn)[0];
  my $root = tempdir(CLEANUP => 1); mkdir "$root/Kinder Hörbücher"; mkdir "$root/Kinder Hörbücher/Bibi"; mkdir "$root/Jazz"; mkdir "$root/.hidden";
  @Slim::Utils::Misc::media = ($root);
  my $top = ${ $fj->(undef, {}) }; like($top, qr/"folders":\[\{"name":"\Q$root\E"/, 'top: the music folders');
  my $in = ${ $fj->(undef, { dir => $root, path => 'plugins/PresetList/folders.json' }) }; like($in, qr/"name":"Jazz".*"name":"Kinder Hörbücher"/s, 'subfolders, sorted'); unlike($in, qr/hidden/); like($in, qr/"parent":""/, 'up from a music folder: the top');
  my $deep = ${ $fj->(undef, { dir => "$root/Kinder Hörbücher", path => "plugins/PresetList/folders.json" }) }; like($deep, qr/"name":"Bibi"/, 'umlaut folder'); like($deep, qr/"parent":"\Q$root\E"/);
  my $out = ${ $fj->(undef, { dir => '/etc' }) }; unlike($out, qr/passwd|"path":"\/etc"/, 'nothing outside the music folders'); }
# list presets are protected: holding a preset button does not overwrite them
{ my $pp = Slim::Utils::Prefs::preferences('server')->client($c);
  Plugins::PresetList::Settings->handler($c, { saveSettings => 1, pref_slot4 => 1, pref_folder4 => "$music/Rock" });
  my $before = $pp->get('presets')->[3]{URL}; like($before, qr{/Rock$}, 'list preset 4 set');
  Plugins::PresetList::Plugin::isListSlot($c, 4) or die;
  $c->setPreset({ slot => 4, URL => 'spotify:track:x', text => 'Song', type => 'audio' });
  is($pp->get('presets')->[3]{URL}, $before, 'holding the button: list preset not overwritten');
  $c->setPreset({ slot => 9, URL => 'file:///song.mp3', text => 'Song', type => 'audio' });
  is($pp->get('presets')->[8]{URL}, 'file:///song.mp3', 'other presets saved as usual');
  Plugins::PresetList::Settings->handler($c, { saveSettings => 1, pref_slot4 => 1, pref_folder4 => "$music/Jazz" });
  like($pp->get('presets')->[3]{URL}, qr{/Jazz$}, 'the settings page overwrites a list preset');
  $c->setPreset({ slot => 9, URL => 'file:///song2.mp3', text => 'Song 2', type => 'audio' });
  Plugins::PresetList::Settings->handler($c, { saveSettings => 1, pref_slot9 => 1, pref_folder9 => "$music/Rock" });
  like($pp->get('presets')->[8]{URL}, qr{/Rock$}, 'the settings page overwrites an existing track preset'); }
# removing a list
{ my $pp = Slim::Utils::Prefs::preferences('server')->client($c);
  Plugins::PresetList::Settings->handler($c, { saveSettings => 1, pref_slot4 => 1, pref_folder4 => "$music/Rock", pref_slot9 => 1, pref_folder9 => "$music/Jazz" });
  ok(Plugins::PresetList::Plugin::isListSlot($c, 4) && Plugins::PresetList::Plugin::isListSlot($c, 9));
  Plugins::PresetList::Settings->handler($c, { saveSettings => 1, pref_slot9 => 1, pref_folder4 => "$music/Rock", pref_folder9 => "$music/Jazz" });
  ok(!Plugins::PresetList::Plugin::isListSlot($c, 4), 'unticked: no list any more'); like($pp->get('presets')->[3]{URL}, qr{/Rock$}, 'the preset itself stays');
  Plugins::PresetList::Settings->handler($c, { saveSettings => 1, pref_slot9 => 1, pref_folder4 => "$music/Rock", pref_folder9 => '' });
  ok(!$pp->get('presets')->[8], 'field emptied: preset removed'); ok(!Plugins::PresetList::Plugin::isListSlot($c, 9), 'and its list');
  my $p2 = {}; Plugins::PresetList::Settings->handler($c, $p2); is($p2->{slots}[8]{folder}, '', 'shown empty'); is($p2->{slots}[8]{on}, 0);
  $c->setPreset({ slot => 7, URL => 'file:///t.mp3', text => 'Track', type => 'audio' });
  Plugins::PresetList::Settings->handler($c, { saveSettings => 1, pref_folder7 => '' });
  is($pp->get('presets')->[6]{URL}, 'file:///t.mp3', 'a track preset (empty field) is left alone'); }
# Spotify: few requests (rate limits)
{ Plugins::PresetList::Spotify::_reset(); @FakeAPI::log = (); @Slim::Utils::Timers::t = ();
  @FakeAPI::albums = ({ name => 'Folge 1', uri => 'spotify:album:a1', image => 'https://x/1' });
  my $c2 = bless { id => 2 }, 'FakeClient';
  my @got; Plugins::PresetList::Spotify::albums($c, 'spotify:artist:A', sub { push @got, 'A' });
  Plugins::PresetList::Spotify::albums($c, 'spotify:artist:B', sub { push @got, 'B' });
  Plugins::PresetList::Spotify::albums($c2, 'spotify:artist:A', sub { push @got, 'A2' });
  is(scalar @FakeAPI::log, 1, 'one artist asked at a time'); is_deeply([ sort @got ], [ 'A', 'A2' ], 'the same artist asked once for all players');
  $runT->(); is(scalar @FakeAPI::log, 2, 'the next artist after a pause');
  ok(!grep({ $_->{include} =~ /appears_on/ } @FakeAPI::log), 'never the albums an artist only appears on');
  ok(!grep({ $_->{limit} > 500 } @FakeAPI::log), 'at most 500 albums');
  @FakeAPI::log = (); Plugins::PresetList::Spotify::albums($c, 'spotify:artist:A', sub {}, 1); $runT->() for 1 .. 3;
  is_deeply([ map { $_->{include} } @FakeAPI::log ], [ 'single,compilation' ], 'episode lists: only singles and compilations asked in addition');
  # empty answers: waits get longer
  @FakeAPI::albums = (); @FakeAPI::log = (); Plugins::PresetList::Spotify::_reset();
  my $t0 = CORE::time(); my $asked = sub { local $main::fakeTime = $t0 + $_[0]; @FakeAPI::log = (); Plugins::PresetList::Spotify::cachedAlbums($c, 'spotify:artist:E'); $runT->() for 1 .. 3; scalar @FakeAPI::log };
  is($asked->(0), 1, 'asked'); is($asked->(30), 0, 'not again within a minute'); is($asked->(70), 1, 'again after a minute');
  is($asked->(150), 0, 'then not within two minutes'); is($asked->(200), 1, 'again after two');
  # Spotify's rate limit: nothing asked while it lasts
  $Slim::Utils::Cache::c{spotty_rate_limit_exceeded} = 1; @FakeAPI::log = (); Plugins::PresetList::Spotify::_reset();
  Plugins::PresetList::Spotify::albums($c, 'spotify:artist:L', sub {});
  is(scalar @FakeAPI::log, 0, 'rate limited: not asked'); delete $Slim::Utils::Cache::c{spotty_rate_limit_exceeded};
  $runT->(); is(scalar @FakeAPI::log, 1, 'asked after the pause'); }
# the Radio reports what it stored: shown per preset on the settings page
{ no warnings qw(redefine once);
  local *Slim::Player::Client::getClient = sub { $_[0] eq $c->id ? $c : undef };
  my %en; { open(my $fh, '<:encoding(UTF-8)', 'Plugins/PresetList/strings.txt') or die; my $k; while (<$fh>) { if (/^(\S+)\s*$/) { $k = $1 } elsif (/^\tEN\t(.*)$/ && $k) { $en{$k} = $1 } } }
  local *Plugins::PresetList::Settings::string = sub { $en{$_[0]} // $_[0] };
  my $st = $Slim::Control::Request::disp{'presetlist status'}; ok($st, 'status command');
  Plugins::PresetList::Settings->handler($c, { saveSettings => 1, pref_slot4 => 1, pref_folder4 => "$music/Rock", pref_slot9 => 1, pref_folder9 => "$music/Jazz" });
  my $p0 = {}; Plugins::PresetList::Settings->handler($c, $p0); ok(!$p0->{slots}[3]{radio} && !$p0->{radio}, 'no report yet: nothing shown');
  my $stamp4 = Plugins::PresetList::Plugin::checkAnswer($c, 4)->{stamp};
  my $rq = FakeReq->new({ player => $c->id, version => '2.3.0', bytes => 3 * 1024 * 1024, s4 => "48,52,2,$stamp4", s9 => "0,0,0,old" }); $st->($rq);
  my $rx = FakeReq->new({ player => 'someone else', s1 => '1,1,0,x' }); $st->($rx);
  { package FakeClient2; sub id { 'someone else' } } ok(!Plugins::PresetList::Plugin::radioStatus(bless({}, 'FakeClient2')), 'unknown players not kept');
  my $p1 = {}; Plugins::PresetList::Settings->handler($c, $p1);
  is($p1->{slots}[3]{radio}{text}, 'Radio: 48 of 52 covers stored, 2 could not be downloaded', 'per preset: stored and failed');
  ok($p1->{slots}[3]{radio}{warn} && !$p1->{slots}[3]{radio}{old}, 'marked, list up to date');
  is($p1->{slots}[8]{radio}{text}, 'Radio: list stored'); ok($p1->{slots}[8]{radio}{old}, 'an older list on the Radio is pointed out');
  ok(!$p1->{slots}[0]{radio} || $p1->{slots}[0]{on}, 'only for list presets');
  like($p1->{radio}{text}, qr/3\.0 MB/, 'stored size shown');
  $st->(FakeReq->new({ player => $c->id, s4 => "52,52,0,$stamp4", s9 => "0,0,0,old" }));
  my $p2 = {}; Plugins::PresetList::Settings->handler($c, $p2);
  is($p2->{slots}[3]{radio}{text}, 'Radio: 52 of 52 covers stored'); ok(!$p2->{slots}[3]{radio}{warn}, 'all there: not marked'); }
done_testing;
