--[[
Preset Lists for the Squeezebox Radio (and Touch / Controller / SqueezePlay).

Pressing a preset key normally plays the preset. For the presets ticked in
the server plugin "Preset Lists", this applet opens the list of the folder,
playlist or Spotify artist saved on the preset instead; select an item to
play it.

Quick: the applet keeps the lists of all presets and their covers, and
opens a kept list at once on a key press, without asking the server. It
does not poll: it subscribes to "presetlist changes" for the player, and the
server sends the stamps of the lists again whenever one of them changed;
the applet then fetches only the changed lists (and their new covers).
With an older server plugin it asks on each key press instead.

Everything on the Radio itself: the lists and every cover of every list are
stored on the Radio's own flash (userpath/presetlist), at the size they are
shown, and read back when the Radio starts. A preset key opens its list and
covers from there at once, without the server: also while the server's
disks are asleep, while something else plays (Spotify too), in any menu,
and right after the Radio was switched on. The server is only needed to play
what is chosen, and to send new or changed lists (it tells the Radio).
The covers are kept apart from the Radio's shared artwork cache, so nothing
else on the Radio pushes them out. The cover shown and the next ones are
unpacked ahead, so turning the knob shows each cover at once.

If the preset shows no list, or the server does not answer, the preset plays
as before.
--]]

local ipairs, pairs, pcall, tonumber, tostring, type = ipairs, pairs, pcall, tonumber, tostring, type
local loadfile, setfenv = loadfile, setfenv
local io            = require("io")
local math          = require("math")
local os            = require("os")
local string        = require("string")
local table         = require("table")
local lfs           = require("lfs")

local oo            = require("loop.simple")
local Applet        = require("jive.Applet")
local Framework     = require("jive.ui.Framework")
local Group         = require("jive.ui.Group")
local Icon          = require("jive.ui.Icon")
local Label         = require("jive.ui.Label")
local Surface       = require("jive.ui.Surface")
local Timer         = require("jive.ui.Timer")
local RequestHttp   = require("jive.net.RequestHttp")
local HttpPool      = require("jive.net.HttpPool")
local Task          = require("jive.ui.Task")
local System        = require("jive.System")
local dumper        = require("jive.utils.dumper")
local Window        = require("jive.ui.Window")

local appletManager = appletManager
local jiveMain      = jiveMain
local jnt           = jnt

module(..., Framework.constants)
oo.class(_M, Applet)


local ANSWER_TIMEOUT_MS = 3000       -- wait this long for the server, then play the preset
local START_DELAY_MS    = 5000       -- follow the player's lists this long after start
local FOLLOW_DELAY_MS   = 3000       -- and after another player is chosen
local PRELOAD_GAP_MS    = 500        -- between two lists while fetching
local CHANNEL           = "/slim/presetlistchanges/"
local LOAD_TICK_MS      = 20         -- an open list's covers: one read from the flash per tick
local CONVERT_TICK_MS   = 50         -- older compressed covers: one made ready per tick
local RAM_MAX_BYTES     = 16 * 1024 * 1024  -- ready covers held in memory (about 70 at 240 x 240)
local DISK_MAX_BYTES    = 40 * 1024 * 1024  -- covers stored on the flash, ready to show
local MEM_MAX_BYTES     = 3 * 1024 * 1024   -- if the flash is full: kept in memory instead
local DOWNLOAD_TIMEOUT  = 60000      -- give up on one cover after this long (sleeping disks)
local VERSION           = "2.3.0"    -- (as APPLET_VERSION in the plugin)
local REPORT_EVERY      = 25         -- tell the server what is stored after this many covers
local SAVE_DELAY_MS     = 2000       -- write the lists to the flash this long after a change


function init(self)
	self.listeners = {}
	self.lists     = {}    -- player id => slot => { stamp = ..., data = answer }
	self.listed    = {}    -- player id => { slot => true } for the list presets
	self.covers    = {     -- the covers of all lists, kept by this applet
		index    = {},     -- file name => bytes, of the covers on the flash
		bytes    = 0,
		mem      = {},     -- url => compressed image (if the flash is full)
		memBytes = 0,
		unpacked = {},     -- { url, image }, most recent last
		loading  = {},     -- url => { callbacks }
		pools    = {},     -- "ip:port" => own connection to the server
		failed   = {},     -- url => true for covers that could not be downloaded
	}

	-- the lists and covers stored on the flash: there at once, without the server
	self:_loadState()

	-- priority -1: called before the SlimBrowser's own preset handling
	for n = 0, 9 do
		self.listeners[#self.listeners + 1] =
			Framework:addActionListener("play_preset_" .. n, self, _presetAction, -1)
		-- holding the button would save what plays on the preset: not on lists
		self.listeners[#self.listeners + 1] =
			Framework:addActionListener("set_preset_" .. n, self, _holdAction, -1)
	end

	-- follow the lists of the current player
	if jnt then
		jnt:subscribe(self)
	end

	self.startTimer = Timer(START_DELAY_MS, function()
		self:_follow(appletManager:callService("getCurrentPlayer"))
	end, true)
	self.startTimer:start()
end


-- stay loaded: the preset keys are watched all the time
function free(self)
	return false
end


function notify_playerCurrent(self, player)
	if not player or player == self.followed then
		return
	end

	if self.currentTimer then
		self.currentTimer:stop()
	end
	self.currentTimer = Timer(FOLLOW_DELAY_MS, function() self:_follow(player) end, true)
	self.currentTimer:start()
end


-- Subscribe to the changes of a player's lists. The server answers at once
-- (and again after reconnecting, and whenever a list changed).
function _follow(self, player)
	local server = player and player:getSlimServer()
	if not server then
		return
	end

	if self.followed == player and self.followedServer == server then
		return
	end

	-- stop following the previous player
	if self.followedServer and self.followedServer.comet and self.sink then
		pcall(self.followedServer.comet.unsubscribe, self.followedServer.comet,
			CHANNEL .. self.followed:getId(), self.sink)
	end

	self.followed       = player
	self.followedServer = server
	self.pushing        = false

	if not server.comet then
		return self:_preload(player)
	end

	self.sink = function(chunk, err)
		local data = chunk and chunk.data
		if err or not data then
			return
		end
		if data.count == nil and not data.slot_loop then
			return
		end
		self.pushing = true
		self:_sync(player, server, data)
	end

	server.comet:subscribe(CHANNEL .. player:getId(), self.sink, player:getId(),
		{ "presetlist", "changes", "subscribe:0" })

	-- an older server plugin does not know "changes": load once the old way
	Timer(ANSWER_TIMEOUT_MS * 3, function()
		if not self.pushing and self.followed == player then
			self:_preload(player)
		end
	end, true):start()
end


-- the server's stamps: fetch the lists that changed, forget the ones gone
function _sync(self, player, server, data)
	if self.fetching then
		self.resync = { player, server, data }
		return
	end

	local id    = player:getId()
	local lists = self.lists[id] or {}
	self.lists[id] = lists

	local all, changed, listed = {}, {}, {}

	for _, entry in ipairs(data.slot_loop or {}) do
		local slot = tonumber(entry.slot)
		if slot then
			listed[slot] = true
			all[#all + 1] = slot
			local kept = lists[slot]
			if not entry.pending and (not kept or kept.stamp ~= entry.stamp) then
				changed[#changed + 1] = slot
			end
		end
	end

	self.listed[id] = listed
	self.lastPlayer = id
	self:_saveState()

	for slot in pairs(lists) do
		if not listed[slot] then
			lists[slot] = nil
		end
	end

	self:_fetchSlots(player, server, changed, all)
end


-- without the server's stamps (older plugin): all presets once
function _preload(self, player)
	local server = player and player:getSlimServer()
	if not server then
		return
	end

	local slots = {}
	for slot = 1, 10 do
		if player:isPresetDefined(slot % 10) then
			slots[#slots + 1] = slot
		end
	end

	self:_fetchSlots(player, server, slots, slots)
end


-- fetch some lists one after another, then load the covers of all
function _fetchSlots(self, player, server, slots, all)
	if self.fetching then
		return
	end

	self.fetching = true
	local i = 0
	local nextSlot

	nextSlot = function()
		i = i + 1
		local slot = slots[i]
		if not slot then
			self.fetching = false
			local again = self.resync
			self.resync = nil
			if again then
				return self:_sync(again[1], again[2], again[3])
			end
			self:_downloadAll(player, server)
			return
		end

		local done = false
		local function goOn()
			if not done then
				done = true
				Timer(PRELOAD_GAP_MS, nextSlot, true):start()
			end
		end

		-- the server may not answer: go on anyway
		Timer(ANSWER_TIMEOUT_MS * 2, goOn, true):start()

		local kept = self:_kept(player, slot)
		self:_ask(player, server, slot, kept and kept.stamp, function(data, err)
			if data then
				self:_keep(player, server, slot, data)
			end
			goOn()
		end)
	end

	nextSlot()
end


-- ---------------------------------------------------------------------------
-- Sizes of the covers, as this skin shows them

local function _number(value)
	return tonumber(value)
end

-- large: the whole cover as big as the screen allows (on the Radio's
-- 320 x 240 screen: 240 x 240, the full height); small: the cover pop-up's
function _sizes()
	local small = _number(jiveMain:getSkinParam("POPUP_THUMB_SIZE")) or 120
	local ok, w, h = pcall(Framework.getScreenSize, Framework)
	local large = ok and _number(w) and _number(h) and ((w < h) and w or h) or nil
	return large or 240, small
end

function _sizeFor(style)
	local large, small = _sizes()
	return (style == "large") and large or small
end


-- ---------------------------------------------------------------------------
-- Asking the server, keeping the answers

local function _isList(data)
	return data and tonumber(data.list) == 1
end

-- presetlist check: cb(data) with the server's answer, cb(nil, err) on errors
function _ask(self, player, server, slot, stamp, cb)
	local large, small = _sizes()
	local request = { "presetlist", "check", "slot:" .. slot, "large_size:" .. large, "small_size:" .. small }
	if stamp then
		request[#request + 1] = "stamp:" .. stamp
	end

	server:userRequest(
		function(chunk, err)
			if err or not chunk or not chunk.data then
				cb(nil, err or "no answer")
			else
				cb(chunk.data)
			end
		end,
		player:getId(),
		request
	)
end

function _kept(self, player, slot)
	local lists = self.lists[player:getId()]
	return lists and lists[slot]
end

-- keep (or forget) a new answer; returns the kept copy
function _keep(self, player, server, slot, data)
	local id = player:getId()
	self.lists[id] = self.lists[id] or {}

	if data.same then
		return self.lists[id][slot]
	end

	if _isList(data) and not data.pending and data.stamp then
		local kept = { stamp = data.stamp, data = data }
		self.lists[id][slot] = kept
		self.lastPlayer = id
		self:_saveState()
		if not self.fetching then
			self:_downloadAll(player, server)
		end

		-- the list is on the screen: show the new one
		local open = self.openView
		if open and open.view and open.player == player and open.slot == slot
			and data.view == "covers" and data.item_loop and #data.item_loop > 0 then
			pcall(open.view.update, data.item_loop)
		end

		return kept
	end

	if self.lists[id][slot] then
		self.lists[id][slot] = nil
		self:_saveState()
	end
	return nil
end

-- ---------------------------------------------------------------------------
-- The covers, kept by this applet

-- the path SqueezePlay asks for a cover at a size (the server prepared it)
function _coverUrl(art, size)
	if not art then
		return nil
	end
	if string.match(art, "^[%x%-]+$") then
		return "/music/" .. art .. "/cover_" .. size .. "x" .. size .. "_m"
	end
	if string.find(art, "^%a+://") then
		return nil
	end
	local url = (string.gsub(art, "(.+)(%.%a+)", "%1_" .. size .. "x" .. size .. "_m%2"))
	if not string.find(url, "^/") then
		url = "/" .. url
	end
	return url
end

-- all cover urls of the kept lists (the player's own first, first covers
-- first), and the set of them
function _allCoverUrls(self, player)
	local urls, seen = {}, {}

	local ids = {}
	local first = player and player:getId()
	if first and self.lists[first] then
		ids[1] = first
	end
	for id in pairs(self.lists) do
		if id ~= first then
			ids[#ids + 1] = id
		end
	end

	for _, id in ipairs(ids) do
		local lists, slots, longest = self.lists[id], {}, 0
		for slot, kept in pairs(lists) do
			local data = kept.data
			if data and data.view == "covers" and data.item_loop then
				slots[#slots + 1] = slot
				if #data.item_loop > longest then
					longest = #data.item_loop
				end
			end
		end
		table.sort(slots)

		for pos = 1, longest do
			for _, slot in ipairs(slots) do
				local data = lists[slot].data
				local item = data.item_loop[pos]
				local url  = item and _coverUrl(item.coverid or item.icon, _sizeFor(data.cover_style or "titled"))
				if url and not seen[url] then
					seen[url] = true
					urls[#urls + 1] = url
				end
			end
		end
	end

	return urls, seen
end

-- the folder on the flash
function _dir(self)
	if self.dirPath == nil then
		local ok, user = pcall(System.getUserDir)
		self.dirPath = (ok and user) and (user .. "/presetlist") or false
		if self.dirPath then
			pcall(lfs.mkdir, self.dirPath)
			pcall(lfs.mkdir, self.dirPath .. "/covers")
		end
	end
	return self.dirPath or nil
end

-- the file name of a cover url (without extension): two 32-bit hashes.
-- "<name>.bmp" is the cover ready to show (unpacked, at its size),
-- "<name>.img" the compressed one as downloaded (only if no room for .bmp)
-- Four 16-bit hashes: all numbers stay small (below 2^22), because the
-- Radio's Lua cannot format larger ones as hex (they come out as 0, so all
-- covers had the same name).
local HASH_MUL = { 31, 37, 41, 43 }
local HASH_MOD = { 65521, 65519, 65497, 65479 }

function _hash(url)
	local h = { 7, 11, 13, 17 }
	for i = 1, #url do
		local c = string.byte(url, i)
		for k = 1, 4 do
			h[k] = (h[k] * HASH_MUL[k] + c + k) % HASH_MOD[k]
		end
	end
	return string.format("%04x%04x%04x%04x", h[1], h[2], h[3], h[4])
end

function _coverName(url)
	return _hash(url) .. ".img"
end

function _coverPath(self, url, ext)
	local dir = self:_dir()
	return dir and (dir .. "/covers/" .. _hash(url) .. (ext or ".img"))
end

-- the size a cover url asks for (cover_240x240_m)
local function _urlSize(url)
	return tonumber(string.match(url, "_(%d+)x%d+_%w*[^/]*$"))
end

function _isReady(self, url)
	return self.covers.index[_hash(url) .. ".bmp"] ~= nil
end

function _hasCover(self, url)
	local h = _hash(url)
	local index = self.covers.index
	return index[h .. ".bmp"] ~= nil or index[h .. ".img"] ~= nil or self.covers.mem[url] ~= nil
end

local function _readFile(path)
	local f = path and io.open(path, "rb")
	if not f then
		return nil
	end
	local data = f:read("*a")
	f:close()
	return data
end

-- the stored cover: data, and whether it is ready (unpacked) or compressed
function _readCover(self, url)
	local store = self.covers
	local h = _hash(url)

	if store.index[h .. ".bmp"] then
		local data = _readFile(self:_coverPath(url, ".bmp"))
		if data then
			return data, true
		end
		store.index[h .. ".bmp"] = nil
	end
	if store.mem[url] then
		return store.mem[url], false
	end
	if store.index[h .. ".img"] then
		local data = _readFile(self:_coverPath(url, ".img"))
		if data then
			return data, false
		end
		store.index[h .. ".img"] = nil
	end
	return nil
end

-- unpack a compressed cover once, at its size, and store it on the flash
-- ready to show; true if done
function _prepareCover(self, url, data)
	local store = self.covers
	local path  = self:_coverPath(url, ".bmp")
	if not path or self.diskFull or self.readyFull then
		return false
	end

	local ok, image = pcall(Surface.loadImageData, Surface, data, #data)
	if not ok or not image then
		return false
	end
	local w, h = image:getSize()
	if w == 0 or h == 0 then
		return false
	end
	local size = _urlSize(url)
	if size and w ~= size and h ~= size then
		image = image:rotozoom(0, size / w, 1)
	end
	if not image.saveBMP then
		self.readyFull = true    -- this Radio cannot store them unpacked
		return false
	end

	local saved = pcall(image.saveBMP, image, path .. ".part")
	local bytes = saved and lfs.attributes(path .. ".part", "size") or 0

	if bytes > 0 and store.bytes + bytes <= DISK_MAX_BYTES and os.rename(path .. ".part", path) then
		local name = _hash(url)
		store.index[name .. ".bmp"] = bytes
		store.bytes = store.bytes + bytes
		-- the compressed one is not needed any more
		if store.index[name .. ".img"] then
			self:_dropCover(name .. ".img")
		end
		if store.mem[url] then
			store.memBytes = store.memBytes - #store.mem[url]
			store.mem[url] = nil
		end
		return true
	end

	pcall(os.remove, path .. ".part")
	if not saved then
		self.readyFull = true
		log:warn("cannot store covers ready to show: keeping them compressed")
	elseif bytes == 0 then
		self.diskFull = true
		log:warn("cannot write covers to the flash any more")
	else
		self.readyFull = true
		log:warn("flash store full (", store.bytes, " bytes): further covers kept compressed")
	end
	return false
end

-- keep a downloaded cover: ready to show on the flash; if there is no room
-- for that, compressed on the flash, or else in memory
function _storeCover(self, url, data)
	if self:_prepareCover(url, data) then
		return true
	end

	local store = self.covers
	local name  = _coverName(url)
	local path  = self:_coverPath(url)

	if path and not self.diskFull and store.bytes + #data <= DISK_MAX_BYTES then
		local f = io.open(path .. ".part", "wb")
		local ok = f and f:write(data)
		if f then f:close() end
		if ok and os.rename(path .. ".part", path) then
			store.index[name] = #data
			store.bytes = store.bytes + #data
			return true
		end
		pcall(os.remove, path .. ".part")
		self.diskFull = true
		log:warn("cannot write covers to the flash any more: keeping them in memory")
	end

	if store.memBytes + #data <= MEM_MAX_BYTES then
		store.mem[url] = data
		store.memBytes = store.memBytes + #data
		return true
	end

	self.storeFull = true
	return false
end

-- remove a cover no list shows any more
function _dropCover(self, name)
	local store = self.covers
	local dir = self:_dir()
	if dir then
		pcall(os.remove, dir .. "/covers/" .. name)
	end
	store.bytes = store.bytes - (store.index[name] or 0)
	store.index[name] = nil
end

-- the applet's own connection to the server, apart from the Radio's
-- artwork connections (so Now Playing and these never wait for each other)
function _pool(self, server)
	local ok, ip, port = pcall(server.getIpPort, server)
	if not ok or not ip then
		return server.artworkPool
	end
	local key = ip .. ":" .. tostring(port)
	local pool = self.covers.pools[key]
	if not pool then
		local made
		made, pool = pcall(HttpPool, jnt, "presetlist", ip, port, 1, 1, Task.PRIORITY_LOW)
		pool = made and pool or server.artworkPool
		self.covers.pools[key] = pool
	end
	return pool
end

-- download one cover into the store; cb(ok) when done
function _download(self, server, url, cb)
	local store = self.covers

	if self:_hasCover(url) then
		if cb then cb(true) end
		return
	end

	if store.loading[url] then
		if cb then table.insert(store.loading[url], cb) end
		return
	end

	store.loading[url] = { cb }

	local finished = false
	local function finish(ok)
		if finished then return end
		finished = true
		store.failed[url] = (not ok) or nil
		local waiting = store.loading[url] or {}
		store.loading[url] = nil
		for _, fn in ipairs(waiting) do
			fn(ok)
		end
	end

	local pool = server and self:_pool(server)
	if not pool then
		return finish(false)
	end

	Timer(DOWNLOAD_TIMEOUT, function() finish(false) end, true):start()

	local req = RequestHttp(function(chunk, err)
		if finished then
			return
		end
		if chunk and #chunk > 0 then
			finish(self:_storeCover(url, chunk))
		elseif err then
			log:warn("cover ", url, ": ", err)
			finish(false)
		end
	end, "GET", url)

	pool:queue(req)
end

-- Download all covers of all lists that are not here yet, one after another;
-- remove the covers no list shows any more.
function _downloadAll(self, player, server)
	local store = self.covers
	local urls, used = self:_allCoverUrls(player)

	local usedNames = {}
	for url in pairs(used) do
		local h = _hash(url)
		usedNames[h .. ".img"] = true
		usedNames[h .. ".bmp"] = true
	end
	for name in pairs(store.index) do
		if not usedNames[name] then
			self:_dropCover(name)
		end
	end
	for url, data in pairs(store.mem) do
		if not used[url] then
			store.memBytes = store.memBytes - #data
			store.mem[url] = nil
		end
	end

	self.storeFull   = false
	self.readyFull   = false
	self.downloadRun = (self.downloadRun or 0) + 1
	local run = self.downloadRun
	local i = 0
	local downloaded = 0
	local nextCover

	nextCover = function()
		if run ~= self.downloadRun then
			return    -- a newer run took over
		end
		while true do
			i = i + 1
			local url = urls[i]
			if not url then
				log:info("all covers on the Radio: ", store.bytes, " bytes on the flash, ", store.memBytes, " in memory")
				return self:_report(player, server)
			end

			if not self:_isReady(url) then
				if self:_hasCover(url) then
					-- here, but compressed: make it ready (unless there is no room)
					if not (self.diskFull or self.readyFull) then
						local data = self:_readCover(url)
						if data then
							self:_prepareCover(url, data)
						end
						return Timer(CONVERT_TICK_MS, nextCover, true):start()
					end
				else
					if self.storeFull then
						log:warn("no room for more covers, ", #urls - i + 1, " not kept")
						return self:_report(player, server)
					end
					downloaded = downloaded + 1
					if downloaded % REPORT_EVERY == 0 then
						self:_report(player, server)
					end
					return self:_download(server, url, function() nextCover() end)
				end
			end
		end
	end

	nextCover()
end

-- Tell the server what this Radio has stored for a player's presets, for
-- the settings page. Sent without a player, so that nothing else reacts.
function _report(self, player, server)
	if not player or not server then
		return
	end

	local id    = player:getId()
	local lists = self.lists[id]
	if not id or not lists then
		return
	end

	local request = { "presetlist", "status", "player:" .. id, "version:" .. VERSION,
		"bytes:" .. math.floor(self.covers.bytes + self.covers.memBytes) }

	local slots = {}
	for slot in pairs(lists) do
		slots[#slots + 1] = slot
	end
	table.sort(slots)

	for _, slot in ipairs(slots) do
		local kept = lists[slot]
		local data = kept.data or {}
		local stored, total, failed = 0, 0, 0
		if data.view == "covers" and data.item_loop then
			local size = _sizeFor(data.cover_style or "titled")
			local seen = {}
			for _, item in ipairs(data.item_loop) do
				local url = _coverUrl(item.coverid or item.icon, size)
				if url and not seen[url] then
					seen[url] = true
					total = total + 1
					if self:_hasCover(url) then
						stored = stored + 1
					elseif self.covers.failed[url] then
						failed = failed + 1
					end
				end
			end
		end
		request[#request + 1] = "s" .. slot .. ":" .. stored .. "," .. total .. "," .. failed .. "," .. tostring(kept.stamp or "")
	end

	-- the same as last time: nothing to tell
	local text = table.concat(request, " ")
	if text == self.reported then
		return
	end
	self.reported = text

	pcall(server.userRequest, server, nil, nil, request)
end

-- a kept cover as an image at its size (nil if not here): read from the
-- flash, ready as it is; only covers without room on the flash are unpacked
function _unpacked(self, url, size)
	local store = self.covers

	for i, entry in ipairs(store.unpacked) do
		if entry.url == url then
			table.remove(store.unpacked, i)
			store.unpacked[#store.unpacked + 1] = entry
			return entry.image
		end
	end

	local data, ready = self:_readCover(url)
	if not data then
		return nil
	end

	local ok, image = pcall(Surface.loadImageData, Surface, data, #data)
	if not ok or not image then
		return nil
	end

	local w, h = image:getSize()
	if w == 0 or h == 0 then
		return nil
	end

	if not ready and w ~= size and h ~= size then
		image = image:rotozoom(0, size / w, 1)
		w, h = image:getSize()
	end

	local bytes = w * h * 4
	store.unpacked[#store.unpacked + 1] = { url = url, image = image, bytes = bytes }
	store.ramBytes = (store.ramBytes or 0) + bytes
	while store.ramBytes > RAM_MAX_BYTES and #store.unpacked > 1 do
		local old = table.remove(store.unpacked, 1)
		store.ramBytes = store.ramBytes - (old.bytes or 0)
	end

	return image
end

-- whether there is room in memory for one more cover
function _roomInMemory(self)
	return (self.covers.ramBytes or 0) + 240 * 240 * 4 <= RAM_MAX_BYTES
end

-- ---------------------------------------------------------------------------
-- The lists on the flash

function _loadState(self)
	local dir = self:_dir()
	if not dir then
		return
	end

	-- the covers there
	local ok = pcall(function()
		for name in lfs.dir(dir .. "/covers") do
			if string.match(name, "%.part$") then
				os.remove(dir .. "/covers/" .. name)
			elseif string.match(name, "^%x+%.img$") or string.match(name, "^%x+%.bmp$") then
				local size = lfs.attributes(dir .. "/covers/" .. name, "size") or 0
				self.covers.index[name] = size
				self.covers.bytes = self.covers.bytes + size
			end
		end
	end)
	if not ok then
		log:warn("cannot read the covers folder ", dir)
	end

	-- the lists
	local saved = io.open(dir .. "/lists.lua", "rb")
	if saved then
		self.savedText = saved:read("*a")
		saved:close()
	end

	local f = loadfile(dir .. "/lists.lua")
	if f then
		local env = {}
		setfenv(f, env)
		local done = pcall(f)
		local state = done and env.state
		if type(state) == "table" then
			self.lists      = type(state.lists) == "table" and state.lists or {}
			self.listed     = type(state.listed) == "table" and state.listed or {}
			self.lastPlayer = state.lastPlayer
		end
	end
end

function _saveState(self)
	if self.saveTimer then
		self.saveTimer:stop()
	end
	self.saveTimer = Timer(SAVE_DELAY_MS, function()
		local dir = self:_dir()
		if not dir then
			return
		end
		local ok, err = pcall(function()
			local text = dumper.dump({
				lists      = self.lists,
				listed     = self.listed,
				lastPlayer = self.lastPlayer,
			}, "state", true)
			-- only when something changed: spare the flash
			if text ~= self.savedText then
				System:atomicWrite(dir .. "/lists.lua", text)
				self.savedText = text
			end
		end)
		if not ok then
			log:warn("cannot store the lists: ", tostring(err))
		end
	end, true)
	self.saveTimer:start()
end

function _isUnpacked(self, url)
	for _, entry in ipairs(self.covers.unpacked) do
		if entry.url == url then
			return true
		end
	end
	return false
end


-- ---------------------------------------------------------------------------
-- Preset keys

-- Holding a preset button saves what plays on it. A preset that shows a
-- list is set on the server's settings page only: say so, keep the list.
function _holdAction(self, event)
	local number = tonumber(string.sub(event:getAction(), -1))
	if not number then
		return EVENT_UNUSED
	end

	local slot   = (number == 0) and 10 or number
	local player = appletManager:callService("getCurrentPlayer")
	local id     = player and player:getId() or self.lastPlayer
	local isList = id and ((self.listed[id] or {})[slot] or (self.lists[id] or {})[slot])

	if not isList then
		return EVENT_UNUSED
	end

	local popup = Window("toast_popup_text")
	popup:addWidget(Label("text", "Preset " .. slot .. " shows a list.\nIt is set in the server's Preset Lists settings."))
	if popup.showBriefly then
		popup:showBriefly(3000, nil, Window.transitionPushPopupUp, Window.transitionPopDown)
	else
		popup:show()
	end
	Framework:playSound("BUMP")

	return EVENT_CONSUME
end


function _presetAction(self, event)
	local number = tonumber(string.sub(event:getAction(), -1))
	if not number then
		return EVENT_UNUSED
	end

	local slot   = (number == 0) and 10 or number
	local player = appletManager:callService("getCurrentPlayer")
	local server = player and player:getSlimServer()
	local id     = player and player:getId() or self.lastPlayer
	local kept   = id and self.lists[id] and self.lists[id][slot]

	-- a list we have: open it at once from the Radio's own store, whatever
	-- plays, whatever menu is open, with or without the server
	if kept then
		local view = self:_show(player, server, slot, kept.data)
		self.openView = { player = player, slot = slot, view = view }

		-- the server tells us about changes; without that (older plugin, or
		-- not connected yet), ask quietly whether it changed
		if server and not (self.pushing and self.followed == player) then
			self:_ask(player, server, slot, kept.stamp, function(data, err)
				if not data or data.same then
					return
				end
				self:_keep(player, server, slot, data)
				if not _isList(data) then
					if view then
						view.close()
					end
					_playAsUsual(player, number)
				end
			end)
		end

		return EVENT_CONSUME
	end

	-- not ours to handle: let the Radio play it (or bump if empty)
	if not player or not server or not player:isPresetDefined(number) then
		return EVENT_UNUSED
	end

	-- the server told us which presets are lists: leave all others to the
	-- Radio itself, untouched
	local listed = self.listed[player:getId()]
	if listed and not listed[slot] then
		return EVENT_UNUSED
	end

	-- otherwise ask first (and play the preset if the server does not answer)
	local answered = false

	local fallback = Timer(ANSWER_TIMEOUT_MS, function()
		if not answered then
			answered = true
			log:warn("no answer from the server for preset ", slot, ", playing it")
			_playAsUsual(player, number)
		end
	end, true)
	fallback:start()

	self:_ask(player, server, slot, nil, function(data, err)
		if answered then
			if data then
				self:_keep(player, server, slot, data)
			end
			return
		end
		answered = true
		fallback:stop()

		if data and _isList(data) and data.cmd then
			self:_keep(player, server, slot, data)
			self.openView = { player = player, slot = slot, view = self:_show(player, server, slot, data) }
		else
			if err then
				log:warn("presetlist check failed: ", err)
			end
			_playAsUsual(player, number)
		end
	end)

	return EVENT_CONSUME
end


-- show a list answer: the cover view (returns it), or the plain list
function _show(self, player, server, slot, data)
	local title = data.title or ("Preset " .. slot)

	-- only one cover view at a time
	local open = self.openView
	if open and open.view then
		pcall(open.view.close)
		self.openView = nil
	end

	if data.view == "covers" and data.item_loop and #data.item_loop > 0 then
		local ok, view = pcall(_openCovers, self, player, server, title, data.item_loop,
			data.cover_style or "titled", data.press or "open")
		if ok then
			return view
		end
		log:warn("cover view failed, showing the list: ", tostring(view))
	end

	_openList(data.cmd, title)
	return nil
end


function _openList(cmd, title, params)
	params = params or {}
	params.menu = cmd

	appletManager:callService("browserActionRequest", nil,
		{
			text    = title,
			window  = { text = title },
			actions = {
				go = {
					cmd    = { cmd, "items" },
					params = params,
				},
			},
		},
		-- with a callback, the browser pushes and shows the new window
		function(step) end
	)
end


-- ---------------------------------------------------------------------------
-- Cover view

-- One album (or file) per screen with a big cover. Knob: flip through.
-- PLAY: play it. Press: play it too (press = "play"), or open an album's
-- tracks (press = "open").
-- style "large": the cover only, full height, in the layout of the Now
-- Playing screen; style "titled": the layout of the cover pop-up, with title.
-- Returns { update = function(items), close = function() }.
function _openCovers(self, player, server, title, items, style, press)
	local window, cover, text, subtext
	local size = _sizeFor(style)

	if style == "large" then
		window = Window("nowplaying")
		window:setShowFrameworkWidgets(false)

		cover = Icon("artwork")
		window:addWidget(Group("npartwork", { artwork = cover }))

		-- shown while a cover is not here yet, and for entries without one
		text = Label("nptrack", "")
		window:addWidget(Group("nptitle", { nptrack = text }))
	else
		-- the style of the Radio's own cover pop-up, as a normal window
		window = Window("toast_popup_mixed")
		window:setTransparent(true)
		window:setShowFrameworkWidgets(false)

		text    = Label("text", "")
		cover   = Icon("icon_art")
		subtext = Label("subtext", "")

		window:addWidget(text)
		window:addWidget(cover)
		window:addWidget(subtext)
	end

	local index  = 1
	local dir    = 1
	local timers = {}
	local view   = {}

	local function urlOf(item)
		return item and _coverUrl(item.coverid or item.icon, size)
	end

	local function stopTimers()
		for name, timer in pairs(timers) do
			timer:stop()
			timers[name] = nil
		end
	end

	local function start(name, ms, fn)
		if timers[name] then
			timers[name]:stop()
		end
		local timer = Timer(ms, fn, true)
		timers[name] = timer
		timer:start()
	end

	local function setText(item, hasCover)
		if subtext then
			text:setValue(item.name or "")
			subtext:setValue(index .. " / " .. #items)
		else
			text:setValue(hasCover and "" or (item.name or ""))
		end
	end

	-- load all covers of this list from the flash into memory, the ones
	-- next to the shown one first (in the direction of turning), one per tick
	local function preloadAll()
		local order = {}
		for d = 1, #items do
			for _, j in ipairs({ index + d * dir, index - d * dir }) do
				if items[j] then
					order[#order + 1] = j
				end
			end
		end

		local k = 0
		local function step()
			while true do
				k = k + 1
				local j = order[k]
				if not j then
					return
				end
				local url = urlOf(items[j])
				if url and not self:_isUnpacked(url) and self:_hasCover(url) then
					-- far covers do not push out the near ones
					if not self:_roomInMemory() and k > 8 then
						return
					end
					self:_unpacked(url, size)
					return start("preload", LOAD_TICK_MS, step)
				end
			end
		end
		start("preload", LOAD_TICK_MS, step)
	end
	local prepareAhead = preloadAll

	-- put the cover on the screen: from the Radio's store (or fetch it now)
	local function load(item)
		local url = urlOf(item)
		if not url then
			cover:setValue(nil)
			setText(item, false)
			return prepareAhead()
		end

		local image = self:_unpacked(url, size)
		if image then
			cover:setValue(image)
			setText(item, true)
			return prepareAhead()
		end

		-- not on the Radio yet (only before the first download): fetch it
		cover:setValue(nil)
		setText(item, false)
		local srv = server or _currentServer()
		if srv then
			self:_download(srv, url, function(ok)
				if ok and items[index] == item then
					load(item)
				end
			end)
		end
		prepareAhead()
	end

	-- the cover at once
	local function show(now)
		stopTimers()
		load(items[index])
	end

	local function play(item)
		local p = player or appletManager:callService("getCurrentPlayer")
		local srv = p and p:getSlimServer()
		if not p or not srv then
			Framework:playSound("BUMP")
			return
		end
		srv:userRequest(nil, p:getId(), { "playlist", "play", item.url })
		appletManager:callService("goNowPlaying", Window.transitionPushLeft)
	end

	local function open(item)
		if item.open_cmd and item.open_key and item.open_value then
			_openList(item.open_cmd, item.name, { [item.open_key] = item.open_value })
		elseif item.type == "folder" then
			_openList("presetlistfolder", item.name, { folder = item.url })
		else
			play(item)
		end
	end

	window:addListener(EVENT_SCROLL,
		function(event)
			local scroll = event:getScroll()
			local new = index + scroll
			if new < 1 then new = 1 end
			if new > #items then new = #items end

			if new == index then
				Framework:playSound("BUMP")
			else
				dir   = (scroll < 0) and -1 or 1
				index = new
				show(false)
			end
			return EVENT_CONSUME
		end
	)

	window:addActionListener("go", window,
		function()
			if press == "play" then
				play(items[index])
			else
				open(items[index])
			end
			return EVENT_CONSUME
		end
	)

	window:addActionListener("play", window,
		function()
			play(items[index])
			return EVENT_CONSUME
		end
	)

	window:addActionListener("back", window,
		function()
			view.close()
			return EVENT_CONSUME
		end
	)

	-- a newer list from the server: stay on the same album if it is still there
	function view.update(newItems)
		local current = items[index] and items[index].url
		items = newItems
		index = 1
		for i, item in ipairs(items) do
			if item.url == current then
				index = i
				break
			end
		end
		show(true)
	end

	function view.close()
		stopTimers()
		window:hide()
	end

	show(true)
	window:show()

	return view
end


function _currentServer()
	local player = appletManager:callService("getCurrentPlayer")
	return player and player:getSlimServer()
end


-- what the SlimBrowser does for a preset key
function _playAsUsual(player, number)
	player:presetPress(number)
	appletManager:callService("goNowPlaying", Window.transitionPushLeft)
end
