local setmetatable = setmetatable
module(...)
made = {}
setmetatable(_M, { __call = function(_, jnt, name, ip, port) local p = { ip = ip, port = port, q = {} } function p:queue(req) self.q[#self.q + 1] = req end made[#made + 1] = p return p end })
