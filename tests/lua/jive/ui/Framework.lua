module(..., package.seeall)
listeners = {}
function addActionListener(self, action, obj, fn, prio) listeners[action] = {obj, fn, prio} return action end
function constants(m) m.EVENT_UNUSED = 1 m.EVENT_CONSUME = 2 m.EVENT_SCROLL = 3 end
function playSound(self, s) sounds = (sounds or 0) + 1 end
function getScreenSize(self) return 320, 240 end
ticks = 0
function getTicks(self) return ticks end
