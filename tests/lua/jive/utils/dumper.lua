local pairs, type, tostring, string, table = pairs, type, tostring, string, table
module(...)
local function ser(v)
	if type(v) == "table" then
		local out = {}
		for k, x in pairs(v) do out[#out + 1] = "[" .. ser(k) .. "]=" .. ser(x) end
		return "{" .. table.concat(out, ",") .. "}"
	elseif type(v) == "string" then return string.format("%q", v)
	else return tostring(v) end
end
function dump(data, name, fast) return name .. " = " .. ser(data) end
