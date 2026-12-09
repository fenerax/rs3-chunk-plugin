-- Saved settings and state in the client's PersistentDB. Typed, immediate writes: no proxy
-- objects and no key values in diagnostics. Every call is guarded, so a storage error reads as
-- the default (get) or as unreadable (read), never as a crash.
local M = {}
-- Every key the plugin stores, listed in diagnostics as set or not set (never the value).
M.keys = {
  "server", "personalKey", "keyOwner", "keySaving",
  "sendSkills", "sendQuests", "sendAchievements", "sendItems",
  "showPanel", "showPartner", "warnLocked", "warnRoll",
  "shadeChunks", "shadeColours", "shadeWidth", "shadeWalls", "shadeGrid",
  "shadeFillLocked", "shadeFillRollable", "shadeFillStrength", "shadeFillStyle", "shadePartner",
  "shadeRgbPartner", "shadeRgbLocked", "shadeRgbRollable", "shadeRgbFillLocked", "shadeRgbFillRollable",
  "beta", "collapsed", "panelX", "panelY", "panelW", "panelH", "panelLayout",
  "settingsWindow", "settingsX", "settingsY", "settingsW", "settingsH",
  "tasksWindow", "tasksView", "tasksX", "tasksY", "tasksW", "tasksH",
  "sequence", "itemJournal", "itemJournals",
}
function M.new(db)
  local self = {db = db, writeOK = true}
  -- kind is the PersistentDB type suffix: "Bool", "Int" or "String".
  function self:get(key, kind, default)
    local ok, value = pcall(function()
      if not self.db:CheckExists(key) then return nil end
      return self.db["Get" .. kind](self.db, key)
    end)
    if ok and value ~= nil then return value end
    return default
  end
  function self:set(key, kind, value)
    local ok, saved = pcall(function() return self.db["Set" .. kind](self.db, key, value) end)
    self.writeOK = ok and saved ~= false
    return self.writeOK
  end
  -- Like get, but tells an absent key (true, nil) from an unreadable one (false).
  function self:read(key, kind)
    local ok, value = pcall(function()
      if not self.db:CheckExists(key) then return nil end
      return self.db["Get" .. kind](self.db, key)
    end)
    return ok, value
  end
  -- Deletes one key; true only once it is confirmed gone.
  function self:delete(key)
    pcall(function() self.db:Delete(key) end)
    local ok, exists = pcall(function() return self.db:CheckExists(key) end)
    return ok and not exists
  end
  -- The owner goes only once the key is confirmed gone, so a failed delete can't leave an
  -- unbound key behind for the next character to pick up. Names default to the selected
  -- server's pair, with the owner record of an unfinished Save (identity.SAVING);
  -- identity.parked names another server's.
  function self:forget(keyName, ownerName)
    local selected = keyName == nil
    keyName, ownerName = keyName or "personalKey", ownerName or "keyOwner"
    if not self:delete(keyName) then return false end
    pcall(function() self.db:Delete(ownerName) end)
    if selected then pcall(function() self.db:Delete("keySaving") end) end
    return true
  end
  -- The chosen server, a name from plugin.json's urls. Before any choice it is scratch,
  -- for beta testing; a Hub build lists only production, so it falls back to that.
  -- nil when the saved choice can't be read: the default applies only when storage confirms
  -- no choice was ever saved, so a read error never sends the key to another server.
  function self:readServer()
    local readable, saved = self:read("server", "String")
    if not readable then return nil end
    if type(saved) == "string" and saved ~= "" then return saved end
    if saved ~= nil and saved ~= "" then return nil end
    return self:defaultServer()
  end
  -- For display only: the selected server, or "unreadable". Anything that sends, parks or
  -- forgets a key uses readServer() and stops on nil.
  function self:server() return self:readServer() or "unreadable" end
  function self:defaultServer()
    local names = {}
    pcall(function()
      for name in pairs(Plugin.urls) do names[#names + 1] = tostring(name) end
    end)
    table.sort(names)
    for _, name in ipairs(names) do
      if name == "scratch" then return name end
    end
    return names[1] or "scratch"
  end
  function self:present(key)
    local ok, exists = pcall(function() return self.db:CheckExists(key) end)
    return ok and exists and "set" or "not set"
  end
  return self
end
return M
