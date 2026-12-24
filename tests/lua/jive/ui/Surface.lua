local setmetatable = setmetatable
module(...)
decoded = 0
local S = {} S.__index = S
function S:getSize() return self.w, self.h end
function S:rotozoom(a, z) return setmetatable({ data = self.data, w = self.w * z, h = self.h * z, scaled = true }, S) end
function loadImageData(self, data, len) decoded = decoded + 1 return setmetatable({ data = data, w = 240, h = 240 }, S) end
