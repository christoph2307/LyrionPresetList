# Preset Lists – a Lyrion Music Server plugin

Normally a preset button plays what is saved on it; if that is a music folder,
the whole folder plays. With this plugin a preset button can instead **show
the list** of the folder (or playlist) saved on it. You pick one item and play
it.

## Install

Copy the `PresetList` folder into the server's folder for manually installed
plugins, then restart Lyrion Music Server. The result must be
`.../Plugins/PresetList/install.xml`, not `.../Plugins/PresetList/PresetList/...`.

| Server installed as | Folder for manual plugins |
|---|---|
| Debian / Ubuntu / Raspberry Pi OS package (.deb) | `/usr/share/squeezeboxserver/Plugins/` |
| Fedora / RHEL package (.rpm) | `/usr/share/lyrionmusicserver/Plugins/` |
| macOS | `~/Library/Application Support/Squeezebox/Plugins/` |
| Windows | `Plugins` in the server's program folder, e.g. `C:\Program Files\Lyrion\server\Plugins\` |
| Docker, or a tarball | `Plugins/` in the server's install folder (in the Docker image: `/lms/Plugins/`, e.g. via a volume) |

**Do not** use `<cache folder>/InstalledPlugins/Plugins/`: that folder belongs
to the server's own plugin installer, which deletes any plugin there it did
not install itself.

After the restart, "Preset Lists" is listed under Settings > Manage Plugins
(Settings > Advanced > Plugins in older versions) among the active plugins.

On Linux the files must be readable by the server's user, e.g.:

    sudo cp -r PresetList /usr/share/squeezeboxserver/Plugins/
    sudo chmod -R a+rX /usr/share/squeezeboxserver/Plugins/PresetList
    sudo systemctl restart lyrionmusicserver

(The service is called `logitechmediaserver` on older installs.)

## Use

Lyrion cannot save a music folder as a preset from its browse menus, so this
plugin's settings page does it:

1. Web interface: Settings > Manage Plugins > Preset Lists > Settings
   (Settings > Advanced > Plugins in older versions).
2. **Player**: choose the player whose presets you set, e.g. your Radio.
3. For a preset number, click **Choose folder...** and click your way to
   the folder (**Up** goes back, **Use this folder** puts it in the field
   and ticks **Show list**), or type it. Then Save.
   "Saved on the preset now" then shows the folder's name.
4. Press that preset button. The folder's list appears: subfolders and
   playlists open further lists; select a track and press PLAY to play it.
   Pressing PLAY on a subfolder plays the tracks in it.

Unticked presets, and presets holding a single track or stream, still play
straight away as before. Presets that are menus (type "link", e.g. a radio
directory) become browsable on ticked slots.

All ticked presets are also listed under **My Apps > Preset Lists** (web UI,
Material Skin, iPeng/Squeezer, and the Radio/Touch menus).

## Squeezebox Radio (and Touch, Controller)

These players draw their own screens, so they need a small add-on (an
"applet") on the player itself. The server plugin above offers it:

1. Install and set up the server plugin as above.
2. On the Radio: **Settings > Advanced > Applet Installer**. "Preset Lists"
   is in the list; select it, choose Install, and let the Radio restart.
3. Press a ticked preset key: the list of that folder opens on the Radio's
   screen. Turn the knob to a track and press it (or PLAY) to play it.
   Subfolders open further lists.

The applet asks the server about each preset key press. Presets that are not
ticked play as before. If the server does not answer within 3 seconds, the
preset plays as before too.

To remove it: Settings > Advanced > Applet Installer, select Preset Lists,
choose Remove.

The applet's source is in `jive/PresetList/` (`PresetListApplet.lua`,
`PresetListMeta.lua`); `jive/PresetListApplet.zip` is what the Radio
downloads. If you change the Lua files, rebuild the zip with the two files at
its top level and raise `APPLET_VERSION` in `Plugin.pm`, so the Radio offers
the update.

## Big covers on the Radio

If a preset holds albums (subfolders, or a Spotify artist's albums) or single
files (e.g. one MP3 per audio book) with covers, the Radio shows them one at
a time:

- turn the knob to flip through,
- press the knob or PLAY to play the whole album (or file),
- Back closes the cover view.

Settings (under "Big covers on the Squeezebox Radio"):

- **Cover only, as large as the screen allows** (default): the cover fills
  the screen's height (240 pixels, the Now Playing layout), no text; entries
  without a cover show their name. Or **Smaller cover with title**: the
  layout of the Radio's cover pop-up (120 pixels), with title and "3 / 25".
- **Pressing the knob plays the whole album** (default), or **opens the
  album's tracks**.

A file's cover is the picture embedded in it, or else the folder's cover
image (cover.jpg, folder.jpg).

## Spotify artists (with the Spotty plugin)

A preset can hold a Spotify artist, e.g. an audio book series. Its button then
shows the artist's albums:

1. In the Spotify app: the artist's page > Share > Copy link to artist.
2. Plugin settings: paste the link into the preset's "Folder or Spotify
   artist" field, tick Show list, Save. The preset gets the artist's name.
   (An artist saved as a preset from Spotty's menus works too.)
3. Optional, in the preset's **Filter** field: words separated by commas.
   Only albums whose name contains one of them are shown; a word starting with
   `-` hides albums containing it. Example: `Folge, -Kinofilm` shows the
   numbered episodes and hides the film albums.

Only the artist's own albums are listed: no singles, compilations or albums
they only appear on. They are sorted by name with numbers in order ("Folge 2"
before "Folge 10"). Covers come through this server's image proxy. For episode
lists, singles and compilations are looked at too.

Spotify allows only a few requests in a short time. So the albums of an
artist are kept for 12 hours (for all players together) and refreshed in the
background; artists are asked one after another with a pause between them;
and after an empty answer or Spotify's "rate limit exceeded" the plugin waits
longer each time (1, 2, 4 ... minutes, at most an hour). A new artist list
may therefore take a few seconds to fill.

The filter also works for folder presets (on the names of the subfolders and
files directly in the preset folder).

## Episode lists (your own list per preset button)

Each preset button can have its own list, so a child sees only the real
episodes, in the right order:

1. Plugin settings, choose the player (e.g. your Radio).
2. In the preset's "Folder, Spotify artist or series" field type the series
   title, e.g. `Bibi Blocksberg` (it is looked up as a Spotify artist; a
   Spotify link or a folder works too). Tick Show list.
3. Under **Episode lists**, open that preset, tick **Fill in all albums on
   Save** and Save. The list is filled with all the artist's albums (or the
   folder's entries), sorted by name with numbers in order, with the
   preset's filter applied.
4. Above the list, each episode is shown with its cover and the album it
   matches. Tick **Remove** next to the special episodes and Save. (You can
   also delete or reorder lines in the text field, or write the whole list
   yourself without filling it in.)

The Radio then shows exactly these episodes, in this order. A line can be the
album's full name, just its number (`12` or `Folge 12`), or words from its
title; lines starting with `#` are ignored. Lines without a matching album
are marked "not found" in red in the list above the text field. Empty the list to show all
albums again (then the filter applies).

Everything per preset button (folder or series, Show list, filter, episode
list) is set per player: choose the player at the top of the page. Settings
from older versions apply to all players until a player gets its own.

## Cache and speed

The lists rarely change, so they are prepared in advance and kept:

- **On the server:** the folder lists and Spotify albums are kept in memory
  and in the file `presetlist.cache` in the server's cache folder, so they
  are there at once after a restart. The server reads them in the background
  30 seconds after start, when a player connects, after saving the settings,
  after each library rescan, and every 6 hours. A folder whose content
  changed is read again; Spotify albums are refreshed twice a day.
- **Covers:** the server resizes each cover once, to the size the Radio
  shows it, and keeps it in its artwork cache. The Radio then only loads
  small images (Spotify covers as JPEG) and never scales big ones itself.
  If the server's web pages need a password, this does not work (the log
  says so); the covers are then resized on the first look.
- **On the Radio (add-on 2.1.0):** the Radio stores the lists of all presets
  and every cover of every list on its own flash, and reads them back when
  it starts. Every cover is unpacked and sized once, right after it is
  downloaded, and stored ready to show (up to 40 MB, about 180 covers at
  240 x 240; beyond that compressed, then up to 3 MB in memory). When a
  list opens, all its covers are loaded from the flash into memory in the
  background. A preset key opens its list and covers from there at once:
  without asking the server, while the server's disks are asleep, while
  something else plays (Spotify too), in any menu, and right after the
  Radio was switched on. The server is only needed to play the album you
  choose. The Radio does not poll: the server tells it when a list changed,
  and it then fetches only the changed lists and new covers, over its own
  connection (Now Playing covers never wait for it).
- **Server and sleeping disks:** answers to the Radio come from the
  server's cache and never touch the music disks. Folders are read again
  after a library rescan, or with the button below.
- **Prepare all lists and covers now:** the button at the end of the
  settings page saves the page, reads all lists again (Spotify too) and
  prepares all covers again. The line above it shows what is prepared; the
  Radios get the new lists automatically when they are ready.
- **Big covers** fill the screen's height (240 x 240 on the Radio), so the
  whole cover is visible.
- **Turning the knob:** every cover appears at once, also when you spin
  the knob fast: nothing is unpacked or scaled while turning.

If you press a preset before its list is ready (just after installing), the
Radio shows the plain list that one time.

## What the Radio has stored

The Radio add-on (2.3.0 or later) tells the server what it has stored, after
each download run and every 25 covers during one. The settings page shows it
under each list preset ("Radio: 48 of 52 covers stored, 2 could not be
downloaded"), and below the table when the Radio reported and how many MB of
covers it holds.

## Removing a list

Untick **Show list** to make the button play its preset as before, or empty
the field and Save to remove the preset with its list, filter and episode
list. The Radio is told at once.

## Protected list presets

Holding a preset button (on the Radio, another player, or in an app) saves
what is playing on it. For presets ticked **Show list** this is refused: the
Radio shows "Preset N shows a list", and the list stays. Change list presets
on the settings page; untick **Show list** to save on that button by holding
it again.

## Only the presets, nothing else

The plugin changes only the preset buttons you tick, on the player you set
them up for. Everything else stays as it is:

- Other players (also ones synced with the Radio) are not touched: their
  presets play as before. Settings of versions before 1.5 (one set for all
  players) are moved to the first Radio with the add-on that asks for its
  lists, and to no other player.
- The server tells a Radio about changed lists with a notification that
  names no player, so it does not trigger the players' own status updates
  (Now Playing, sync groups).
- On the Radio, the add-on leaves every preset that is not a list to the
  Radio itself (as soon as it knows the server's list presets).

## Which players

- **Squeezebox Boom, Classic (SB2/SB3), Transporter**, and any player with a
  server-drawn display: the list opens on the player's screen when the preset
  button is pressed. No applet needed.
- **Squeezebox Radio, Touch, Controller**: with the applet installed, the list
  opens on the player's screen. Without it, the button shows a short message
  saying where to install it.
- **piCorePlayer / Jivelite**: the applet is written for the Radio's
  software and is untested on Jivelite; use My Apps > Preset Lists there.
