# Preset Lists for Lyrion Music Server and the Squeezebox Radio

Turn the preset buttons of a Squeezebox into **lists**. Press a preset button
and, instead of playing everything on it at once, it shows the albums of a
music folder or of a Spotify artist as big covers, one per screen. Turn the
knob to choose, press to play.

It was made for children: one button per series ("Bibi Blocksberg", "Die drei
???", audio books), only the episodes you want, in the right order, with the
covers shown at once.

- **Folders of your music library**: albums in subfolders, or single MP3
  files directly in the folder (audio books).
- **Spotify artists** through the [Spotty](https://github.com/michaelherger/Spotty-Plugin)
  plugin: only the artist's real albums, sorted by name with numbers in order
  ("Folge 2" before "Folge 10").
- **Episode lists**: per preset button, your own list of episodes (typed, or
  filled in from all albums and then trimmed), in your order.
- **Squeezebox Radio add-on**: big covers, every list and every cover stored
  on the Radio itself, so a preset opens at once, even while the server's
  disks are asleep or something else is playing.
- Only the presets you tick change, on the player you set them up for.
  Everything else (other players, sync groups, the other presets) stays as it
  is.

## Requirements

- Lyrion Music Server 8 or newer (formerly Logitech Media Server).
- For the cover view: a Squeezebox **Radio** (also Touch, Controller, or
  SqueezePlay) with the add-on that comes with the plugin.
- Optional, for Spotify artists: the **Spotty** plugin, set up and signed in.

Players that draw their screen on the server (Squeezebox Classic, Boom,
Transporter) show the list as a normal menu.

## Install

### 1. The server plugin

**Through Lyrion's plugin list (recommended).** In the server's web
interface go to Settings > Manage Plugins, scroll to **Additional
Repositories**, add

```
https://raw.githubusercontent.com/christoph2307/LyrionPresetList/main/repo.xml
```

and click Apply. "Preset Lists" then appears among the plugins you can
install; tick it, Apply, and restart the server when asked. Updates show up
there too.

**Or by hand.** Download this repository (Code > Download ZIP) and copy the `PresetList`
folder into the server's folder for manually installed plugins. The result
must be `.../Plugins/PresetList/install.xml`.

| Server installed as | Folder for manual plugins |
|---|---|
| Debian / Ubuntu / Raspberry Pi OS package | `/usr/share/squeezeboxserver/Plugins/` |
| Fedora / RHEL package | `/usr/share/lyrionmusicserver/Plugins/` |
| macOS | `~/Library/Application Support/Squeezebox/Plugins/` |
| Windows | `Plugins` in the server's program folder, e.g. `C:\Program Files\Lyrion\server\Plugins\` |
| Docker | `/lms/Plugins/` in the container (e.g. through a volume) |

Do **not** use `<cache folder>/InstalledPlugins/Plugins/`: the server's own
plugin installer deletes any plugin there it did not install itself.

On Linux:

```bash
sudo cp -r PresetList /usr/share/squeezeboxserver/Plugins/
sudo chmod -R a+rX /usr/share/squeezeboxserver/Plugins/PresetList
sudo systemctl restart lyrionmusicserver
```

(The service is called `logitechmediaserver` on older installs.) After the
restart, "Preset Lists" is listed under Settings > Manage Plugins.

### 2. The Radio add-on

The plugin offers the add-on to the Radio itself. On the Radio:

**Settings > Advanced > Applet Installer**, tick **Preset Lists**, and
install. The Radio restarts. Later versions show up there as updates.

## Set up the preset buttons

In the server's web interface: **Settings > Manage Plugins > Preset Lists >
Settings**.

1. **Player**: choose the player whose buttons you set up, e.g. the child's
   Radio. Every player has its own settings.
2. For each preset button, in **Folder, Spotify artist or series**:
   - click **Choose folder...** and click your way to a folder of your music
     library, then **Use this folder**; or
   - type a series title, e.g. `Bibi Blocksberg` (looked up as a Spotify
     artist); or
   - paste a Spotify artist link (Spotify app: the artist > Share > Copy
     link).
3. Tick **Show list** for that button. Unticked buttons play as before.
4. Optional **Filter**: words separated by commas; only albums whose names
   contain one of them are shown, `-word` hides albums containing it, e.g.
   `Folge, -Kinofilm`.
5. Optional **Episode list** (fold-out section per button): one episode per
   line, in the order the Radio shows them. A line can be the album name, its
   number (`12` or `Folge 12`), or words from the title. Tick **Fill in all
   albums on Save** to start from all albums, then tick **Remove** next to the
   ones you don't want. Lines that match nothing are shown in red.
6. **Big covers on the Squeezebox Radio**: cover only (as large as the
   screen) or smaller with title; pressing the knob plays the whole album or
   opens its tracks.
7. **Save**.

Under each list preset, the settings page shows what the Radio has
stored, as the Radio reported it: "Radio: 48 of 52 covers stored, 2 could
not be downloaded", or "not stored yet", and whether the Radio still has an
older version of the list. Reload the page to see newer reports.

For a folder preset without an episode list, its section under Episode
lists shows what is in the folder, in the order the Radio shows it, with
the entries the filter hides greyed out.

To **remove a list**, untick **Show list** (the button then plays its preset
as before), or empty the field and Save (the preset and its list, filter
and episode list are removed). The Radio is told at once.

### Example: "Bibi Blocksberg" on button 3

1. Choose the Radio under Player.
2. In row 3 type `Bibi Blocksberg`, tick Show list, filter `-Kinofilm`.
3. Open the episode list of preset 3, tick Fill in all albums on Save, Save.
4. Tick Remove next to the special episodes, Save.

## Using it on the Radio

- **Preset button**: the list opens at once, one big cover per screen.
- **Knob**: turn to the next or previous album (a "bump" sound at the ends).
- **Press the knob** or **PLAY**: play the whole album.
- **Back**: close the list.

Holding a preset button normally saves what is playing on it. On a preset
that shows a list this is refused (the Radio says so), so the child cannot
overwrite a list by accident. List presets are changed on the settings page
only; all other presets are saved by holding the button as usual.

This works from any screen: while something else plays (Spotify too), in a
menu, from the screensaver, and right after the Radio was switched on.

## How the caching works

The lists rarely change, so everything is prepared in advance:

- **On the Radio**: the add-on stores the lists of all presets and every
  cover of every list on the Radio's own flash, and reads them back when
  the Radio starts. The Radio is a slow device, so every cover is unpacked
  and sized once, right after it is downloaded, and stored ready to show
  (up to 40 MB, about 180 covers at 240 x 240; beyond that compressed).
  When a list opens, all its covers are loaded from the flash into memory
  in the background (up to 16 MB). Turning the knob never unpacks, scales
  or downloads anything, and never waits for the server. Covers are
  written once; only new ones are added, and those no list shows any more
  are deleted.
- **Changes** are pushed by the server: when you save the settings, change a
  preset, Spotify has new albums, or the library is rescanned, the server
  tells the Radio, which then fetches only what changed. The Radio does not
  poll.
- **On the server**: lists and covers are kept in its cache folder
  (`presetlist.cache`), and covers are resized once to the Radio's size.
  Answers to the Radio never touch the music disks, so sleeping disks stay
  asleep until you actually play something.
- **Prepare all lists and covers now** (end of the settings page) reads
  everything again, e.g. after adding new albums to a folder. A library
  rescan does the same for folders.

The server is only needed to play the album you choose.

## Troubleshooting

- **Plugin not in the list**: check the folder (`.../Plugins/PresetList/install.xml`,
  not in `InstalledPlugins`) and that the server's user can read it.
- **"... is not a folder on the server"**: use **Choose folder...** instead
  of typing the path.
- **Spotify presets do nothing**: Spotty must be installed, enabled and
  signed in.
- **"Rate limit exceeded" from Spotify**: the plugin then pauses and asks
  again later by itself; the lists fill in a little later. Artists are
  asked one after another, so many artist lists at once take a while.
- **The Radio shows a plain list instead of covers**: only the very first
  time, right after setting up a preset, while the covers are being
  prepared.
- **Covers missing** after setting up: wait a minute after saving (the Radio
  downloads them in the background), or click Prepare all lists and covers
  now.
- **Covers can't be prepared on the server**: if the server's web pages need
  a password, the server can't resize them in advance (the log says so); they
  are then resized the first time they are needed.
- Server log: Settings > Advanced > Logging, category `plugin.presetlist`.

## For developers

- `PresetList/`: the server plugin (Perl) and the Radio add-on
  (`jive/PresetList/`, Lua). `jive/PresetListApplet.zip` is the add-on as
  offered to the Radio; rebuild it after changing the Lua files:

  ```bash
  cd PresetList/jive/PresetList && zip -X ../PresetListApplet.zip PresetListMeta.lua PresetListApplet.lua
  ```

- Releasing: bump `<version>` in `PresetList/install.xml` (and
  `APPLET_VERSION` in `Plugin.pm` when the add-on changed), build
  `release/PresetList-<version>.zip` with the plugin's files at the root
  (`cd PresetList && zip -qrX ../release/PresetList-<version>.zip .`), and put
  the version, address and `sha1sum` of the zip into `repo.xml`.
- `tests/perl`: tests of the server plugin against stubs of the server
  (`cd tests/perl && perl -I. test.pl`).
- `tests/lua`: tests of the Radio add-on against stubs of SqueezePlay
  (needs Lua 5.1 and LuaFileSystem:
  `cd tests/lua && PL_USERDIR=$(mktemp -d) lua5.1 run.lua && PL_USERDIR=$(mktemp -d) lua5.1 run2.lua`).

## License

MIT, see [LICENSE](LICENSE).
