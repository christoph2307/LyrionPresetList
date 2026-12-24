local setmetatable = setmetatable
module(...)
setmetatable(_M, { __call = function(_, style, widgets) return { style = style, widgets = widgets } end })
