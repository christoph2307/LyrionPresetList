local setmetatable = setmetatable
module(...)
transitionPushLeft = "push"
created = {}
local W = {}
W.__index = W
function W:setTransparent() end
function W:setShowFrameworkWidgets() end
function W:addWidget(w) self.widgets[#self.widgets + 1] = w end
function W:addListener(mask, fn) self.listeners[mask] = fn end
function W:addActionListener(a, obj, fn) self.actions[a] = fn end
function W:show() self.shown = true end
function W:hide() self.shown = false end
setmetatable(_M, { __call = function(_, style) local w = setmetatable({ style = style, widgets = {}, listeners = {}, actions = {} }, W) created[#created + 1] = w return w end })
function W:showBriefly(ms) self.shown = true; self.brief = ms end
