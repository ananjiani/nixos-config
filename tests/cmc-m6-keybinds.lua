-- Runs the macro-parsing part of the patched keybinds.lua, not a copy of it.
local path = assert(arg[1], "keybinds.lua path required")
local source = assert(io.open(path)):read("*a")
local from = assert(source:find("local macroSecondaryCache = {}", 1, true))
local mid = assert(source:find("local macroCommandSet = nil", 1, true))
local to = assert(source:find("-- Claims spellID and its base/override IDs", 1, true))
local cache = source:sub(from, assert(source:find("local EMPTY_ACTIONS = {}", from, true)) - 1)
local spells = { Intercept = 1, Charge = 2, ["Sunder Armor"] = 3, Disarm = 4, Hamstring = 5, Taunt = 6 }
local inCombat, attributes = false, {}
local macros = {
	s01 = "#mute\n/cast [stance:3] Intercept; [nocombat] Charge\n"
		.. "/cast [in:dungeon/raid] Sunder Armor; [stance:2] !Disarm; Hamstring\n/startattack",
}
SLASH_CAST1, SLASH_USE1 = "/cast", "/use"
C_Spell = { GetSpellInfo = function(name) return spells[name] and { spellID = spells[name] } end }
C_Item = { GetItemInfoInstant = function() end }
function InCombatLockdown() return inCombat end
function GetMacroInfo(name)
	return name, 0, name == "Plain" and "/cast Taunt" or "#showtooltip\n#m6\n/click M6Prime s01"
end
local function useM6()
	M6 = { GetKeyByMacroName = function(_, name) return name:match("^_M6%+(s%x%x)$") end }
	M6Prime = {
		SetAttribute = function(_, k, v) attributes[k] = v end,
		GetAttribute = function(_, k) return attributes[k] end,
	}
end
function SecureHandlerExecute(frame, body)
	assert(not inCombat, "not allowed in combat")
	setfenv(assert(loadstring("local self = ... " .. body)), { macros = macros })(frame)
end
local function load()
	return assert(loadstring(cache .. "local EMPTY_ACTIONS = {}\n" .. source:sub(mid, to - 1) .. "\nreturn GetMacroSecondaryActions"))()
end
local function check(get, name, expected)
	local ids = {}
	for _, action in ipairs(get(name)) do ids[#ids + 1] = action.spellID end
	assert(table.concat(ids, ",") == expected, name .. ": got " .. table.concat(ids, ","))
end

local get = load()
check(get, "Plain", "6")
check(get, "_M6+s01", "") -- M6 not loaded
useM6()
inCombat = true
check(get, "_M6+s01", "") -- never read yet, so fall back to the placeholder
inCombat = false
check(get, "_M6+s01", "1,2,3,4,5")
inCombat = true
check(get, "_M6+s01", "1,2,3,4,5") -- remembered
inCombat, macros.s01 = false, "/cast Taunt"
check(get, "_M6+s01", "6") -- edited
check(get, "Plain", "6")
print("CMC M6 keybind tests passed")
