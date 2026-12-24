local setmetatable, io, error = setmetatable, io, error
module(...)
decoded = 0
scaled = 0
saveable = true
local S = {} S.__index = S
function S:getSize() return self.w, self.h end
function S:rotozoom(a, z) scaled = scaled + 1 return setmetatable({ data = self.data, w = self.w * z, h = self.h * z, scaled = true }, S) end
function loadImageData(self, data, len) decoded = decoded + 1 return setmetatable({ data = data, w = 240, h = 240 }, S) end
function S:saveBMP(path) if not saveable then error("no saveBMP") end local f = io.open(path, "wb"); f:write(self.data); f:close() end
