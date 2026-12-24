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

Covers: the applet downloads every cover of every list once, at the size it
is shown (prepared by the server), and keeps them all itself, compressed
(about 20 kB each). They are not in the Radio's shared artwork cache, so
nothing else on the Radio pushes them out: flipping through a list never
loads a cover again. Only the covers on and next to the screen are unpacked.

If the preset shows no list, or the server does not answer, the preset plays
as before.
--]]

local ipairs, pairs, pcall, tonumber, tostring, type = ipairs, pairs, pcall, tonumber, tostring, type
local string        = require("string")
local table         = require("table")

local oo            = require("loop.simple")
local Applet        = require("jive.Applet")
local Framework     = require("jive.ui.Framework")
local Group         = require("jive.ui.Group")
local Icon          = require("jive.ui.Icon")
local Label         = require("jive.ui.Label")
local Surface       = require("jive.ui.Surface")
local Timer         = require("jive.ui.Timer")
local RequestHttp   = require("jive.net.RequestHttp")
local Window        = require("jive.ui.Window")

local appletManager = appletManager
local jiveMain      = jiveMain
local jnt           = jnt

module(..., Framework.constants)
oo.class(_M, Applet)


local ANSWER_TIMEOUT_MS = 3000       -- wait this long for the server, then play the preset
local START_DELAY_MS    = 15000      -- follow the player's lists this long after start
local FOLLOW_DELAY_MS   = 3000       -- and after another player is chosen
local PRELOAD_GAP_MS    = 500        -- between two lists while fetching
local CHANNEL           = "/slim/presetlistchanges/"
local SETTLE_MS         = 150        -- unpack a cover once the knob rested this long
local NEAR_MS           = 300        -- then unpack the ones next to it
local UNPACKED_KEEP     = 12         -- covers kept unpacked (about 230 kB each)
local STORE_MAX_BYTES   = 8 * 1024 * 1024   -- compressed covers kept (about 400 at 240 x 240)
local DOWNLOAD_TIMEOUT  = 30000      -- give up on one cover after this long


function init(self)
	self.listeners = {}
	self.lists     = {}    -- player id => slot => { stamp = ..., data = answer }
	self.covers    = {     -- the covers of all lists, kept by this applet
		data     = {},     -- url => compressed image
		bytes    = 0,
		unpacked = {},     -- { url, image }, most recent last
		loading  = {},     -- url => { callbacks }
	}

	-- priority -1: called before the SlimBrowser's own preset handling
	for n = 0, 9 do
		self.listeners[#self.listeners + 1] =
			Framework:addActionListener("play_preset_" .. n, self, _presetAction, -1)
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

	self.listed = self.listed or {}
	self.listed[id] = listed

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

	self.lists[id][slot] = nil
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

-- all cover urls of the kept lists of a player, first covers first
function _allCoverUrls(self, player)
	local lists = self.lists[player:getId()] or {}
	local urls, seen, longest = {}, {}, 0
	local slots = {}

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

	return urls, seen
end

-- download one cover into the store; cb(ok) when done
function _download(self, server, url, cb)
	local store = self.covers

	if store.data[url] then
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
		local waiting = store.loading[url] or {}
		store.loading[url] = nil
		for _, fn in ipairs(waiting) do
			fn(ok)
		end
	end

	if not server.artworkPool then
		return finish(false)
	end

	Timer(DOWNLOAD_TIMEOUT, function() finish(false) end, true):start()

	local req = RequestHttp(function(chunk, err)
		if finished then
			return
		end
		if chunk and #chunk > 0 then
			store.data[url] = chunk
			store.bytes = store.bytes + #chunk
			finish(true)
		elseif err then
			log:warn("cover ", url, ": ", err)
			finish(false)
		end
	end, "GET", url)

	server.artworkPool:queue(req)
end

-- Download all covers of all lists that are not here yet, one after another;
-- forget the covers no list shows any more.
function _downloadAll(self, player, server)
	local store = self.covers
	local urls, used = self:_allCoverUrls(player)

	for url, data in pairs(store.data) do
		if not used[url] then
			store.bytes = store.bytes - #data
			store.data[url] = nil
		end
	end

	self.downloadRun = (self.downloadRun or 0) + 1
	local run = self.downloadRun
	local i = 0
	local nextCover

	nextCover = function()
		if run ~= self.downloadRun then
			return    -- a newer run took over
		end
		repeat
			i = i + 1
		until not urls[i] or not store.data[urls[i]]

		local url = urls[i]
		if not url then
			log:info("all covers here: ", store.bytes, " bytes")
			return
		end
		if store.bytes > STORE_MAX_BYTES then
			log:warn("cover store full (", store.bytes, " bytes), ", #urls - i + 1, " covers not kept")
			return
		end

		self:_download(server, url, function() nextCover() end)
	end

	nextCover()
end

-- a kept cover, unpacked at its size (nil if not here)
function _unpacked(self, url, size)
	local store = self.covers

	for i, entry in ipairs(store.unpacked) do
		if entry.url == url then
			table.remove(store.unpacked, i)
			store.unpacked[#store.unpacked + 1] = entry
			return entry.image
		end
	end

	local data = store.data[url]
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

	if w ~= size and h ~= size then
		local scaled = image:rotozoom(0, size / w, 1)
		image = scaled
	end

	store.unpacked[#store.unpacked + 1] = { url = url, image = image }
	if #store.unpacked > UNPACKED_KEEP then
		table.remove(store.unpacked, 1)
	end

	return image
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

function _presetAction(self, event)
	local number = tonumber(string.sub(event:getAction(), -1))
	local player = appletManager:callService("getCurrentPlayer")
	local server = player and player:getSlimServer()

	-- not ours to handle: let the SlimBrowser play it (or bump if empty)
	if not number or not server or not player:isPresetDefined(number) then
		return EVENT_UNUSED
	end

	local slot = (number == 0) and 10 or number
	local kept = self:_kept(player, slot)

	-- the server told us which presets are lists: leave all others to the
	-- Radio itself, untouched
	local pushed = self.pushing and self.followed == player
	if pushed and not (self.listed and self.listed[player:getId()] or {})[slot] then
		return EVENT_UNUSED
	end

	-- a list we have: open it at once. The server tells us about changes;
	-- without that (older plugin), ask whether it changed.
	if kept then
		local view = self:_show(player, server, slot, kept.data)
		self.openView = { player = player, slot = slot, view = view }

		if self.pushing and self.followed == player then
			return EVENT_CONSUME
		end

		self:_ask(player, server, slot, kept.stamp, function(data, err)
			if not data or data.same then
				return
			end

			local new = self:_keep(player, server, slot, data)

			if not _isList(data) then
				-- no longer a list: play it, as the server says
				if view then
					view.close()
				end
				_playAsUsual(player, number)
			end
		end)

		return EVENT_CONSUME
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

	-- unpack the covers next to this one, so flipping on is instant
	local function prepareNear()
		for _, j in ipairs({ index + dir, index - dir }) do
			local url = urlOf(items[j])
			if url then
				self:_unpacked(url, size)
			end
		end
	end

	-- put the cover on the screen (unpacking it, or fetching it first)
	local function load(item)
		local url = urlOf(item)
		if not url then
			cover:setValue(nil)
			return setText(item, false)
		end

		local image = self:_unpacked(url, size)
		if image then
			cover:setValue(image)
			setText(item, true)
			start("near", NEAR_MS, prepareNear)
			return
		end

		-- not here yet: fetch this one now
		cover:setValue(nil)
		setText(item, false)
		self:_download(server, url, function(ok)
			if ok and items[index] == item then
				load(item)
			end
		end)
	end

	-- the title at once; the cover at once if unpacked, else when the knob rests
	local function show(now)
		stopTimers()

		local item = items[index]
		local url  = urlOf(item)

		if now or not url or self:_isUnpacked(url) then
			return load(item)
		end

		cover:setValue(nil)
		setText(item, false)
		start("settle", SETTLE_MS, function() load(item) end)
	end

	local function play(item)
		server:userRequest(nil, player:getId(), { "playlist", "play", item.url })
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


-- what the SlimBrowser does for a preset key
function _playAsUsual(player, number)
	player:presetPress(number)
	appletManager:callService("goNowPlaying", Window.transitionPushLeft)
end
