local reqs, subs, unsubs = {}, {}, {}
local answer
local comet = { subscribe = function(_, ch, fn, id, req) subs[#subs+1] = { ch = ch, fn = fn, req = req } end,
  unsubscribe = function(_, ch, fn) unsubs[#unsubs+1] = ch end }
local fetched, queued = {}, {}
local reports = {}
local server = { comet = comet, userRequest = function(_, fn, id, req) if req[1] == "presetlist" and req[2] == "status" then reports[#reports+1] = { id = id, req = req } return end reqs[#reqs+1] = req; answer = fn end,
  artworkPool = { queue = function(_, req) queued[#queued+1] = req; fetched[#fetched+1] = req.url end } }
local function deliver(size) local list = queued; queued = {}; for _, r in ipairs(list) do r.sink(string.rep("x", size or 20000)); r.sink(nil) end return #list end
local player = { getSlimServer = function() return server end, isPresetDefined = function(_, n) return n == 2 end, getId = function() return "p" end }
local other = { getSlimServer = function() return server end, isPresetDefined = function() return false end, getId = function() return "q" end }
jiveMain = { getSkinParam = function() return nil end }
local current = player
appletManager = { callService = function(_, name, ...) if name == "getCurrentPlayer" then return current end end }
local A = require("applets.PresetList.PresetListApplet"); A.log = { warn = function() end, info = function() end }
local Timer = require("jive.ui.Timer"); local F = require("jive.ui.Framework"); local Window = require("jive.ui.Window")
local function param(req, name) for _, p in ipairs(req) do local v = p:match("^" .. name .. ":(.*)") if v then return v end end end
local o = setmetatable({}, { __index = A }); o:init()
Timer.run(function(t) return t.ms == 5000 end)
assert(#subs == 1 and subs[1].ch == "/slim/presetlistchanges/p" and subs[1].req[2] == "changes" and subs[1].req[3] == "subscribe:0", "subscribed")
assert(#reqs == 0, "no polling")
subs[1].fn({ data = { count = 2, slot_loop = { { slot = 2, stamp = "a" }, { slot = 3, stamp = "b", pending = 1 } } } })
assert(#reqs == 1 and reqs[1][3] == "slot:2" and reqs[1][4] == "large_size:240", "fetches the changed list only")
answer({ data = { list = 1, cmd = "presetlistslot2", view = "covers", stamp = "a", item_loop = { { name = "A1", url = "u1", coverid = "c1" }, { name = "A2", url = "u2", coverid = "c2" } } } })
Timer.run(function(t) return t.ms == 500 end)
assert(o:_kept(player, 2).stamp == "a" and not o.fetching)
deliver(); deliver(); deliver()
assert(fetched[1] == "/music/c1/cover_120x120_m" and fetched[2] == "/music/c2/cover_120x120_m" and #fetched == 2, "all covers of the list, once each")
for i = 1, 5 do Timer.run(function(t) return t.ms ~= 9000 end) end; assert(#reqs == 1, "no requests without a change")
local l = F.listeners["play_preset_2"]; l[2](l[1], { getAction = function() return "play_preset_2" end })
local w = Window.created[#Window.created]; assert(w.shown and w.widgets[1].value == "A1" and #reqs == 1, "opened without asking")
subs[1].fn({ data = { count = 2, slot_loop = { { slot = 2, stamp = "a2" }, { slot = 3, stamp = "b" } } } })
assert(param(reqs[2], "stamp") == "a")
answer({ data = { list = 1, cmd = "presetlistslot2", view = "covers", stamp = "a2", item_loop = { { name = "A0", url = "u0", coverid = "c0" }, { name = "A1", url = "u1", coverid = "c1" } } } })
assert(w.widgets[1].value == "A1" and w.widgets[3].value == "2 / 2", "open view updated, same album")
Timer.run(function(t) return t.ms == 500 end); assert(reqs[3][3] == "slot:3")
answer({ data = { list = 1, cmd = "presetlistslot3", stamp = "b" } }); Timer.run(function(t) return t.ms == 500 end)
subs[1].fn({ data = { count = 1, slot_loop = { { slot = 3, stamp = "b" } } } })
assert(not o:_kept(player, 2) and o:_kept(player, 3) and #reqs == 3, "removed list forgotten, nothing fetched")
current = other; o:notify_playerCurrent(other); Timer.run(function(t) return t.ms == 3000 end)
assert(unsubs[1] == "/slim/presetlistchanges/p" and subs[2].ch == "/slim/presetlistchanges/q", "follows the new player")
local o2 = setmetatable({}, { __index = A }); o2:init(); current = player; reqs = {}; Timer.timers = {}
o2:_follow(player); Timer.run(function(t) return t.ms == 9000 end)
assert(#reqs == 1 and reqs[1][3] == "slot:2", "older plugin: loads once")
print("push ok")
-- presets that are not lists are left to the Radio itself
player.isPresetDefined = function() return true end
local o3 = setmetatable({}, { __index = A }); o3:init(); current = player; reqs = {}; subs = {}
o3:_follow(player); subs[1].fn({ data = { count = 1, slot_loop = { { slot = 3, stamp = "b", pending = 1 } } } })
local l1 = F.listeners["play_preset_2"]
assert(l1[2](o3, { getAction = function() return "play_preset_2" end }) == 1 and #reqs == 0, "not a list: untouched")
assert(l1[2](o3, { getAction = function() return "play_preset_3" end }) == 2, "list still being prepared: handled")
print("not-a-list ok")
-- the store: a long list is downloaded once, flipping through it never downloads again
local o4 = setmetatable({}, { __index = A }); o4:init(); queued = {}; fetched = {}; Timer.timers = {}
local many = {} for i = 1, 60 do many[i] = { name = "Folge " .. i, url = "u" .. i, coverid = "c" .. i } end
o4.lists = { p = { [1] = { stamp = "m", data = { view = "covers", cover_style = "large", item_loop = many } } } }
o4:_downloadAll(player, server); for i = 1, 70 do deliver() end
assert(#fetched == 60, "60 covers downloaded"); assert(o4.covers.bytes == 60 * 20000)
local view = o4:_openCovers(player, server, "T", many, "large", "play"); local W = Window.created[#Window.created]
for i = 1, 59 do W.listeners[3]({ getScroll = function() return 1 end }); Timer.run() end
for i = 1, 59 do W.listeners[3]({ getScroll = function() return -1 end }); Timer.run() end
assert(#fetched == 60 and #queued == 0, "flipping through 60 covers twice: no download again")
assert(W.widgets[1].widgets.artwork.value, "cover shown")
assert(#o4.covers.unpacked == 60 and o4.covers.ramBytes <= 16 * 1024 * 1024, "the whole list held in memory, within 16 MB")
-- covers no list shows any more are dropped; the cap stops the store
o4.lists.p[1].data.item_loop = { many[1], many[2] }; o4:_downloadAll(player, server)
assert(o4.covers.bytes == 2 * 20000 and not o4:_hasCover("/music/c3/cover_240x240_m"), "unused covers dropped")
local Sys = require("jive.System"); local function freshDir() local d = os.tmpname(); os.remove(d); require("lfs").mkdir(d); Sys.dir = d; return d end
freshDir(); local o5 = setmetatable({}, { __index = A }); o5:init(); queued = {}; fetched = {}
o5.lists = { p = { [1] = { stamp = "m", data = { view = "covers", cover_style = "large", item_loop = many } } } }
o5:_downloadAll(player, server); for i = 1, 70 do deliver(1024 * 1024) end
assert(o5.covers.bytes == 40 * 1024 * 1024 and o5.covers.memBytes == 3 * 1024 * 1024 and #fetched == 44, "40 MB on the flash, then 3 MB in memory, then stops")
-- a failed download does not block the rest
freshDir(); local o6 = setmetatable({}, { __index = A }); o6:init(); queued = {}; fetched = {}
o6.lists = { p = { [1] = { stamp = "m", data = { view = "covers", cover_style = "large", item_loop = { many[1], many[2] } } } } }
o6:_downloadAll(player, server); local r = queued[1]; queued = {}; r.sink(nil, "404"); deliver()
assert(#fetched == 2 and o6:_hasCover("/music/c2/cover_240x240_m") and not o6:_hasCover("/music/c1/cover_240x240_m"), "goes on after an error")
-- after a restart of the Radio: lists and covers back from the flash, without any server
local dir7 = freshDir(); local o7 = setmetatable({}, { __index = A }); o7:init(); queued = {}; fetched = {}; Timer.timers = {}
local data7 = { list = 1, cmd = "presetlistslot1", view = "covers", cover_style = "large", press = "play", stamp = "r1", item_loop = { many[1], many[2], many[3] } }
o7:_keep(player, server, 1, data7); for i = 1, 5 do deliver() end
Timer.run(function(t) return t.ms == 2000 end)
local f = io.open(dir7 .. "/presetlist/lists.lua"); assert(f, "lists stored on the flash"); f:close()
local n = 0; for name in require("lfs").dir(dir7 .. "/presetlist/covers") do if name:match("%.bmp$") then n = n + 1 elseif name:match("%.img$") then n = 100 end end
assert(n == 3, "covers stored on the flash, ready to show (no compressed copies)")
-- the Radio restarts, the server is asleep (no player connected yet)
local o8 = setmetatable({}, { __index = A }); o8:init(); queued = {}; fetched = {}; Timer.timers = {}
local savedCall = appletManager.callService
appletManager.callService = function(_, name, ...) if name == "getCurrentPlayer" then return nil end return savedCall(_, name, ...) end
local nW = #Window.created
local l8 = F.listeners["play_preset_1"]
assert(l8[2](o8, { getAction = function() return "play_preset_1" end }) == 2, "preset key handled without player or server")
local W8 = Window.created[#Window.created]; assert(#Window.created == nW + 1 and W8.shown, "list opened from the flash")
assert(W8.widgets[1].widgets.artwork.value and W8.widgets[1].widgets.artwork.value.data == "xxxxxxxxxxxxxxxxxxxx" or W8.widgets[1].widgets.artwork.value, "cover from the flash")
assert(#fetched == 0, "nothing asked from the server")
F.ticks = 50000; W8.listeners[3]({ getScroll = function() return 1 end }); assert(W8.widgets[1].widgets.artwork.value, "next cover at once, from the flash")
appletManager.callService = savedCall
-- own connection to the server, apart from the Radio's artwork connection
local Pool = require("jive.net.HttpPool")
freshDir(); local o9 = setmetatable({}, { __index = A }); o9:init()
local srv9 = { getIpPort = function() return "10.0.0.5", 9000 end, artworkPool = { queue = function() error("shared artwork pool used") end } }
o9:_download(srv9, "/music/z/cover_240x240_m", function() end)
local own = Pool.made[#Pool.made]; assert(own.ip == "10.0.0.5" and #own.q == 1, "own pool")
own.q[1].sink("img"); assert(o9:_hasCover("/music/z/cover_240x240_m"))
-- the flash is written only for what is new
freshDir(); local oa = setmetatable({}, { __index = A }); oa:init(); queued = {}; Timer.timers = {}
local writes = 0; local Sys2 = require("jive.System"); local realWrite = Sys2.atomicWrite
Sys2.atomicWrite = function(...) writes = writes + 1; return realWrite(...) end
local da = { list = 1, cmd = "c", view = "covers", stamp = "w1", item_loop = { many[1], many[2] } }
oa:_keep(player, server, 1, da); deliver(); deliver(); Timer.run(function(t) return t.ms == 2000 end)
assert(writes == 1, "list written once")
local realOpen = io.open; local coverWrites = 0
io.open = function(path, mode) if mode == "wb" then coverWrites = coverWrites + 1 end return realOpen(path, mode) end
oa:_keep(player, server, 1, { list = 1, cmd = "c", view = "covers", stamp = "w1", item_loop = { many[1], many[2] } })
oa:_downloadAll(player, server); Timer.run(function(t) return t.ms == 2000 end)
assert(writes == 1 and coverWrites == 0 and #queued == 0, "same list again: nothing written, nothing downloaded")
oa:_keep(player, server, 1, { list = 1, cmd = "c", view = "covers", stamp = "w2", item_loop = { many[1], many[2], many[3] } })
deliver(); Timer.run(function(t) return t.ms == 2000 end)
assert(writes == 2 and coverWrites == 1, "one new album: the list and only its new cover written")
io.open = realOpen; Sys2.atomicWrite = realWrite
-- covers from 2.0.0 (compressed on the flash) are made ready once, in the background
local dirc = freshDir(); local oc = setmetatable({}, { __index = A }); oc:init(); queued = {}; fetched = {}; Timer.timers = {}
local Surf = require("jive.ui.Surface"); Surf.saveable = false
oc.lists = { p = { [1] = { stamp = "c", data = { view = "covers", cover_style = "large", item_loop = { many[1], many[2] } } } } }
oc:_downloadAll(player, server); deliver(); deliver()
local cu = oc:_allCoverUrls(player); assert(#cu == 2)
assert(oc:_hasCover(cu[1]) and not oc:_isReady(cu[1]), "old: compressed")
Surf.saveable = true
local od = setmetatable({}, { __index = A }); od:init(); od.lists = oc.lists; queued = {}; Timer.timers = {}
od:_downloadAll(player, server); Timer.run()
assert(#queued == 0 and od:_isReady(cu[1]) and od:_isReady(cu[2]), "made ready without downloading again")
assert(not od.covers.index[od:_coverName(cu[1])], "compressed copy removed")
-- holding a preset button: list presets are not overwritten, others are
do
	local oh = setmetatable({}, { __index = A }); oh:init()
	oh.listed = { [player:getId()] = { [3] = true } }
	local h = F.listeners["set_preset_3"]; assert(h and h[3] == -1, "hold watched first")
	local nW = #Window.created
	assert(h[2](oh, { getAction = function() return "set_preset_3" end }) == 2, "list preset: hold refused")
	assert(#Window.created == nW + 1 and Window.created[#Window.created].brief, "and the Radio says why")
	assert(h[2](oh, { getAction = function() return "set_preset_5" end }) == 1, "other presets: saved as usual")
end
-- like the Radio: hex of numbers of 2^31 and more comes out as 0
do
	local realFormat = string.format
	string.format = function(fmt, ...)
		local args = { ... }
		if fmt:find("x") then
			for i, v in ipairs(args) do
				if type(v) == "number" and v >= 2147483648 then args[i] = 0 end
			end
		end
		return realFormat(fmt, unpack(args))
	end
	local seen, n = {}, 0
	for i = 1, 2000 do
		local name = A._hash("/music/" .. string.rep("ab", i % 7) .. i .. "/cover_240x240_m")
		assert(name ~= "0000000000000000", "no zero name")
		assert(not seen[name], "every cover its own file: " .. name)
		seen[name] = true
	end
	assert(A._hash("/imageproxy/https%3A%2F%2Fi.scdn.co%2Fimage%2Fab67/image_240x240_m.jpg") ~= A._hash("/imageproxy/https%3A%2F%2Fi.scdn.co%2Fimage%2Fab68/image_240x240_m.jpg"))
	string.format = realFormat
end
-- the Radio tells the server what it has stored, per preset
do
	local function param(req, key) for _, v in ipairs(req) do local k, val = v:match("^([^:]+):(.*)$") if k == key then return val end end end
	freshDir(); local os_ = setmetatable({}, { __index = A }); os_:init(); queued = {}; fetched = {}; Timer.timers = {}; reports = {}
	local items = { many[1], many[2], many[3] }
	os_:_keep(player, server, 2, { list = 1, cmd = "c", view = "covers", cover_style = "large", stamp = "st2", item_loop = items })
	os_:_keep(player, server, 5, { list = 1, cmd = "d", title = "Plain", stamp = "st5" })
	-- one cover fails
	local list = queued; queued = {}
	list[1].sink(nil, "404 Not Found"); for k = 2, #list do list[k].sink("img"); list[k].sink(nil) end
	for _ = 1, 5 do deliver() end
	local last = reports[#reports]; assert(last, "reported")
	assert(last.id == nil, "sent without a player (nothing else on the server reacts)")
	assert(param(last.req, "player") == "p" and param(last.req, "version") == "2.3.0")
	assert(param(last.req, "s2") == "2,3,1,st2", "preset 2: 2 of 3 stored, 1 failed: " .. tostring(param(last.req, "s2")))
	assert(param(last.req, "s5") == "0,0,0,st5", "preset 5: a list without covers")
	local n = #reports; os_:_report(player, server); assert(#reports == n, "nothing new: not sent again")
end
print("store ok")
