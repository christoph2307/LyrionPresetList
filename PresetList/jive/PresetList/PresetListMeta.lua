--[[
Preset Lists for the Squeezebox Radio (and Touch / Controller / SqueezePlay).

Companion of the Lyrion Music Server plugin "Preset Lists". The applet is
loaded at start and watches the preset keys.
--]]

local oo            = require("loop.simple")
local AppletMeta    = require("jive.AppletMeta")
local appletManager = appletManager

module(...)
oo.class(_M, AppletMeta)


function jiveVersion(self)
	return 1, 1
end


function registerApplet(self)
	-- load now, so the preset keys are watched from the start
	appletManager:loadApplet("PresetList")
end
