-- M6 leaves only a "/click M6Prime" placeholder in the game's macro list, so read
-- the real text from M6's secure button. That needs to be out of combat; keep a copy.
local m6MacroBodies = {}
local function GetMacroBody(macroName)
    local key = M6 and M6Prime and M6.GetKeyByMacroName and M6:GetKeyByMacroName(macroName)
    if key and not InCombatLockdown() then
        SecureHandlerExecute(M6Prime, ('self:SetAttribute("cmc-macro-body", macros[%q])'):format(key))
        m6MacroBodies[key] = M6Prime:GetAttribute("cmc-macro-body")
    end
    return key and m6MacroBodies[key] or select(3, GetMacroInfo(macroName))
end
