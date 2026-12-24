package main; use constant { WEBUI => 1, INFOLOG => 1, DEBUGLOG => 0 };
package Slim::Buttons::Common; our %functions = (playPreset => sub { $main::played = $_[2] }); our @pushed;
sub setFunction { $functions{$_[0]} = $_[1] } sub pushModeLeft { push @pushed, [@_] }
package Slim::Control::Request; our $loop;
sub executeRequest { bless {}, __PACKAGE__ } sub isStatusProcessing {0} sub getResult { $loop }
package Slim::Music::Info; sub isDir { $_[0] =~ m{/$} || -d Slim::Utils::Misc::pathFromFileURL($_[0]) } sub isPlaylist { $_[0] =~ /\.m3u$/ } sub fileName { (split m{/}, $_[0])[-1] }
package Slim::Schema; sub objectForUrl { bless { u => $_[1]{url} }, 'FakeTrack' }
package FakeTrack; sub title { 'T:' . Slim::Music::Info::fileName($_[0]{u}) } sub artistName {'Artist'} sub url { $_[0]{u} } sub coverid {7}
sub tracks { map { bless { u => "file:///p/$_.mp3" }, 'FakeTrack' } 1..2 }
package Slim::Utils::Log; sub addLogCategory { bless {} } sub info {} sub is_debug {0}
package Slim::Utils::Prefs; use Exporter 'import'; our @EXPORT = 'preferences'; my %p;
sub preferences { $p{$_[0]} ||= bless { n => $_[0], v => {} } } sub init { my ($s,$h)=@_; $s->{v}{$_} //= $h->{$_} for keys %$h }
sub get { $_[0]{v}{$_[1]} } sub set { $_[0]{v}{$_[1]} = $_[2] } sub client { my ($s, $c) = @_; return $s if $s->{n} eq "server"; $s->{cl}{$c->id} ||= bless { n => $s->{n}, v => {} } }
package Slim::Utils::Strings; use Exporter 'import'; our @EXPORT_OK = qw(cstring string); sub cstring { $_[1] } sub string { $_[0] }
package Slim::Plugin::OPMLBased; sub initPlugin { $main::opml = {@_[1..$#_]} }
package Slim::Web::Settings; sub new {} sub handler { 'page' }
package Slim::Web::HTTP::CSRF; sub protectName { $_[1] } sub protectURI { $_[1] }
package FakeDisplay; sub isa { $_[1] eq 'Slim::Display::NoDisplay' ? $main::nodisplay : 0 }
package FakeClient; sub display { bless {}, 'FakeDisplay' } sub showBriefly { $main::brief = $_[1] } sub id {1}
1;
package Slim::Control::Jive; our %prov; sub registerExtensionProvider { $prov{$_[0]} = $_[1] }
package Slim::Control::XMLBrowser; our @q; sub cliQuery { push @q, [@_] }
package Slim::Formats::XML; sub getFeedAsync { $_[1]->({ items => [ { name => 'remote' } ] }) }
package Slim::Web::Pages; our %raw; sub addRawDownload { $raw{$_[1]} = $_[2] }
package Slim::Utils::Network; sub serverURL { 'http://srv:9000' }
package Slim::Control::Request; our %disp; sub addDispatch { $disp{join ' ', @{$_[0]}} = $_[1][3] }
package FakeReq; sub new { bless { p => $_[1], r => {} }, $_[0] } sub client { bless {}, 'FakeClient' } sub getParam { $_[0]{p}{$_[1]} } sub addResult { $_[0]{r}{$_[1]} = $_[2] } sub setStatusDone {}
1;
package Slim::Utils::Misc; our @media; sub fileURLFromPath { "file://$_[0]" } sub pathFromFileURL { my $u = shift; $u =~ s{^file://}{}; $u } sub getMediaDirs { [@media] }
package Slim::Player::Client; sub clients { (bless({}, 'FakeClient')) }
package Slim::Player::Client; sub setPreset { my ($c, $a) = @_; return unless $a->{slot} && $a->{URL} && $a->{text}; my $sp = Slim::Utils::Prefs::preferences('server'); my $p = $sp->get('presets') || []; $p->[$a->{slot}-1] = { URL => $a->{URL}, text => $a->{text}, type => $a->{type} }; $sp->set(presets => $p) }
package FakeClient; our @ISA = ('Slim::Player::Client'); sub name { 'Radio' }
1;
package Slim::Utils::Unicode; use Encode ();
sub encode_locale { utf8::is_utf8($_[0]) ? Encode::encode('UTF-8', $_[0]) : $_[0] }
sub utf8decode_locale { my $s = shift; return $s if !$s || utf8::is_utf8($s); my $d = eval { Encode::decode('UTF-8', $s, Encode::FB_CROAK) }; $@ ? $s : $d }
1;
package Slim::Utils::Timers; our @t; sub setTimer { push @t, $_[2] } sub killTimers {}
package Slim::Control::Request; our (%subs, $execCount); sub subscribe { $subs{join ',', map { @$_ } @{$_[1]}} = $_[0] } sub unsubscribe {}
{ no warnings 'redefine'; sub executeRequest { $execCount++; bless {}, __PACKAGE__ } }
package FakeReq; sub addResultLoop { $_[0]{r}{$_[1]}[$_[2]]{$_[3]} = $_[4] } sub setStatusProcessing { $_[0]{processing} = 1 }
package FakeSth; sub execute { $main::likeArg = $_[1] } sub fetchrow_array { ('cov9') } sub finish {}
package FakeDbh; sub prepare_cached { $main::sql = $_[1]; bless {}, 'FakeSth' }
package Slim::Schema; sub dbh { bless {}, 'FakeDbh' }
1;
package Slim::Utils::PluginManager; our $spotty = 1; sub isEnabled { $spotty }
package Slim::Web::ImageProxy; sub proxiedImage { '/imageproxy/' . $_[0] . '/image.jpg' }
package Slim::Utils::Log; sub logger { bless {} } sub warn {}
package Slim::Utils::Log; use Exporter "import"; our @EXPORT = ("logger");
package FakeAPI; our ($albumCalls, @albums, $lastArgs) = (0);
our @log; sub artistAlbums { my ($s, $cb, $a) = @_; $albumCalls++; $lastArgs = $a; push @log, $a; $cb->([ @albums ]) }
sub artist { $_[1]->({ name => 'Bibi Blocksberg' }) }
package Plugins::Spotty::Plugin; sub getAPIHandler { bless {}, 'FakeAPI' }
package Plugins::Spotty::OPML; sub album { $_[1]->({ items => [ { name => 'Track 1', type => 'audio' } ] }) }
1;
package Slim::Utils::Timers; { no warnings 'redefine'; sub setTimer { my ($obj, $when, $code, @args) = @_; return if defined &Plugins::PresetList::Plugin::_refresh && $code == \&Plugins::PresetList::Plugin::_refresh; push @t, sub { $code->($obj, @args) } } }
package FakeAPI; our (@artists, $searchQuery); sub search { my ($s, $cb, $a) = @_; $searchQuery = $a; $cb->([ @artists ]) }
1;
package Slim::Networking::SimpleAsyncHTTP; our @got;
sub new { my ($c, $ok, $err, $o) = @_; bless { ok => $ok, err => $err }, $c }
sub get { my ($s, $url) = @_; push @got, $url; $s->{ok}->($s) }
$INC{'Slim/Networking/SimpleAsyncHTTP.pm'} = 1;
package Slim::Utils::Prefs; our %changes; sub setChange { my ($s, $cb, @names) = @_; push @{ $changes{$s->{n}}{$_} }, $cb for @names }
package Slim::Control::Request; our @notified; sub notifyFromArray { push @notified, [ $_[0] ? $_[0]->id : undef, @{$_[1]} ] }
package FakeReq; sub registerAutoExecute { $_[0]{auto} = [ $_[1], $_[2] ] }
package FakeNotif; sub new { bless { c => $_[1], cmd => $_[2] }, $_[0] } sub client { $_[0]{c} }
sub isCommand { my ($s, $spec) = @_; for my $i (0 .. $#$spec) { return 0 unless grep { $_ eq ($s->{cmd}[$i] // '') } @{ $spec->[$i] } } 1 }
1;
package FakeNotif; sub getParam { $_[1] eq '_playerid' ? $_[0]{cmd}[2] : undef }
package FakeReq; sub clientid { $_[0]->client->id }
package Slim::Web::Pages; our %pagefn; sub addPageFunction { $pagefn{$_[1]} = $_[2] }
package Slim::Utils::Cache; our %c; sub new { bless {}, shift } sub get { $c{$_[1]} } sub set { $c{$_[1]} = $_[2] }
1;
