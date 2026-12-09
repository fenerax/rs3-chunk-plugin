-- Ties the saved key to the character it was saved on. PersistentDB is shared by every
-- character on this device, so without this a second character would report its progress
-- as the first one's. The name stays in local storage; it is never sent to the picker.
-- Anything uncertain (no name yet, storage that can't be read or written) pauses sending.
local sha256 = require("sha256")
local M = {}
M.MISMATCH = "Key saved on another character; save this character's own key in Settings"
M.WAITING = "Waiting for your character name"
M.STORAGE = "Can't check which character owns the key; paused"
M.UNFINISHED = "Key save didn't finish; save the key again"
M.UNBOUND = "Key not tied to a character; open Settings to bind it"
-- Held in keyOwner while Save swaps the key, so a save that stops halfway pauses every
-- character instead of handing a key to the wrong one.
-- Display names are at most 12 letters, digits, spaces, hyphens or underscores, so this
-- can't be one. Keep it printable: the game's storage cuts strings at a NUL, so the old
-- "\0saving" never read back and every Save failed.
M.PENDING = "<key save in progress>"
function M.current()
  local ok, name = pcall(function()
    local entity = Player.GetEntity()
    if not entity or entity.isValid == false then return nil end
    return entity.displayName
  end)
  if ok and type(name) == "string" and name:find("%S") then return name end
end
function M.new(store)
  local self = {state = "no key"}
  -- Returns nil when reports may go out, or the reason they are paused.
  -- `key` is the key the caller is about to send, so a second read can't disagree with it.
  function self:check(key)
    if key == nil or key == "" then
      self.state = "no key"
      return M.STORAGE
    end
    local name = M.current()
    if not name then
      self.state = "waiting"
      return M.WAITING
    end
    local readable, owner = store:read("keyOwner", "String")
    if not readable then
      self.state = "owner unreadable"
      return M.STORAGE
    end
    if owner == M.PENDING then
      self.state = "save unfinished"
      return M.UNFINISHED
    end
    if owner == nil or owner == "" then
      -- Never auto-bind an unbound key: require explicit confirmation in Settings so a
      -- second character sharing storage cannot hijack another character's key.
      self.state = "unbound"
      return M.UNBOUND
    end
    if owner ~= name then
      self.state = "other character"
      return M.MISMATCH
    end
    self.state = "this character"
    return nil
  end
  function self:describe() return self.state end
  return self
end
-- Writes a string and reads it back; true only when the stored value matches.
local function wrote(store, name, value)
  store:set(name, "String", value)
  local ok, stored = store:read(name, "String")
  return ok and stored == value
end
-- A real character name in an owner field: not empty and not an unfinished Save.
local function named(owner) return type(owner) == "string" and owner ~= "" and owner ~= M.PENDING end
M.OTHERS = "That key is another character's; paste this character's own key and Save"
M.UNCHECKED = "Couldn't check the saved keys; try again"
M.UNSETTLED = "That key's last save didn't finish; save it on the character it was saved on, or Forget it"
-- Before keyOwner turns PENDING, Save records who owns the key it saves and the key it replaces,
-- as "<SHA-256 of the key> <owner>" lines (never the key itself), so a Save that stops halfway
-- still says whose key is stored. A PENDING key it doesn't name is claimable by nobody.
M.SAVING = "keySaving"
-- The owner the last unfinished Save recorded for `key` ("" for an unbound one), or nil.
local function recorded(store, key)
  local readable, record = store:read(M.SAVING, "String")
  if not readable or type(record) ~= "string" then return nil end
  local hash = sha256.hex(key)
  for line in record:gmatch("[^\n]+") do
    local found, owner = line:match("^(%x+) ?(.*)$")
    if found == hash then return owner end
  end
end
-- Whether `key` is already saved (for any server, selected or parked) and tied to a character
-- other than `name`. Returns nil when it is free to save, else the reason Save refuses. Storage
-- that can't be read refuses too: it might hold that character's copy.
function M.claimed(store, key, name)
  local slots = {{"personalKey", "keyOwner"}}
  local listed = pcall(function()
    for server in pairs(Plugin.urls) do
      local keyName, ownerName = M.parked(tostring(server))
      slots[#slots + 1] = {keyName, ownerName}
    end
  end)
  if not listed then slots = {slots[1]} end
  for _, pair in ipairs(slots) do
    local readKey, saved = store:read(pair[1], "String")
    if not readKey then return M.UNCHECKED end
    if saved == key then
      local readOwner, owner = store:read(pair[2], "String")
      if not readOwner then return M.UNCHECKED end
      if owner == M.PENDING then
        owner = recorded(store, key)
        if owner == nil then return M.UNSETTLED end
      end
      if named(owner) and owner ~= name then return M.OTHERS end
    end
  end
end
-- Saves a new key for the currently logged-in character. Refuses if no character is
-- identified yet so an unbound key cannot later be claimed by another character, and refuses a
-- key already tied to another character: pasting Alpha's key on Bravo never rebinds it.
function M.save(store, key)
  local name = M.current()
  if not name then return "Log in to the character before saving a key" end
  local refused = M.claimed(store, key, name)
  if refused then return refused end
  local failed = "Couldn't save the key; try again"
  -- The pair being replaced keeps its owner on record through the swap (see SAVING); an old key
  -- whose owner is itself unsettled stays unclaimable.
  local readKey, old = store:read("personalKey", "String")
  local readOwner, oldOwner = store:read("keyOwner", "String")
  if not readKey or not readOwner then return failed end
  local record = sha256.hex(key) .. " " .. name
  if type(old) == "string" and old ~= "" and old ~= key then
    if oldOwner == M.PENDING then oldOwner = recorded(store, old) else oldOwner = oldOwner or "" end
    if oldOwner then record = record .. "\n" .. sha256.hex(old) .. " " .. oldOwner end
  end
  if not wrote(store, M.SAVING, record) then return failed end
  if not wrote(store, "keyOwner", M.PENDING) then return failed end
  if not wrote(store, "personalKey", key) then return failed end
  if not wrote(store, "keyOwner", name) then
    return "Key saved but not tied to this character; Save again"
  end
  store:delete(M.SAVING)
end
-- Ties a saved key that has no owner yet (one saved before keys had owners) to `name`, with
-- read-back verification. A key bound to another character is never moved: that character's
-- progress would go out under this one, so the player pastes this character's own key instead.
-- Returns true and a line for Settings, or false and the reason it was refused.
function M.bind(store, name)
  if type(name) ~= "string" or name == "" then return false, "Log in to the character first" end
  local readKey, key = store:read("personalKey", "String")
  if not readKey then return false, "Couldn't read the saved key; try again" end
  if key == nil or key == "" then return false, "Save a key first" end
  local readable, owner = store:read("keyOwner", "String")
  -- An owner that can't be read might be an unfinished Save; only Save can settle that.
  if not readable or owner == M.PENDING then return false, "Save the key again first" end
  if owner == name then return true, "Key already used on " .. name end
  if owner ~= nil and owner ~= "" then return false, M.OTHERS end
  if not wrote(store, "keyOwner", name) then return false, "Couldn't save that; try again" end
  return true, "Key now used on " .. name
end
-- True when a key is saved but tied to no character: the only case "Use key on this
-- character" may settle. Unreadable storage counts as not unbound.
function M.unbound(store)
  local readKey, key = store:read("personalKey", "String")
  local readOwner, owner = store:read("keyOwner", "String")
  return readKey and readOwner and key ~= nil and key ~= "" and (owner == nil or owner == "") or false
end
-- Each manifest server keeps its own key and owner. The selected server's pair stays in
-- personalKey and keyOwner, so a key saved before servers had their own belongs to the one
-- selected now; the others wait under these names until their server is chosen again.
function M.parked(server) return "personalKey_" .. server, "keyOwner_" .. server end
-- Selects `to`, parking the current pair under `from` and bringing back `to`'s, or none.
-- Returns nil when switched, or the reason it wasn't. keyOwner holds PENDING from before the
-- server changes until the new pair is in, so a switch that stops halfway pauses sending
-- rather than using one server's key on another, or one character's key on another.
-- An unfinished pair (keyOwner PENDING: a Save or switch that stopped halfway) is never parked:
-- it may be half of one server's pair and half of another's, and parking it would overwrite a
-- good parked copy. When `from` still has a complete parked copy, that copy is put back first
-- (recovering the switch that stopped); otherwise the unfinished pair is left for Save and every
-- parked copy stays as it is.
function M.switch(store, from, to)
  local failed = "Couldn't switch servers; try again"
  local halfway = "Server switch stopped halfway; save the key again"
  local readKey, key = store:read("personalKey", "String")
  local readOwner, owner = store:read("keyOwner", "String")
  if not readKey or not readOwner then return failed end
  local fromKey, fromOwner = M.parked(from)
  local park = true
  if owner == M.PENDING then
    park = false
    local readParked, parkedKey = store:read(fromKey, "String")
    local readParkedOwner, parkedOwner = store:read(fromOwner, "String")
    if not readParked or not readParkedOwner then return failed end
    if type(parkedKey) == "string" and parkedKey ~= "" and parkedOwner ~= nil and parkedOwner ~= M.PENDING then
      if not (wrote(store, "personalKey", parkedKey) and wrote(store, "keyOwner", parkedOwner)) then
        return halfway
      end
      key, owner, park = parkedKey, parkedOwner, true
      -- Recovered: the pair lives in personalKey and keyOwner again, in one place.
      store:forget(fromKey, fromOwner)
    end
  end
  if from == to then return nil end
  if not park then
    -- Leave the unfinished pair and from's parked copy alone; to's pair replaces it below.
  elseif key and key ~= "" then
    -- Park the current pair under `from`, PENDING first so a half-written copy pauses sending.
    if not (wrote(store, fromOwner, M.PENDING) and wrote(store, fromKey, key)
        and wrote(store, fromOwner, owner or "")) then
      return failed
    end
  elseif not store:forget(fromKey, fromOwner) then
    return failed
  end
  local toKey, toOwner = M.parked(to)
  local readSaved, saved = store:read(toKey, "String")
  local readSavedOwner, savedOwner = store:read(toOwner, "String")
  if not readSaved or not readSavedOwner then return failed end
  -- Puts `from`'s pair back, but only while the server still reads as `from`: a write that
  -- landed without reading back (or a server that can't be read) leaves keyOwner at PENDING,
  -- so from's key is never live under `to`. The parked copy goes too, so the selected pair
  -- still lives in one place and Forget leaves nothing behind.
  local function rollback()
    local readServer, server = store:read("server", "String")
    if not readServer or (server or from) ~= from then return false end
    if not wrote(store, "keyOwner", owner or "") then
      -- A write refused outright may have left the owner as it was, which is just as good.
      local readBack, current = store:read("keyOwner", "String")
      if not readBack or (current or "") ~= (owner or "") then return false end
    end
    -- Only a copy this switch parked goes; an unfinished pair parked nothing.
    if park then store:forget(fromKey, fromOwner) end
    return true
  end
  if not wrote(store, "keyOwner", M.PENDING) then
    -- The write may still have landed; try to put the owner back, else Save settles it.
    if not rollback() then return halfway end
    return failed
  end
  if not wrote(store, "server", to) then
    if not rollback() then return halfway end
    return failed
  end
  -- From here the server is `to` and keyOwner is PENDING: any failure leaves sending paused.
  -- A parked key always has an owner; if that went missing, Save settles it.
  local loaded
  if saved and saved ~= "" then
    loaded = wrote(store, "personalKey", saved) and wrote(store, "keyOwner", savedOwner or M.PENDING)
  else
    loaded = store:forget()
  end
  if not loaded then return "Server changed but its key didn't load; save the key again" end
  -- The pair now lives only in personalKey and keyOwner, so Forget leaves no copy behind.
  store:forget(toKey, toOwner)
end
return M
