local addon = assert(arg[1], "addon path required")
local last, frame, driver = nil, nil, nil
local kindred = { RunAttribute = function(_, attr, name, value, remove)
	assert(attr == "UpdateStateConditional" and name == "laststance" and remove == "*")
	last = value
end }
local KR = {
	SetStateConditionalValue = function(_, name, value) assert(name == "laststance"); last = value end,
	seclib = function() return kindred end,
}
OPie = { ActionBook = { compatible = function(_, lib) assert(lib == "Kindred"); return KR end } }
function CreateFrame()
	frame = { attrs = {}, refs = {} }
	function frame:SetFrameRef(k, v) self.refs[k] = v end
	function frame:GetFrameRef(k) return self.refs[k] end
	function frame:SetAttribute(k, v) self.attrs[k] = v end
	return frame
end
function RegisterStateDriver(f, state, values) assert(f == frame and state == "stance"); driver = values end
dofile(addon)

assert(driver:find("[stance:2] 2; ", 1, true) and driver:match("; 0$"))
local snippet = assert(loadstring("local self, stateid, newstate = ... " .. frame.attrs["_onstate-stance"]))
setfenv(snippet, { tonumber = tonumber }) -- the restricted environment keeps `current` between runs
local function enter(stance, expected)
	snippet(frame, "stance", stance)
	assert(last == expected, ("after stance %s: expected %s, got %s"):format(stance, tostring(expected), tostring(last)))
end
enter(1, false) -- nothing before the first stance
enter("3", 1)
enter(3, 1) -- a repeat is not a swap
enter(0, 1) -- neither is a gap with no stance
enter(3, 1)
enter(2, 3)
enter(3, 2)

OPie.ActionBook.compatible = function() end
frame, print = nil, function() end
dofile(addon)
assert(frame == nil, "must stop when OPie is incompatible")
