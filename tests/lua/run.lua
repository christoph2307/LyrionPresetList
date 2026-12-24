local calls, answer = {}, nil
local queued = {}
local server = { userRequest = function(self, fn, id, req) calls.req = req; if fn then answer = fn end end,
  artworkPool = { queue = function(_, req) queued[#queued+1] = req end },
  fetchArtwork = function() error("shared artwork cache must not be used") end }
local function deliver() local list = queued; queued = {}; for _, r in ipairs(list) do r.sink("jpg:" .. r.url); r.sink(nil) end return #list end
jiveMain = { getSkinParam = function(_, k) if k == "POPUP_THUMB_SIZE" then return 120 end end }
local defined = function(_, n) return n ~= 5 end
local player = { getSlimServer = function() return server end, isPresetDefined = function(...) return defined(...) end,
  getId = function() return "00:04" end, presetPress = function(_, n) calls.pressed = n end }
appletManager = { callService = function(_, name, ...) if name == "getCurrentPlayer" then return player end; calls[name] = {...} end }
local A = require("applets.PresetList.PresetListApplet")
A.log = { warn = function() end, info = function() end }
local obj = setmetatable({}, { __index = A }); obj:init()
local F = require("jive.ui.Framework"); local Timer = require("jive.ui.Timer"); local Window = require("jive.ui.Window"); local Surface = require("jive.ui.Surface")
Timer.timers = {}
local function press(n) local l = F.listeners["play_preset_" .. n]; return l[2](l[1], { getAction = function() return "play_preset_" .. n end }) end
local function param(req, name) for _, p in ipairs(req) do local v = p:match("^" .. name .. ":(.*)") if v then return v end end end
local ev = function(n) return { getScroll = function() return n end } end
local function img(w) return w.value and w.value.data end
assert(F.listeners.play_preset_0[3] == -1, "priority")
-- plain list
calls = {}; assert(press(1) == 2); assert(param(calls.req, "large_size") == "240" and param(calls.req, "small_size") == "120", "sizes sent")
answer({ data = { list = "1", cmd = "presetlistslot1", title = "My Folder", pending = 1, stamp = "p" } })
local v = calls.browserActionRequest[2]; assert(v.actions.go.cmd[1] == "presetlistslot1" and v.text == "My Folder"); assert(not obj:_kept(player, 1), "pending not kept")
calls = {}; press(0); assert(calls.req[3] == "slot:10"); answer({ data = { list = 0 } }); assert(calls.pressed == 0 and calls.goNowPlaying)
calls = {}; press(2); answer(nil, "bad dispatch"); assert(calls.pressed == 2)
calls = {}; Timer.timers = {}; press(3); Timer.run(function(t) return t.ms == 3000 end); assert(calls.pressed == 3); answer({ data = { list = 1, cmd = "x" } }); assert(not calls.browserActionRequest, "late answer ignored")
calls = {}; assert(press(5) == 1 and not calls.req)
assert(obj:free() == false)
-- cover view (titled): covers come from the applet's own store
assert(A._coverUrl("c1", 120) == "/music/c1/cover_120x120_m" and A._coverUrl("/imageproxy/https%3A%2F%2Fi.x.co%2Fa/image.jpg", 240) == "/imageproxy/https%3A%2F%2Fi.x.co%2Fa/image_240x240_m.jpg" and not A._coverUrl("http://x/y.jpg", 240))
local items3 = { { name = "Folge 1", type = "folder", url = "file:///b/1", coverid = "c1" }, { name = "Folge 2", type = "folder", url = "file:///b/2", coverid = "c2" }, { name = "Intro", type = "track", url = "file:///b/i.mp3" } }
calls = {}; Timer.timers = {}; press(4)
answer({ data = { list = 1, cmd = "presetlistslot4", title = "Bibi", view = "covers", stamp = "s1", item_loop = items3 } })
local w = Window.created[#Window.created]; assert(w.shown and w.style == "toast_popup_mixed" and not calls.browserActionRequest)
assert(w.widgets[1].value == "Folge 1" and w.widgets[3].value == "1 / 3" and w.widgets[2].value == nil, "title at once, cover on its way")
assert(obj:_kept(player, 4).stamp == "s1", "kept")
deliver(); assert(img(w.widgets[2]) == "jpg:/music/c1/cover_120x120_m", "first cover shown when it arrived")
deliver(); assert(obj:_hasCover("/music/c2/cover_120x120_m"), "rest of the list downloaded in the background")
w.listeners[3](ev(-1)); assert(F.sounds == 1, "bump at start")
Timer.run(); -- unpack neighbours
local d = Surface.decoded
w.listeners[3](ev(1)); assert(w.widgets[1].value == "Folge 2" and img(w.widgets[2]) == "jpg:/music/c2/cover_120x120_m", "prepared neighbour: at once"); assert(Surface.decoded == d, "no unpacking again")
w.actions.go(); local g = calls.browserActionRequest[2].actions.go
assert(g.cmd[1] == "presetlistfolder" and g.params.folder == "file:///b/2")
calls = {}; w.actions.play(); assert(calls.req[1] == "playlist" and calls.req[3] == "file:///b/2" and calls.goNowPlaying)
w.listeners[3](ev(5)); assert(w.widgets[1].value == "Intro" and w.widgets[2].value == nil)
calls = {}; w.actions.go(); assert(calls.req[3] == "file:///b/i.mp3", "track plays on press")
w.actions.back(); assert(not w.shown)
-- kept list opens at once; unchanged answer changes nothing
calls = {}; Timer.timers = {}; local nWin = #Window.created
press(4); w = Window.created[#Window.created]; assert(#Window.created == nWin + 1 and w.shown and img(w.widgets[2]), "opens at once with its cover")
assert(param(calls.req, "stamp") == "s1"); answer({ data = { list = 1, same = 1, stamp = "s1" } }); assert(w.shown)
-- covers are stored ready to show: turning never unpacks or scales anything
local lfs = require("lfs"); local nbmp = 0
for name in lfs.dir(os.getenv("PL_USERDIR") .. "/presetlist/covers") do if name:match("%.bmp$") then nbmp = nbmp + 1 end end
assert(nbmp >= 2, "covers stored on the flash ready to show")
obj.covers.unpacked = {}; obj.covers.ramBytes = 0; Timer.timers = {}; local sc = Surface.scaled
w.listeners[3](ev(1)); assert(w.widgets[1].value == "Folge 2" and img(w.widgets[2]) == "jpg:/music/c2/cover_120x120_m", "cover at once, read from the flash")
w.listeners[3](ev(-1)); w.listeners[3](ev(1)); w.listeners[3](ev(-1)); w.listeners[3](ev(1))
assert(img(w.widgets[2]) == "jpg:/music/c2/cover_120x120_m", "turning fast: every cover at once")
assert(Surface.scaled == sc, "nothing scaled on the device while turning")
-- the whole list is loaded into memory in the background
Timer.run(); local all = true
for _, u in ipairs({ "/music/c1/cover_120x120_m", "/music/c2/cover_120x120_m" }) do if not obj:_isUnpacked(u) then all = false end end
assert(all, "all covers of the list in memory")
-- the server's list changed: open view updated, same album kept
calls = {}; Timer.timers = {}; press(4); w = Window.created[#Window.created]; deliver()
w.listeners[3](ev(1)); assert(w.widgets[1].value == "Folge 2")
answer({ data = { list = 1, cmd = "presetlistslot4", view = "covers", stamp = "s2", item_loop = { items3[3], items3[2], { name = "Folge 3", url = "file:///b/3", coverid = "c3" } } } })
assert(w.widgets[1].value == "Folge 2" and w.widgets[3].value == "2 / 3", "stays on the album"); assert(obj:_kept(player, 4).stamp == "s2")
-- no longer a list
calls = {}; press(4); w = Window.created[#Window.created]; answer({ data = { list = 0 } })
assert(not w.shown and calls.pressed == 4 and not obj:_kept(player, 4))
-- failing cover view falls back to the list
calls = {}; press(1); local saved = A._coverUrl; A._coverUrl = function() error("boom") end
answer({ data = { list = 1, cmd = "presetlistslot1", view = "covers", item_loop = { { name = "x", type = "folder", url = "u", coverid = "c" } } } })
assert(calls.browserActionRequest, "fallback to list"); A._coverUrl = saved
-- large view, press plays
obj.lists = {}; calls = {}; press(2)
answer({ data = { list = 1, cmd = "presetlistslot2", view = "covers", cover_style = "large", press = "play", stamp = "x2",
  item_loop = { { name = "Folge 1", type = "album", url = "spotify:album:A1", icon = "/imageproxy/x/image.jpg" }, { name = "Ohne Bild", type = "album", url = "spotify:album:A2" } } } })
local L = Window.created[#Window.created]; assert(L.style == "nowplaying" and L.shown)
local art = L.widgets[1].widgets.artwork; local label = L.widgets[2].widgets.nptrack
assert(label.value == "Folge 1" and art.value == nil, "name until the cover is here"); deliver()
assert(img(art) == "jpg:/imageproxy/x/image_240x240_m.jpg" and label.value == "", "full-height cover only")
calls = {}; L.actions.go(); assert(calls.req[1] == "playlist" and calls.req[3] == "spotify:album:A1" and calls.goNowPlaying)
L.listeners[3](ev(1)); assert(label.value == "Ohne Bild" and art.value == nil)
obj.lists = {}; calls = {}; press(2)
answer({ data = { list = 1, cmd = "c", view = "covers", cover_style = "large", press = "open",
  item_loop = { { name = "Folge 1", type = "album", url = "spotify:album:A1", icon = "/i.jpg", open_cmd = "presetlistspotify", open_key = "uri", open_value = "spotify:album:A1" } } } })
L = Window.created[#Window.created]; L.actions.go()
g = calls.browserActionRequest[2].actions.go; assert(g.cmd[1] == "presetlistspotify" and g.params.uri == "spotify:album:A1")
print("applet tests ok")
