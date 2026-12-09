-- Ties the saved key to the character it was saved on. PersistentDB is shared by every
-- character on this device, so without this a second character would report its progress
-- as the first one's. The name stays in local storage; it is never sent to the picker.
-- Anything uncertain (no name yet, storage that can't be read or written) pauses sending.
local json = require("json")
local sha256 = require("sha256")
local M = {}
M.MISMATCH = "Key saved on another character; save this character's own key in Settings"
M.WAITING = "Waiting for your character name"
M.STORAGE = "Can't check which character owns the key; paused"
M.UNFINISHED = "Key save didn't finish; save the key again"
M.UNBOUND = "Key not tied to a character; open Settings to bind it"
-- Held in keyOwner (or an atomic record's owner) while a server switch swaps keys, so a switch
-- that stops halfway pauses every character instead of handing a key to the wrong one.
-- Display names are at most 12 letters, digits, spaces, hyphens or underscores, so this
-- can't be one. Keep it printable: the game's storage cuts strings at a NUL, so the old
-- "\0saving" never read back and every Save failed.
M.PENDING = "<key save in progress>"
-- Prefix for an atomic key+owner record stored in a single PersistentDB string (personalKey or
-- personalKey_<server>). Storing both fields in one write prevents overlapping saves from two
-- clients from ever pairing one character with another character's key.
M.RECORD = "cpk1:"
local function encodeRecord(key, owner)
  return M.RECORD .. json.encode({k = key, o = owner})
end
-- Reads a key+owner pair from storage. Atomic records ("cpk1:...") decode both fields from the
-- single key value and never consult the legacy owner key; older plain-string keys fall back to
-- reading `ownerName`. Returns (ok, key, owner, atomic).
function M.read(store, keyName, ownerName)
  keyName = keyName or "personalKey"
  ownerName = ownerName or "keyOwner"
  local okKey, raw = store:read(keyName, "String")
  if not okKey then return false, nil, nil, false end
  if raw == nil or raw == "" then return true, "", nil, false end
  if type(raw) ~= "string" then return false, nil, nil, false end
  if raw:sub(1, #M.RECORD) == M.RECORD then
    local ok, value = pcall(json.decode, raw:sub(#M.RECORD + 1))
    if not ok or type(value) ~= "table" or type(value.k) ~= "string" or value.k == ""
        or type(value.o) ~= "string" then
      return false, nil, nil, true
    end
    return true, value.k, value.o, true
  end
  local okOwner, owner = store:read(ownerName, "String")
  if not okOwner then return false, nil, nil, false end
  return true, raw, owner, false
end
-- Convenience helper for UI display: the saved raw key, or "" when absent or unreadable.
function M.key(store)
  local ok, key = M.read(store)
  return ok and key or ""
end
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
  -- `key` is the key the caller is about to send; validated against the same atomic record.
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
    local readable, storedKey, owner = M.read(store)
    if not readable or storedKey ~= key then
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
-- Legacy owner record from pre-atomic saves that stopped while keyOwner held PENDING.
M.SAVING = "keySaving"
-- The owner a legacy unfinished Save recorded for `key` ("" for an unbound one), or nil.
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
  local sawPending, knownOwner = false, nil
  for _, pair in ipairs(slots) do
    local ok, saved, owner = M.read(store, pair[1], pair[2])
    if not ok then return M.UNCHECKED end
    if saved == key then
      if owner == M.PENDING then
        local prior = recorded(store, key)
        if named(prior) then
          if prior ~= name then return M.OTHERS end
          knownOwner = prior
        elseif prior == nil then
          sawPending = true
        end
      elseif named(owner) then
        if owner ~= name then return M.OTHERS end
        knownOwner = owner
      end
    end
  end
  if sawPending and knownOwner == nil then return M.UNSETTLED end
end
-- Saves a new key for the currently logged-in character as one atomic key+owner record.
-- Refuses if no character is identified yet, or if the key is already tied to another character.
function M.save(store, key)
  local name = M.current()
  if not name then return "Log in to the character before saving a key" end
  local refused = M.claimed(store, key, name)
  if refused then return refused end
  local failed = "Couldn't save the key; try again"
  if not wrote(store, "personalKey", encodeRecord(key, name)) then return failed end
  -- Legacy separate keys are ignored once personalKey holds an atomic record; clean them up.
  pcall(function() store:delete("keyOwner") end)
  pcall(function() store:delete(M.SAVING) end)
end
-- Ties a saved key that has no owner yet (one saved before keys had owners) to `name`, upgrading
-- it into an atomic record with read-back verification. A key bound to another character is never
-- moved: that character's progress would go out under this one, so the player pastes this
-- character's own key instead. Returns true and a line for Settings, or false and the reason.
function M.bind(store, name)
  if type(name) ~= "string" or name == "" then return false, "Log in to the character first" end
  local ok, key, owner = M.read(store)
  if not ok then return false, "Save the key again first" end
  if key == "" then return false, "Save a key first" end
  if owner == M.PENDING then return false, "Save the key again first" end
  if owner == name then return true, "Key already used on " .. name end
  if owner ~= nil and owner ~= "" then return false, M.OTHERS end
  if not wrote(store, "personalKey", encodeRecord(key, name)) then return false, "Couldn't save that; try again" end
  pcall(function() store:delete("keyOwner") end)
  return true, "Key now used on " .. name
end
-- True when a key is saved but tied to no character: the only case "Use key on this
-- character" may settle. Unreadable storage counts as not unbound.
function M.unbound(store)
  local ok, key, owner = M.read(store)
  return ok and key ~= "" and (owner == nil or owner == "") or false
end
-- Each manifest server keeps its own atomic key+owner record under personalKey_<server>
-- (reading legacy keyOwner_<server> too when present). The selected server's pair stays in
-- personalKey; the others wait under these names until their server is chosen again.
function M.parked(server) return "personalKey_" .. server, "keyOwner_" .. server end
-- Selects `to`, parking the current pair under `from` and bringing back `to`'s, or none.
-- Returns nil when switched, or the reason it wasn't. While `server` changes, the active record's
-- owner holds PENDING so a switch that stops halfway pauses sending rather than using one
-- server's key on another.
-- An unfinished pair (owner PENDING: a switch that stopped halfway) is never parked: it may be
-- half of one server's pair and half of another's, and parking it would overwrite a good parked
-- copy. When `from` still has a complete parked copy, that copy is put back first; otherwise the
-- unfinished pair is left for Save and every parked copy stays as it is.
function M.switch(store, from, to)
  local failed = "Couldn't switch servers; try again"
  local halfway = "Server switch stopped halfway; save the key again"
  local readActive, key, owner = M.read(store)
  if not readActive then return failed end
  local fromKey, fromOwner = M.parked(from)
  local park = true
  if owner == M.PENDING then
    park = false
    local readParked, parkedKey, parkedOwner = M.read(store, fromKey, fromOwner)
    if not readParked then return failed end
    if parkedKey ~= "" and parkedOwner ~= nil and parkedOwner ~= M.PENDING then
      if not wrote(store, "personalKey", encodeRecord(parkedKey, parkedOwner)) then
        return halfway
      end
      pcall(function() store:delete("keyOwner") end)
      key, owner, park = parkedKey, parkedOwner, true
      -- Recovered: the pair lives in personalKey again, in one place.
      store:forget(fromKey, fromOwner)
    end
  end
  if from == to then return nil end
  if not park then
    -- Leave the unfinished pair and from's parked copy alone; to's pair replaces it below.
  elseif key ~= "" then
    -- Park the current pair atomically under `from`.
    if not wrote(store, fromKey, encodeRecord(key, owner or "")) then return failed end
    pcall(function() store:delete(fromOwner) end)
  elseif not store:forget(fromKey, fromOwner) then
    return failed
  end
  local toKey, toOwner = M.parked(to)
  local readSaved, saved, savedOwner = M.read(store, toKey, toOwner)
  if not readSaved then return failed end
  -- Puts `from`'s pair back, but only while the server still reads as `from`: a write that
  -- landed without reading back (or a server that can't be read) leaves owner at PENDING,
  -- so from's key is never live under `to`. The parked copy goes too, so the selected pair
  -- still lives in one place and Forget leaves nothing behind.
  local function rollback()
    local readServer, server = store:read("server", "String")
    if not readServer or (server or from) ~= from then return false end
    if key ~= "" then
      if not wrote(store, "personalKey", encodeRecord(key, owner or "")) then
        -- A write refused outright may have left the active record as it was, which is just as good.
        local okBack, curKey, curOwner = M.read(store)
        if not okBack or curKey ~= key or (curOwner or "") ~= (owner or "") then return false end
      else
        pcall(function() store:delete("keyOwner") end)
      end
    end
    -- Only a copy this switch parked goes; an unfinished pair parked nothing.
    if park then store:forget(fromKey, fromOwner) end
    return true
  end
  if key ~= "" then
    if not wrote(store, "personalKey", encodeRecord(key, M.PENDING)) then
      -- The write may still have landed; try to put the owner back, else Save settles it.
      if not rollback() then return halfway end
      return failed
    end
    pcall(function() store:delete("keyOwner") end)
  end
  if not wrote(store, "server", to) then
    if not rollback() then return halfway end
    return failed
  end
  -- From here the server is `to` and any active key holds PENDING: any failure leaves sending paused.
  -- A parked key always has an owner; if that went missing, Save settles it.
  local loaded
  if saved ~= "" then
    loaded = wrote(store, "personalKey", encodeRecord(saved, savedOwner or M.PENDING))
    if loaded then
      pcall(function() store:delete("keyOwner") end)
      pcall(function() store:delete(M.SAVING) end)
    end
  else
    loaded = store:forget()
  end
  if not loaded then return "Server changed but its key didn't load; save the key again" end
  -- The pair now lives only in personalKey, so Forget leaves no copy behind.
  store:forget(toKey, toOwner)
end
return M
