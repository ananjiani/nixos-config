-- M6 reuses OPie's macro engine when OPie is loaded, so registering here covers both.
local KR = OPie.ActionBook:compatible("Kindred", 1, 24)
if not KR then
	print("LastStance: this OPie version is not supported.")
	return
end

-- Register up front: an unknown condition is passed to the game, which rejects it.
KR:SetStateConditionalValue("laststance", false)

-- Runs as a secure snippet so it keeps tracking in combat.
local f = CreateFrame("Frame", nil, nil, "SecureHandlerStateTemplate")
f:SetFrameRef("kindred", KR:seclib())
f:SetAttribute("_onstate-stance", [[
	local new = tonumber(newstate)
	if not new or new == 0 or new == current then return end
	if current then
		self:GetFrameRef("kindred"):RunAttribute("UpdateStateConditional", "laststance", current, "*")
	end
	current = new
]])

local driver = ""
for i = 1, 10 do
	driver = driver .. ("[stance:%d] %d; "):format(i, i)
end
RegisterStateDriver(f, "stance", driver .. "0")
