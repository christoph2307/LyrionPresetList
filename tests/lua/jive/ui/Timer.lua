local ipairs, setmetatable = ipairs, setmetatable
module(...)
timers = {}
setmetatable(_M, { __call = function(_, ms, fn, once) local t = { fn = fn, ms = ms, once = once, stopped = true } function t:start() self.stopped = false timers[#timers+1] = self end function t:stop() self.stopped = true end return t end })
-- run the started timers once each; repeating ones stay
function run(filter)
	local list = timers timers = {}
	for _, t in ipairs(list) do
		if not t.stopped and (not filter or filter(t)) then
			if t.once then t.stopped = true else timers[#timers+1] = t end
			t.fn()
		elseif not t.stopped then timers[#timers+1] = t end
	end
end
