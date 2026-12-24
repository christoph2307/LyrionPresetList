local io, os = io, os
module(...)
dir = nil
function getUserDir() return dir or os.getenv("PL_USERDIR") end
function atomicWrite(self, path, data) local f = io.open(path .. ".tmp", "w"); f:write(data); f:close(); os.rename(path .. ".tmp", path) end
