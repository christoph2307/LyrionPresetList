local setmetatable = setmetatable
module(...)
local C = {} C.__index = C
function C:setValue(v) self.value = v end
function C:getImage() return self.value end
setmetatable(_M, { __call = function(_, style, v) return setmetatable({ style = style, value = v }, C) end })
