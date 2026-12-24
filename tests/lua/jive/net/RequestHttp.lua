local setmetatable = setmetatable
module(...)
setmetatable(_M, { __call = function(_, sink, method, url) return { sink = sink, method = method, url = url } end })
