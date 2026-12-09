-- Worn, backpack and coin pouch items, and tool belt tools, for the picker's item evidence
-- review. Only this character's own containers: slot, numeric item id, count and the game's
-- name. The picker matches ids only.
-- The container names are undocumented, so each read tries likely names in config.Inv and id.Inv,
-- then the classic numeric ids below. A container that can't be read is sent as null, never as
-- empty, so a hiccup never looks like having nothing.
-- Worn items also go into bounded journals kept in PersistentDB per character and destination, so
-- something worn while the picker wasn't listening still reaches it. Events leave the journal
-- once the picker's status acknowledges them.
-- Storage: each session keeps its own journal, under its own id and key itemJournal.<id> with the
-- owner and destination inside, so neither two game clients on one PC nor two sessions of one
-- character ever write the same key or number events in the same journal. A later session
-- drains the journals an earlier one left for its binding, read-only, and deletes each once the
-- picker holds all of it. itemJournals lists the journals on disk, to find them and keep the
-- eight-journal cap. Journals in the old single-key catalog (itemJournal) move to their own keys.
local json = require("json")
local achievements = require("achievements")
local identity = require("identity")
local sha256 = require("sha256")
-- Fallback container ids from the game cache, tried only when no name below finds the container.
local BACKPACK_ID = 93
local WORN_ID = 94
local POUCH_ID = 623
-- Fallback coin item ids: ordinary coins, and the coin pouch's billions counter (each counts
-- 10^9 coins). id.Obj.COINS is tried first; the counter has no known name.
local COINS_ID = 995
local BILLIONS_ID = 54830
local M = {MAX_SLOTS = 64, MAX_ID = 1000000, MAX_COUNT = 2147483647, JOURNAL = 32, PERIOD = 60, DELAY = 2,
  RESEND = 60, REFUSED = 1800, MAX_BYTES = 14000, KEY = "itemJournal", INDEX = "itemJournals",
  MAX_JOURNALS = 8, STORE_BYTES = 65536,
  -- A storage read or write that failed is tried again this many seconds later.
  STORE_RETRY = 10,
  BELT_ROWS = 128, BELT_MAX = 1000, BELT_RETRY = 600,
  -- Names and ids to try for each container, in order.
  BACKPACK = {"INV", "BACKPACK", "INVENTORY", BACKPACK_ID},
  WORN = {"WORN", "EQUIPMENT", "WORNITEMS", WORN_ID},
  POUCH = {"MONEY_POUCH", POUCH_ID}}
-- object[key], or nil when the client throws for it.
local function get(object, key)
  local ok, value = pcall(function() return object[key] end)
  if ok then return value end
end
-- A container by name: config.Inv first, then the id.Inv constant; nil when neither has it.
local function named(name)
  local inv = get(get(config, "Inv"), name)
  if inv == nil then inv = get(get(id, "Inv"), name) end
  return inv
end
-- The first container in `names` that the client finds, and the name or id that found it.
local function find(names)
  for _, name in ipairs(names) do
    local ok, inv = pcall(function()
      local which = name
      if type(name) == "string" then which = named(name) end
      if which == nil then return nil end
      return Inventory.Find(which)
    end)
    if ok and inv ~= nil and get(inv, "isValid") ~= false then return inv, name end
  end
end
-- Rows are [slot from 0, id, count, name], or nil when the container can't be read. A field
-- that throws, or an item past slot 64, makes the whole container unavailable.
function M.container(names)
  local inv, via = find(names)
  if not inv then return nil end
  local rows = json.array()
  local ok = pcall(function()
    local total = math.tointeger(inv.slotCount)
    assert(total and total >= 0)
    for i = 1, total do
      local slot = inv:GetSlot(i)
      local obj, count = slot and slot.obj, slot and slot.count
      -- Capped first: stacks can pass 2^31, and 32-bit test Lua has no wider integers.
      count = type(count) == "number" and count >= 1 and count == math.floor(count)
        and math.tointeger(math.min(count, M.MAX_COUNT))
      if obj ~= nil and count then
        local id, name = obj, nil
        if type(obj) ~= "number" then id, name = obj.id, obj.name end
        id = type(id) == "number" and math.tointeger(id)
        -- Empty slots carry id -1 in the game cache.
        if id and id >= 0 and id <= M.MAX_ID then
          assert(i <= M.MAX_SLOTS)
          name = type(name) == "string" and achievements.clean(name, 80) or ("Item " .. id)
          rows[#rows + 1] = json.array({i - 1, id, count, name})
        end
      end
    end
  end)
  if ok then return rows, via end
end
-- The tool belt has no container. Each tool is a varbit named TOOLBELT_<TOOL> (1 when it's on the
-- belt; hatchet, pickaxe and mattock hold a tier). Bookkeeping varbits are left out: random-event
-- copies, last-used and category state, purchase and switch flags, and the old tier vars.
local function beltName(name)
  if type(name) ~= "string" or name:sub(1, 9) ~= "TOOLBELT_" then return nil end
  local short = name:sub(10)
  if not short:match("^[A-Z0-9_]+$") or #short > 40 then return nil end
  for _, prefix in ipairs({"RAND_", "LAST_", "CURRENT_", "GOLD_ACC"}) do
    if short:sub(1, #prefix) == prefix then return nil end
  end
  for _, suffix in ipairs({"_OLD", "_BOUGHT", "_ENABLED"}) do
    if short:sub(-#suffix) == suffix then return nil end
  end
  return short
end
M.beltName = beltName
-- One pass over var.VarPlayer (about 62,000 entries): the keys of the tool varbits, or nil when
-- the list can't be read or holds none, so missing names never look like an empty belt.
-- Var definitions are the game's, the same for every character, so one successful search serves
-- the whole session: a relog or world hop doesn't scan 62,000 entries again.
local beltCache = nil
function M.cachedBeltVars() return beltCache end
function M.forgetBeltVars() beltCache = nil end
function M.beltVars()
  local found = {}
  local ok = pcall(function()
    for key, variable in pairs(var.VarPlayer) do
      local name = beltName(get(variable, "configName"))
      local id = get(variable, "id")
      if name and ((type(id) == "number" and id < 0) or get(variable, "isVarBit") == true) then
        -- Identifiers only: the var object itself may be a snapshot that never updates.
        found[#found + 1] = {name = name, key = key, id = id, configName = get(variable, "configName")}
      end
    end
  end)
  if not ok or #found == 0 then return nil end
  table.sort(found, function(a, b) return a.name < b.name end)
  beltCache = found
  return found
end
-- The var for one cached entry, looked up again now: by its key in var.VarPlayer, then by its
-- config name, then by id. nil when none finds it.
local function lookup(entry)
  local list = var.VarPlayer
  local found = get(list, entry.key)
  if found == nil and entry.configName then found = get(list, entry.configName) end
  if found == nil and entry.id and type(get(list, "FromID")) == "function" then
    local ok, byId = pcall(list.FromID, entry.id)
    if ok then found = byId end
  end
  return found
end
-- Rows are [name, value] for tools with a value from 1 to 1000, sorted by name; nil when any
-- value can't be read. Each read looks the var up again from the cached identifiers, so a value
-- is never read from an old object; a var that can no longer be found makes the belt unreadable.
function M.belt(vars)
  if not vars then return nil end
  local rows, seen = json.array(), {}
  local ok = pcall(function()
    for _, entry in ipairs(vars) do
      local variable = lookup(entry)
      assert(variable ~= nil)
      local value = variable.value
      assert(value == nil or type(value) == "number")
      value = value and math.tointeger(value)
      if value and value >= 1 and value <= M.BELT_MAX and not seen[entry.name] and #rows < M.BELT_ROWS then
        seen[entry.name] = true
        rows[#rows + 1] = json.array({entry.name, value})
      end
    end
  end)
  if ok then return rows end
end
local function hex16(text) return achievements.checksum(text) end
-- Coins in pouch rows, for diagnostics: coin stacks, plus the billions counter.
function M.coins(rows)
  local coins = get(get(id, "Obj"), "COINS")
  if math.type(coins) ~= "integer" then coins = COINS_ID end
  local total = 0
  for _, row in ipairs(rows or {}) do
    if row[2] == coins then
      total = total + row[3]
    elseif row[2] == BILLIONS_ID then
      total = total + row[3] * 1e9
    end
  end
  return string.format("%.0f", total)
end
-- The journal belongs to the character the key was saved on, and only that character adds to it.
-- The destination hash only changes with the server or key, so it is kept for the inputs it was
-- made from: pending() asks every tick and SHA-256 is slow in Lua.
local bindingCache = {}
local function binding(store)
  local name = identity.current()
  local ok, key, keyOwner = identity.read(store)
  -- The same checked read connection() sends with: nil when the server can't be read.
  local server = store:readServer()
  if name and #name <= 80 and ok and keyOwner == name and type(key) == "string"
      and key ~= "" and #key <= 1024 and server then
    if type(server) == "string" and #server <= 80 then
      if bindingCache.server ~= server or bindingCache.key ~= key then
        bindingCache = {server = server, key = key,
          hash = sha256.hex(json.encode(json.array({server, key})))}
        M.bindingHashes = (M.bindingHashes or 0) + 1
      end
      return name, bindingCache.hash
    end
  end
end
-- Forgets the cached destination hash (a new key or server); the next binding() recomputes it.
function M.invalidateBinding() bindingCache = {} end
M.bindingHashes = 0
local WORLDS = {live = true, beta = true, unknown = true}
local nextJournalSeed = 0
local function cleanWorld(world) return WORLDS[world] and world or nil end
-- A stored journal, or nil unless every part checks out: right owner, a 16-hex-digit id, and
-- events [n, id, label, world?] numbered upwards and below `next`.
local function parse(text, name)
  local value = json.decode(text)
  if type(value) ~= "table" or type(value.owner) ~= "string" or #value.owner > 80
    or value.owner == "" or (name and value.owner ~= name) or type(value.id) ~= "string"
    or not value.id:match("^%x+$") or #value.id ~= 16 or type(value.events) ~= "table" then return nil end
  local nextEvent = math.tointeger(value.next)
  if not nextEvent or nextEvent < 1 then return nil end
  local events, last = {}, 0
  for _, event in ipairs(value.events) do
    local n, id = math.tointeger(event[1]), math.tointeger(event[2])
    local label = type(event[3]) == "string" and achievements.clean(event[3], 80)
    local world = event[4] == nil and nil or cleanWorld(event[4])
    if not n or n <= last or n >= nextEvent or not id or id < 0 or id > M.MAX_ID or not label
      or (event[4] ~= nil and not world) then
      return nil
    end
    events[#events + 1] = world and {n, id, label, world} or {n, id, label}
    last = n
  end
  if #events > M.JOURNAL then return nil end
  local destination = value.destination
  if destination ~= nil and (type(destination) ~= "string" or #destination ~= 64
      or not destination:match("^[a-f0-9]+$")) then return nil end
  if value.sealed ~= nil and type(value.sealed) ~= "boolean" then return nil end
  return {id = value.id:lower(), owner = value.owner, destination = destination,
    next = nextEvent, events = events, sealed = value.sealed == true or nil}
end
-- The old single-key catalog: version 2 (several journals) or version 1 (one journal, no version
-- field). Returns the journals and the version, or nil for anything else, which is never
-- rewritten: a newer plugin's format or a damaged value stays exactly as it is.
local function legacy(text)
  if type(text) ~= "string" or #text > M.STORE_BYTES then return nil end
  local ok, value = pcall(json.decode, text)
  if not ok or type(value) ~= "table" then return nil end
  if value.version == nil then
    local valid, old = pcall(parse, text)
    if valid and old then return {old}, 1 end
    return nil
  end
  if value.version ~= 2 or type(value.journals) ~= "table" or #value.journals > M.MAX_JOURNALS then return nil end
  local journals, seen = {}, {}
  for _, entry in ipairs(value.journals) do
    local valid, journal = pcall(parse, json.encode(entry))
    if not valid or not journal then return nil end
    local key = journal.owner .. ":" .. (journal.destination or "legacy")
    if seen[key] then return nil end
    seen[key] = true
    journals[#journals + 1] = journal
  end
  return journals, 2
end
local function eventRows(journal)
  local events = json.array()
  for i, event in ipairs(journal.events) do
    events[i] = event[4] and json.array({event[1], event[2], event[3], event[4]})
      or json.array({event[1], event[2], event[3]})
  end
  return events
end
local function encodedLegacy(journals)
  local entries = json.array()
  for _, journal in ipairs(journals) do
    entries[#entries + 1] = {id = journal.id, owner = journal.owner, destination = journal.destination,
      next = journal.next, events = eventRows(journal)}
  end
  return json.encode({version = 2, journals = entries})
end
M.SLOT_VERSION = 4
local function encodedSlot(journal)
  return json.encode({version = M.SLOT_VERSION, id = journal.id, owner = journal.owner,
    destination = journal.destination, next = journal.next, events = eventRows(journal),
    sealed = journal.sealed or nil})
end
-- A journal's storage key: itemJournal.<its id>.
function M.slotKey(id) return M.KEY .. "." .. id end
-- Reads journal `id`'s slot. Returns "absent", "unreadable", "foreign" (another format, or not
-- the journal its key names: never written or deleted) or "ok" with the journal and the exact
-- stored text.
local function readSlot(store, id)
  local readable, text = store:read(M.slotKey(id), "String")
  if not readable then return "unreadable" end
  if text == nil then return "absent" end
  if type(text) ~= "string" or #text > M.STORE_BYTES then return "foreign" end
  local ok, value = pcall(json.decode, text)
  if not ok or type(value) ~= "table" or value.version ~= M.SLOT_VERSION then return "foreign" end
  local valid, journal = pcall(parse, text)
  if not valid or not journal or journal.id ~= id or not journal.destination then return "foreign" end
  return "ok", journal, text
end
-- At most this many memory-only side journals (see overflow in M.new).
M.MAX_EXTRAS = 8
-- An event's observation world; events saved without one were seen on an unknown world.
local function sameWorld(a, b) return (a or "unknown") == (b or "unknown") end
-- Whether `journal` already lists item `id` observed on world `env`. An item seen on beta never
-- hides the same item seen on live, or the other way round.
local function listed(journal, id, env)
  for _, event in ipairs(journal.events) do
    if event[2] == id and sameWorld(event[4], env) then return true end
  end
  return false
end
local function push(journal, id, name, env)
  journal.events[#journal.events + 1] = env and {journal.next, id, name, env} or {journal.next, id, name}
  journal.next = journal.next + 1
end
function M.new(store)
  local self = {}
  -- Different in every session; mixed into each new journal id.
  nextJournalSeed = nextJournalSeed + 1
  local session = hex16(tostring(self) .. "|" .. tostring({}) .. "|" .. tostring(nextJournalSeed) .. "|"
    .. tostring(os and type(os.time) == "function" and select(2, pcall(os.time)) or "") .. "|"
    .. tostring(os and type(os.clock) == "function" and select(2, pcall(os.clock)) or "") .. "|"
    .. tostring(math.random and math.random() or 0))
  -- Memory-only side journals, each with its own id and numbering, sent before the binding's
  -- journal: observations that can't join it (it is full and can't be replaced) wait here
  -- instead of being dropped. Each names the owner and destination it belongs to and only goes
  -- there.
  self.extras = {}
  function self:reset()
    self:seal()
    -- The last reading: container rows (nil when unreadable), which name found each, and the
    -- snapshot name covering what was sent.
    self.worn = nil
    self.backpack = nil
    self.pouch = nil
    self.toolbelt = nil
    self.snapshot = nil
    self.via = {}
    self.read = false
    -- Tool belt var lookups (shared by the session once found), and when the search last ran.
    self.beltVars = nil
    self.beltTriedAt = nil
    -- The worn-item journal: ids worn at the last read and the world they were read on, this
    -- session's journal and the exact text it last saved, whether that save stuck, and the
    -- binding's other journals on disk still draining (see scan).
    self.lastWorn = nil
    self.lastWornEnv = nil
    self.journal = nil
    self.slotText = nil
    self.saved = nil
    self.siblings = {}
    self.full = false
    self.retentionFull = false
    self.storage = nil       -- why the journal is memory-only or not saved, for diagnostics
    self.retryAt = nil       -- when to try storage again after a failed read or write
    self.migrateAt = nil     -- when to try the old catalog again
    self.scanAt = nil        -- when to read the binding's other journals again after a failed read
    -- Which character and destination (server and key) the journal belongs to.
    self.bindingOwner = nil
    self.destination = nil
    -- Read timing.
    self.readAt = nil
    self.promptAt = nil
    -- Delivery state; resend() clears it for a new connection.
    self:resend()
    self.sentAt = nil
    self.state = "waiting for login"
  end
  -- A new connection forgets the picker's acknowledgement and any refusal; both belonged to it.
  function self:resend()
    self.acked = nil         -- what the picker's status says it holds
    self.refusedUntil = nil  -- no items until then, after a refusal
    self.sentKey = nil       -- the content last sent, so it isn't repeated within RESEND
    self.offered = nil       -- the journal range in the last items field built
    self.delivered = nil     -- the journal range in the last items field actually sent
  end
  -- The world setting changed: the reading and what the picker acknowledged belong to the old
  -- one, so read again at once and send it fresh. Journal events keep the world they were seen in.
  function self:envChanged(now, world)
    self.lastWorld = cleanWorld(world)
    self:resend()
    self.snapshot = nil
    if self.readAt then self.promptAt = now end
  end
  -- Writes `text` to `key` and reads it back.
  local function wrote(key, text)
    local set = store:set(key, "String", text)
    local readable, saved = store:read(key, "String")
    return set and readable and saved == text
  end
  -- The journal ids listed in itemJournals, or nil when the list can't be read.
  local function listing()
    local readable, text = store:read(M.INDEX, "String")
    if not readable then return nil end
    local ok, value = pcall(json.decode, text or "[]")
    if not ok or type(value) ~= "table" then return nil end
    local list = {}
    for _, entry in ipairs(value) do
      if type(entry) == "string" and entry:match("^%x+$") and #entry == 16 then list[#list + 1] = entry end
    end
    return list
  end
  -- Adds journal `add` to the list or removes `remove`. The list only keeps the eight-journal
  -- cap and lets other sessions find a journal; true once it is saved.
  local function index(add, remove)
    local list = listing()
    if not list then return false end
    local kept = {}
    for _, entry in ipairs(list) do
      if entry == add then return true end
      if entry ~= remove then kept[#kept + 1] = entry end
    end
    if add then kept[#kept + 1] = add end
    if #kept == 0 then return store:delete(M.INDEX) end
    return wrote(M.INDEX, json.encode(json.array(kept)))
  end
  -- Deletes a sealed (immutable) journal `id` if it still holds exactly `text`, and unlists it.
  -- Active (unsealed) journals are never deleted by another session, because PersistentDB has no
  -- atomic compare-and-delete against a concurrent append by the owning session.
  local function retire(id, text)
    local status, stored, storedText = readSlot(store, id)
    if status == "unreadable" or status == "foreign" then return false end
    if status == "ok" then
      if not stored.sealed or storedText ~= text or not store:delete(M.slotKey(id)) then
        return false
      end
    end
    index(nil, id)
    return true
  end
  -- Ends this session's ownership of its active journal: empty slots are deleted directly (no
  -- other session writes to them), and non-empty slots are sealed so a later session can drain
  -- and safely delete them once acknowledged.
  function self:seal()
    local journal = self.journal
    if not journal or not journal.owner then return end
    self.journal, self.slotText, self.saved = nil, nil, nil
    if #journal.events == 0 then
      if store:delete(M.slotKey(journal.id)) then index(nil, journal.id) end
      return
    end
    journal.sealed = true
    local encoded = encodedSlot(journal)
    if #encoded <= M.STORE_BYTES // M.MAX_JOURNALS and index(journal.id) then
      wrote(M.slotKey(journal.id), encoded)
    end
  end
  local function freshId(now, name, destination)
    local taken = {}
    if self.journal then taken[self.journal.id] = true end
    for _, sibling in ipairs(self.siblings) do taken[sibling.journal.id] = true end
    for _, extra in ipairs(self.extras) do taken[extra.id] = true end
    local wall = os and type(os.time) == "function" and select(2, pcall(os.time)) or ""
    local clk = os and type(os.clock) == "function" and select(2, pcall(os.clock)) or ""
    local candidate
    repeat
      nextJournalSeed = nextJournalSeed + 1
      candidate = hex16(tostring(now) .. "|" .. tostring(wall) .. "|" .. tostring(clk) .. "|"
        .. tostring(nextJournalSeed) .. "|" .. tostring(name) .. "|" .. tostring(destination) .. "|"
        .. session .. "|" .. tostring(math.random and math.random() or 0) .. "|"
        .. tostring(self.journal and self.journal.id))
    until not taken[candidate]
    return candidate
  end
  -- Whether a side journal belongs to the current binding.
  local function mine(extra)
    return extra.owner == self.bindingOwner and extra.destination == self.destination
  end
  -- Whether item `id` seen on world `env` already waits in any of this binding's journals.
  local function held(id, env)
    if listed(self.journal, id, env) then return true end
    for _, sibling in ipairs(self.siblings) do
      if listed(sibling.journal, id, env) then return true end
    end
    for _, extra in ipairs(self.extras) do
      if mine(extra) and listed(extra, id, env) then return true end
    end
    return false
  end
  -- Keeps one observation in a side journal of this binding, under that side journal's own
  -- numbers. False only when every side journal is full.
  local function overflow(id, name, env)
    local extra
    for i = #self.extras, 1, -1 do
      if mine(self.extras[i]) then
        extra = self.extras[i]
        break
      end
    end
    if not extra or #extra.events >= M.JOURNAL then
      if #self.extras >= M.MAX_EXTRAS then return false end
      extra = {id = freshId(nil, self.bindingOwner, self.destination), next = 1, events = {},
        owner = self.bindingOwner, destination = self.destination}
      self.extras[#self.extras + 1] = extra
    end
    push(extra, id, name, env)
    return true
  end
  -- Each session writes only its own journal, under its own id and key, so two sessions of one
  -- binding (two clients, or a session that hasn't stopped yet) never number events in the same
  -- journal or overwrite each other's. Reads every listed journal: this binding's others with
  -- events (an earlier session's, a migrated one, a full one) join self.siblings and drain
  -- first, read-only; empty ones are deleted and missing ones unlisted. Siblings load before any
  -- budget check, so they drain even when storage is full. Returns how many journals are on
  -- disk, counting ones that couldn't be read, or nil when the list can't be read.
  local function scan(now)
    local list = listing()
    if not list then return nil end
    local known = {}
    for _, sibling in ipairs(self.siblings) do known[sibling.journal.id] = true end
    local count = 0
    for _, id in ipairs(list) do
      local status, journal, text
      if id ~= self.journal.id then status, journal, text = readSlot(store, id) end
      if status == "absent" then
        index(nil, id)
      elseif not (status == "ok" and journal.sealed and #journal.events == 0 and retire(id, text)) then
        count = count + 1
        if status == "unreadable" then
          self.scanAt = now + M.STORE_RETRY
        elseif status == "ok" and not known[id] and #journal.events > 0
            and journal.owner == self.bindingOwner and journal.destination == self.destination then
          self.siblings[#self.siblings + 1] = {journal = journal, text = text}
          known[id] = true
        end
      end
    end
    return count
  end
  -- Room for one more journal: at most MAX_JOURNALS on disk, counting `count` listed ones and any
  -- still in the old catalog. Each slot is capped at STORE_BYTES / MAX_JOURNALS, so the count
  -- also keeps them inside STORE_BYTES. Only empty journals are ever removed to make room.
  local function room(count)
    local readable, text = store:read(M.KEY, "String")
    if not readable or not count then return false end
    local old = text and legacy(text)
    return count + (old and #old or 0) < M.MAX_JOURNALS
  end
  -- Saves this session's journal to its own slot, listed first so every other session's scan
  -- counts it and finds it should this session stop. Nothing else writes that slot; another
  -- session only deletes it once it is empty, and the next save writes it again.
  function self:save(now)
    local journal = self.journal
    if not journal or not journal.owner then return end
    local encoded = encodedSlot(journal)
    if #encoded > M.STORE_BYTES // M.MAX_JOURNALS then
      self.saved, self.retentionFull = false, true
      return
    end
    local listedOk = index(journal.id)
    self.saved = listedOk and wrote(M.slotKey(journal.id), encoded)
    if self.saved then
      self.slotText, self.retryAt, self.storage = encoded, nil, nil
    else
      self.storage = listedOk and "save failed; retrying" or "journal list unwritable; retrying"
      self.retryAt = (now or self.readAt or 0) + M.STORE_RETRY
    end
  end
  -- Moves this binding's journal out of the old single-key catalog into its own slot (listed
  -- first, written and verified), where scan() finds it to drain; only then is the catalog
  -- rewritten without it (or deleted once empty). A journal already moved, or with nothing
  -- pending, just leaves the catalog. A catalog in an unknown format is never touched. Returns
  -- false when storage failed and the move should be tried again later.
  local function migrate(name, destination)
    local readable, text = store:read(M.KEY, "String")
    if not readable then return false end
    if text == nil then return true end
    local journals, version = legacy(text)
    if not journals then return true end
    local moving, rest = nil, {}
    for _, journal in ipairs(journals) do
      if not moving and journal.owner == name and (journal.destination == destination or journal.destination == nil) then
        moving = journal
      else
        rest[#rest + 1] = journal
      end
    end
    if not moving then return true end
    moving.destination = destination
    local status, stored = readSlot(store, moving.id)
    if status == "unreadable" then return false end
    -- Another value, or another binding's journal, under its key: left where both are.
    if status == "foreign" or (status == "ok" and (stored.owner ~= name or stored.destination ~= destination)) then
      return true
    end
    if status == "absent" and #moving.events > 0 then
      moving.sealed = true
      if not (index(moving.id) and wrote(M.slotKey(moving.id), encodedSlot(moving))) then
        return false
      end
    end
    -- Version 1 held one journal, now moved; a version 2 catalog keeps the others.
    if version == 1 or #rest == 0 then return store:delete(M.KEY) end
    return wrote(M.KEY, encodedLegacy(rest))
  end
  -- Starts this session's journal for the binding: memory-only until storage is readable and
  -- there is room, retried later; its id and numbers stay the same once it is saved. The
  -- binding's other journals are found first, so they drain even when there is no room.
  function self:open(now)
    local name, destination = binding(store)
    local same = self.journal and self.bindingOwner == name and self.destination == destination
    local retry = same and not self.journal.owner and self.retryAt and now >= self.retryAt
    if same and not retry then return end
    if not same then
      self:seal()
      self.bindingOwner, self.destination = name, destination
      self:resend()
      self.lastWorn, self.lastWornEnv, self.siblings = nil, nil, {}
      self.journal = {id = freshId(now, name, destination), next = 1, events = {}, destination = destination}
    end
    self.retentionFull, self.full, self.storage, self.retryAt = false, false, nil, nil
    self.saved, self.slotText, self.scanAt = false, nil, nil
    if not name then return end
    self.migrateAt = not migrate(name, destination) and now + M.STORE_RETRY or nil
    local count = scan(now)
    if not count then
      self.storage, self.retryAt = "storage unreadable; retrying", now + M.STORE_RETRY
      return
    end
    if not room(count) then
      -- New observations remain in memory; the journals on disk stay. Room may come (a journal
      -- acknowledged, a list that failed to read): look again later.
      self.retentionFull, self.retryAt = true, now + M.PERIOD
      return
    end
    self.journal.owner = name
    self:save(now)
  end
  -- The binding's journal is full: once room is confirmed, seal it so it drains like an earlier
  -- session's immutable slot, and start a fresh one in its place. False when it can't.
  local function rotate(now)
    local journal = self.journal
    if not journal.owner then return false end
    local priorText = self.slotText
    self:save(now)
    if not self.saved or not room(scan(now)) then return false end
    journal.sealed = true
    self:save(now)
    if not self.saved then
      -- Only keep appending if storage still holds the unsealed version; otherwise detach it so
      -- nothing appends to a slot that may already be sealed on disk.
      local status, stored = readSlot(store, journal.id)
      if status == "ok" and not stored.sealed then
        journal.sealed = nil
        self.slotText = priorText
      else
        self.siblings[#self.siblings + 1] = {journal = journal, text = self.slotText}
        self.journal = {id = freshId(now, journal.owner, journal.destination), owner = journal.owner,
          destination = journal.destination, next = 1, events = {}}
        self.slotText, self.saved = nil, false
        return true
      end
      return false
    end
    self.siblings[#self.siblings + 1] = {journal = journal, text = self.slotText}
    self.journal = {id = freshId(now, journal.owner, journal.destination), owner = journal.owner,
      destination = journal.destination, next = 1, events = {}}
    self.slotText, self.saved = nil, false
    return true
  end
  -- Journals one worn item unless one of the binding's journals already lists it for that world:
  -- in this session's journal, a new one when that is full, else a side journal. False when
  -- there is nowhere to keep it.
  local function keep(id, name, env, now)
    if held(id, env) then return true end
    if #self.journal.events < M.JOURNAL or rotate(now) then
      push(self.journal, id, name, env)
      return true
    end
    if overflow(id, name, env) then return true end
    self.full = true
    return false
  end
  -- Journals items newly worn since the last read on the same world. One that couldn't be kept
  -- anywhere isn't counted as seen, so the next read tries it again.
  function self:note(rows, world, now)
    local worn = {}
    local env = cleanWorld(world)
    -- What was worn at the last read only counts for a read on the same world.
    local last = self.lastWorn and sameWorld(self.lastWornEnv, env) and self.lastWorn or nil
    local journal, before = self.journal, self.journal.next
    -- Slot order, so the same outfit always gets the same event numbers.
    for _, row in ipairs(rows) do
      local id, name = row[2], row[4]
      if not worn[id] and ((last and last[id]) or keep(id, name, env, now)) then worn[id] = true end
    end
    self.lastWorn, self.lastWornEnv = worn, env or "unknown"
    if self.journal ~= journal or self.journal.next ~= before then self:save(now) end
  end
  function self:readNow(now, world)
    self.readAt, self.promptAt = now, nil
    if world ~= nil then self.lastWorld = cleanWorld(world) end
    self:open(now)
    local worn, wornVia = M.container(M.WORN)
    local backpack, backpackVia = M.container(M.BACKPACK)
    local pouch, pouchVia = M.container(M.POUCH)
    -- The varbit list is found once per session; a failed search waits ten minutes to try again.
    if not self.beltVars then self.beltVars = beltCache end
    if not self.beltVars and (not self.beltTriedAt or now - self.beltTriedAt >= M.BELT_RETRY) then
      self.beltTriedAt = now
      self.beltVars = M.beltVars()
    end
    self.worn, self.backpack, self.pouch, self.toolbelt = worn, backpack, pouch, M.belt(self.beltVars)
    self.via = {worn = wornVia, backpack = backpackVia, pouch = pouchVia}
    if worn then self:note(worn, world ~= nil and world or self.lastWorld, now) end
    self.read = true
    self.state = (worn or backpack) and "read" or "unavailable"
  end
  function self:login(now, world)
    self:reset()
    self:readNow(now, world)
  end
  -- Inventory events fire for every container, so they only bring the next read forward.
  function self:inventory(now)
    if self.readAt then self.promptAt = self.promptAt or now + M.DELAY end
  end
  function self:tick(now, world)
    if world ~= nil then self.lastWorld = cleanWorld(world) end
    -- Storage that failed is tried again: a failed load reopens, a failed save writes again;
    -- then the old catalog and the binding's other journals, for the binding they were for.
    local function same()
      local name, destination = binding(store)
      return name and name == self.bindingOwner and destination == self.destination, name, destination
    end
    if self.retryAt and now >= self.retryAt and self.journal then
      if self.journal.owner then self:save(now) else self:open(now) end
    elseif self.migrateAt and now >= self.migrateAt and self.journal then
      local ok, name, destination = same()
      if ok then
        self.migrateAt = not migrate(name, destination) and now + M.STORE_RETRY or nil
        if not self.migrateAt then scan(now) end
      end
    end
    if self.scanAt and now >= self.scanAt and self.journal and same() then
      self.scanAt = nil
      scan(now)
    end
    if (self.promptAt and now >= self.promptAt) or (self.readAt and now - self.readAt >= M.PERIOD) then
      self:readNow(now, world ~= nil and world or self.lastWorld)
    end
  end
  -- The journal to send from: the binding's other journals still draining, then its side
  -- journals, then this session's own.
  local function current()
    for _, sibling in ipairs(self.siblings) do
      if #sibling.journal.events > 0 then return sibling.journal end
    end
    for _, extra in ipairs(self.extras) do
      if #extra.events > 0 and mine(extra) then return extra end
    end
    return self.journal
  end
  -- The items field for the next report and a key naming its content, or nil when the picker
  -- has this reading and journal. extras.pouch, extras.toolbelt and extras.world add those
  -- fields, for a picker that accepts them. The snapshot names exactly the containers sent and
  -- the world setting they were read under.
  -- Steps: re-read if the key or character changed; the binding's other journals, then side
  -- journals, go before this session's own; nothing when the picker's acknowledgement already
  -- covers this snapshot and every journal event; nothing when the same content went less than
  -- RESEND seconds ago; else every journal event past the acknowledged one, trimmed to fit
  -- MAX_BYTES. main.lua calls sent(key) once the report has actually gone.
  function self:pending(now, extras)
    if not self.read or (self.refusedUntil and now < self.refusedUntil) then return nil end
    local name, destination = binding(store)
    if name ~= self.bindingOwner or destination ~= self.destination then self:readNow(now, self.lastWorld) end
    -- A mismatched/unreadable binding never uploads even its memory-only journal.
    if not self.bindingOwner then return nil end
    extras = extras or {}
    local env = self.lastWorld or "unknown"
    local function content(belt)
      local list = {self.worn or json.null, self.backpack or json.null}
      if extras.pouch then list[#list + 1] = self.pouch or json.null end
      if extras.toolbelt then list[#list + 1] = belt or json.null end
      return hex16(env .. ":" .. json.encode(list))
    end
    self.snapshot = content(self.toolbelt)
    local journal, acked = current(), self.acked
    local offer = journal.events
    local last = offer[#offer] and offer[#offer][1] or 0
    -- The last journal event the picker holds, 0 when it holds none from this journal.
    local ackedEvent = acked and type(acked.journal) == "table" and acked.journal.id == journal.id
      and math.tointeger(acked.journal.event) or 0
    if acked and acked.snapshot == self.snapshot and last <= ackedEvent then return nil end
    -- The same content again waits a minute, so a picker that keeps not acknowledging isn't
    -- flooded. A partial acknowledgement changes the key, so the rest goes at once.
    local function keyFor() return self.snapshot .. ":" .. journal.id .. ":" .. last .. ":" .. ackedEvent end
    local key = keyFor()
    if key == self.sentKey and now - self.sentAt < M.RESEND then return nil end
    local events = json.array()
    for _, event in ipairs(offer) do
      if event[1] > ackedEvent then
        events[#events + 1] = extras.world and event[4]
          and json.array({event[1], event[2], event[3], event[4]})
          or json.array({event[1], event[2], event[3]})
      end
    end
    local items = {snapshot = self.snapshot,
      worn = self.worn or json.null, backpack = self.backpack or json.null,
      journal = {id = journal.id, events = events}}
    if extras.pouch then items.pouch = self.pouch or json.null end
    if extras.toolbelt then items.toolbelt = self.toolbelt or json.null end
    -- Reports stop at 16 KB. The newest journal events wait for a later report, then the tool
    -- belt goes as unreadable; containers that alone are too big are held, with a diagnostic.
    while #events > 0 and #json.encode(items) > M.MAX_BYTES do events[#events] = nil end
    if #json.encode(items) > M.MAX_BYTES and extras.toolbelt and self.toolbelt then
      items.toolbelt = json.null
      self.snapshot = content(nil)
      items.snapshot = self.snapshot
      key = keyFor()
      if acked and acked.snapshot == self.snapshot and last <= ackedEvent then return nil end
      if key == self.sentKey and now - self.sentAt < M.RESEND then return nil end
    end
    if #json.encode(items) > M.MAX_BYTES then
      self.state = "too large to send; held"
      return nil
    end
    self.offered = {key = key, id = journal.id, event = events[#events] and events[#events][1] or 0}
    return items, key
  end
  function self:sent(key, now)
    self.sentKey, self.sentAt = key, now
    if self.offered and self.offered.key == key then self.delivered = self.offered end
  end
  -- Another journal of the binding that the picker now holds entirely leaves storage only if it
  -- is sealed (immutable). An active unsealed slot may still be appended to by its owning session,
  -- so it is kept in self.siblings (with no pending events until new ones appear) and never
  -- deleted by another client. True once it is retired.
  local function settle(sibling, acked)
    local id = sibling.journal.id
    local status, stored, text = readSlot(store, id)
    if status == "ok" and text ~= sibling.text then
      local rest = {}
      for _, row in ipairs(stored.events) do
        if row[1] > acked then rest[#rest + 1] = row end
      end
      stored.events = rest
      sibling.journal, sibling.text = stored, text
      if #rest > 0 then return false end
    end
    if status == "absent" then return retire(id, sibling.text) end
    if status == "ok" and stored.sealed then return retire(id, sibling.text) end
    return false
  end
  -- The picker's status names the last reading and journal event it holds; events it holds leave
  -- the journal. Another journal of the binding goes once it is empty, and so does an emptied
  -- side journal.
  function self:sync(status, now)
    if type(status) ~= "table" then return end
    local name, destination = binding(store)
    if not name or name ~= self.bindingOwner or destination ~= self.destination then return end
    local held = status.items
    if type(held) ~= "table" then
      self.acked = nil
      return
    end
    -- Only discard a prefix actually included in a sent report for this destination.
    local delivered = self.delivered
    local ack = type(held.journal) == "table" and held.journal
    local event = ack and delivered and ack.id == delivered.id and math.tointeger(ack.event)
    event = event and math.min(event, delivered.event)
    self.acked = {snapshot = held.snapshot, journal = event and {id = ack.id, event = event} or nil}
    if held.snapshot == self.snapshot then self.state = "sent" end
    if not event then return end
    local journal, kind
    for i, sibling in ipairs(self.siblings) do
      if sibling.journal.id == ack.id then journal, kind = sibling.journal, -i end
    end
    if not journal and self.journal and ack.id == self.journal.id then
      journal, kind = self.journal, "own"
    elseif not journal then
      for i, extra in ipairs(self.extras) do
        if extra.id == ack.id and mine(extra) then journal, kind = extra, i end
      end
    end
    if not journal then return end
    local kept = {}
    for _, row in ipairs(journal.events) do
      if row[1] > event then kept[#kept + 1] = row end
    end
    if #kept == #journal.events then return end
    journal.events = kept
    self.full = false
    if kind == "own" then
      self:save(now)
    elseif kind < 0 then
      if #kept == 0 and settle(self.siblings[-kind], event) then table.remove(self.siblings, -kind) end
    elseif #kept == 0 then
      table.remove(self.extras, kind)
    end
  end
  function self:refused(now)
    self.refusedUntil = now + M.REFUSED
    self.sentKey = nil
    self.state = "refused by picker"
  end
  function self:describe()
    local function count(rows, via) return rows and (#rows .. " via " .. tostring(via)) or "unreadable" end
    local journal = self.journal
    local waiting, draining = 0, 0
    for _, extra in ipairs(self.extras) do
      if mine(extra) then waiting = waiting + #extra.events end
    end
    for _, sibling in ipairs(self.siblings) do draining = draining + #sibling.journal.events end
    return self.state .. "; worn=" .. count(self.worn, self.via.worn)
      .. "; backpack=" .. count(self.backpack, self.via.backpack)
      .. "; pouch=" .. (self.pouch and (M.coins(self.pouch) .. " coins") or "unreadable")
      .. "; belt=" .. (self.toolbelt and #self.toolbelt or "unreadable")
      .. "; journal=" .. (journal and (#journal.events
        .. (journal.owner and (self.saved == false and " (not saved)" or "") or " (memory only)")) or "-")
      .. (waiting > 0 and ("; held in memory=" .. waiting) or "")
      .. (draining > 0 and ("; earlier journals draining=" .. draining) or "")
      .. (self.storage and ("; storage: " .. self.storage) or "")
      .. (self.full and "; journal full" or "")
      .. (self.retentionFull and "; journal storage full; pending journals kept" or "")
  end
  self:reset()
  return self
end
return M
