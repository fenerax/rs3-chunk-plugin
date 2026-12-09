-- Worn, backpack and coin pouch items, and tool belt tools, for the picker's item evidence
-- review. Only this character's own containers: slot, numeric item id, count and the game's
-- name. The picker matches ids only.
-- The container names are undocumented, so each read tries likely names in config.Inv and id.Inv,
-- then the classic numeric ids below. A container that can't be read is sent as null, never as
-- empty, so a hiccup never looks like having nothing.
-- Worn items also go into bounded journals kept in PersistentDB per character and destination, so
-- something worn while the picker wasn't listening still reaches it. Events leave the journal
-- once the picker's status acknowledges them.
-- Storage: each binding (character + destination) has its own key, itemJournal.<B>, so two game
-- clients on one PC (two characters) never rewrite each other's journal. A per-session writer
-- id in the slot fences two sessions of one binding: a session that finds someone else's write
-- since its own never overwrites it. itemJournals lists the bindings on disk, only to keep the
-- eight-journal cap; itemJournal.<B>.old holds a journal migrated from the old single-key
-- catalog (itemJournal) until the picker has it.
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
        found[#found + 1] = {name = name, key = key, variable = variable}
      end
    end
  end)
  if not ok or #found == 0 then return nil end
  table.sort(found, function(a, b) return a.name < b.name end)
  beltCache = found
  return found
end
-- Rows are [name, value] for tools with a value from 1 to 1000, sorted by name; nil when any
-- value can't be read. Each read looks the var up again, in case the objects don't update.
function M.belt(vars)
  if not vars then return nil end
  local rows, seen = json.array(), {}
  local ok = pcall(function()
    for _, entry in ipairs(vars) do
      local variable = get(var.VarPlayer, entry.key) or entry.variable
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
  local ok, keyOwner = store:read("keyOwner", "String")
  local readKey, key = store:read("personalKey", "String")
  local readServer, server = store:read("server", "String")
  if name and #name <= 80 and ok and keyOwner == name and readKey and type(key) == "string"
      and key ~= "" and #key <= 1024 and readServer then
    server = server or store:server()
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
  return {id = value.id:lower(), owner = value.owner, destination = destination, next = nextEvent, events = events}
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
M.SLOT_VERSION = 3
-- One binding's slot: the journal plus the writer that last saved it.
local function encodedSlot(journal, writer)
  return json.encode({version = M.SLOT_VERSION, writer = writer, id = journal.id, owner = journal.owner,
    destination = journal.destination, next = journal.next, events = eventRows(journal)})
end
-- Reads a slot. Returns "absent", "unreadable", "foreign" (another format or binding: never
-- overwritten) or "ok" with the journal and its writer.
local function readSlot(store, key, name, destination)
  local readable, text = store:read(key, "String")
  if not readable then return "unreadable" end
  if text == nil then return "absent" end
  if type(text) ~= "string" or #text > M.STORE_BYTES then return "foreign" end
  local ok, value = pcall(json.decode, text)
  if not ok or type(value) ~= "table" or value.version ~= M.SLOT_VERSION
    or type(value.writer) ~= "string" or not value.writer:match("^%x+$") then return "foreign" end
  local valid, journal = pcall(parse, text, name)
  if not valid or not journal or journal.destination ~= destination then return "foreign" end
  return "ok", journal, value.writer
end
-- The binding's slot name: 16 hex digits of SHA-256 over the owner and destination.
function M.slotKey(name, destination)
  return M.KEY .. "." .. sha256.hex(name .. "\n" .. destination):sub(1, 16)
end
-- The per-binding id inside a slot key, as the index lists it.
local function slotId(key) return key:sub(#M.KEY + 2) end
function M.new(store)
  local self = {}
  -- This session's writer id: different in every session, so a slot written by someone else
  -- since this session last looked is never overwritten.
  nextJournalSeed = nextJournalSeed + 1
  self.writer = hex16(tostring(self) .. "|" .. tostring({}) .. "|" .. tostring(nextJournalSeed) .. "|"
    .. tostring(os and type(os.time) == "function" and select(2, pcall(os.time)) or "") .. "|"
    .. tostring(os and type(os.clock) == "function" and select(2, pcall(os.clock)) or "") .. "|"
    .. tostring(math.random and math.random() or 0))
  function self:reset()
    -- The last reading: container rows (nil when unreadable), which name found each, and the
    -- snapshot name covering what was sent.
    self.worn = nil
    self.backpack = nil
    self.pouch = nil
    self.toolbelt = nil
    self.snapshot = nil
    self.via = {}
    self.read = false
    -- Tool belt varbits (shared by the session once found), and when the search last ran.
    self.beltVars = nil
    self.beltTriedAt = nil
    -- The worn-item journal: ids worn at the last read, this binding's journal and slot, a
    -- migrated journal still draining, and whether the last save stuck.
    self.lastWorn = nil
    self.journal = nil
    self.slot = nil
    self.slotWriter = nil
    self.drain = nil
    self.saved = nil
    self.full = false
    self.retentionFull = false
    self.storage = nil       -- why the journal is memory-only or not saved, for diagnostics
    self.retryAt = nil       -- when to try storage again after a failed read or write
    self.migrateAt = nil     -- when to try the old catalog again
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
  -- Keeps the binding listed for the eight-journal cap. The list only counts slots; a lost
  -- entry never loses a journal, which is found by its binding's key.
  local function index(add, remove)
    local readable, text = store:read(M.INDEX, "String")
    if not readable then return false end
    local list, present = {}, false
    if text ~= nil then
      local ok, value = pcall(json.decode, text)
      if not ok or type(value) ~= "table" then return false end
      for _, entry in ipairs(value) do
        if type(entry) == "string" and entry:match("^%x+$") and #entry == 16 and entry ~= remove then
          if entry == add then present = true end
          list[#list + 1] = entry
        end
      end
    end
    if add and present then return true end
    if add then list[#list + 1] = add end
    if #list == 0 then return store:delete(M.INDEX) end
    return wrote(M.INDEX, json.encode(json.array(list)))
  end
  -- Saves this binding's journal to its slot. Before writing, the slot is read: one written by
  -- another session since this one last looked is taken over instead of overwritten (its events
  -- keep their numbers; this session's unsaved ones are seen again at the next read).
  function self:save(now)
    local journal = self.journal
    if not journal or not journal.owner or not self.slot then return end
    local status, stored, writer = readSlot(store, self.slot, journal.owner, journal.destination)
    if status == "unreadable" or status == "foreign" then
      self.saved = false
      self.storage = status == "foreign" and "slot in another format" or "storage unreadable; retrying"
      self.retryAt = (now or self.readAt or 0) + M.STORE_RETRY
      return
    end
    if status == "ok" and writer ~= self.writer and writer ~= self.slotWriter then
      self.journal, self.slotWriter, self.lastWorn = stored, writer, nil
      journal = stored
      self.storage = "taken over from another session"
    end
    local text = encodedSlot(journal, self.writer)
    if #text > M.STORE_BYTES // M.MAX_JOURNALS then self.saved, self.retentionFull = false, true; return end
    self.saved = wrote(self.slot, text)
    if self.saved then
      self.slotWriter, self.retryAt = self.writer, nil
      if self.storage == "storage unreadable; retrying" then self.storage = nil end
    else
      self.storage = "save failed; retrying"
      self.retryAt = (now or self.readAt or 0) + M.STORE_RETRY
    end
  end
  local function freshId(now, name, destination)
    local taken = {}
    if self.journal and self.journal.id then taken[self.journal.id] = true end
    local wall = os and type(os.time) == "function" and select(2, pcall(os.time)) or ""
    local clk = os and type(os.clock) == "function" and select(2, pcall(os.clock)) or ""
    local candidate
    repeat
      nextJournalSeed = nextJournalSeed + 1
      candidate = hex16(tostring(now) .. "|" .. tostring(wall) .. "|" .. tostring(clk) .. "|"
        .. tostring(nextJournalSeed) .. "|" .. tostring(name) .. "|" .. tostring(destination) .. "|"
        .. self.writer .. "|" .. tostring(math.random and math.random() or 0) .. "|"
        .. tostring(self.journal and self.journal.id))
    until not taken[candidate]
    return candidate
  end
  -- Moves this binding's journal out of the old single-key catalog. The new slot is written and
  -- verified first; only then is the catalog rewritten without it (or deleted once empty).
  -- A journal whose id this binding already holds was moved before: it just leaves the catalog.
  -- A catalog in an unknown format is never touched. Returns false when storage failed and the
  -- move should be tried again later.
  local function migrate(name, destination)
    local readable, text = store:read(M.KEY, "String")
    if not readable then return false end
    if text == nil then return true end
    local journals, version = legacy(text)
    if not journals then return true end
    local mine, rest = nil, {}
    for _, journal in ipairs(journals) do
      if not mine and journal.owner == name and (journal.destination == destination or journal.destination == nil) then
        mine = journal
      else
        rest[#rest + 1] = journal
      end
    end
    if not mine then return true end
    mine.destination = destination
    local held = (self.journal and self.journal.id == mine.id) or (self.drain and self.drain.id == mine.id)
    if not held then
      if not self.journal then
        -- No slot yet: the old journal becomes this binding's own, keeping its id and numbers.
        local savedText = encodedSlot(mine, self.writer)
        if not wrote(self.slot, savedText) then return false end
        self.journal, self.slotWriter = mine, self.writer
      elseif #mine.events > 0 then
        -- The slot already holds another journal: the old one drains first under its own id.
        local oldKey = self.slot .. ".old"
        local status, stored = readSlot(store, oldKey, name, destination)
        if status == "unreadable" or status == "foreign" then return false end
        if status == "ok" and stored.id ~= mine.id then return false end
        if status ~= "ok" and not wrote(oldKey, encodedSlot(mine, self.writer)) then return false end
        self.drain = status == "ok" and stored or mine
      end
    end
    -- Version 1 held one journal, now moved; a version 2 catalog keeps the others.
    if version == 1 or #rest == 0 then return store:delete(M.KEY) end
    return wrote(M.KEY, encodedLegacy(rest))
  end
  -- Room for a new binding's slot: at most MAX_JOURNALS bindings with journals on disk, counting
  -- any still in the old catalog. Listed slots that are gone or empty make room: only empty,
  -- acknowledged journals are ever removed, never pending ones.
  local function room(own)
    local readable, text = store:read(M.INDEX, "String")
    if not readable then return false end
    local ok, list = pcall(json.decode, text or "[]")
    if not ok or type(list) ~= "table" then return false end
    local count = 0
    local readLegacy, legacyText = store:read(M.KEY, "String")
    local old = readLegacy and legacyText and legacy(legacyText)
    if old then count = #old end
    for _, entry in ipairs(list) do
      if type(entry) == "string" and entry ~= own then
        local key = M.KEY .. "." .. entry
        local readSlotText, slotText = store:read(key, "String")
        local okValue, value = pcall(json.decode, slotText or "")
        if readSlotText and slotText == nil then
          index(nil, entry)
        elseif readSlotText and okValue and type(value) == "table" and value.version == M.SLOT_VERSION
            and type(value.events) == "table" and #value.events == 0 and store:delete(key) then
          index(nil, entry)
        else
          count = count + 1
        end
      end
    end
    return count < M.MAX_JOURNALS
  end
  -- Loads this binding's journal, or starts a new one with a fresh id. A journal that can't be
  -- read stays in memory only, so it never overwrites one that might still be there; storage is
  -- tried again STORE_RETRY seconds later, and memory-only events then join the stored journal.
  function self:open(now)
    local name, destination = binding(store)
    local same = self.journal and self.bindingOwner == name and self.destination == destination
    local retry = same and not self.journal.owner and self.retryAt and now >= self.retryAt
    if same and not retry then return end
    local memory = retry and self.journal or nil
    if not memory then
      self.bindingOwner, self.destination = name, destination
      self:resend()
      self.lastWorn = nil
    end
    self.journal, self.slot, self.slotWriter, self.drain = nil, nil, nil, nil
    self.retentionFull, self.full, self.storage, self.retryAt, self.saved = false, false, nil, nil, nil
    local function memoryOnly(why)
      self.journal = memory or {id = freshId(now, name, destination), next = 1, events = {}, destination = destination}
      self.journal.owner = nil
      self.saved, self.storage = false, why
    end
    if not name then return memoryOnly(nil) end
    self.slot = M.slotKey(name, destination)
    local status, stored, writer = readSlot(store, self.slot, name, destination)
    if status == "unreadable" then
      self.retryAt = now + M.STORE_RETRY
      return memoryOnly("storage unreadable; retrying")
    end
    if status == "foreign" then return memoryOnly("slot in another format") end
    if status == "ok" then self.journal, self.slotWriter = stored, writer end
    self.migrateAt = not migrate(name, destination) and now + M.STORE_RETRY or nil
    if not self.journal then
      if not room(slotId(self.slot)) then
        memoryOnly(nil)
        self.retentionFull = true -- new observations remain in memory; old journals stay on disk
        return
      end
      self.journal = {id = freshId(now, name, destination), owner = name, destination = destination,
        next = 1, events = {}}
      self:save(now)
    end
    if not self.drain then
      local oldStatus, old = readSlot(store, self.slot .. ".old", name, destination)
      if oldStatus == "ok" and #old.events > 0 then self.drain = old end
    end
    index(slotId(self.slot))
    -- Items noticed while storage was unreadable join the stored journal under its own numbers.
    if memory and self.journal.owner then
      local added = false
      for _, event in ipairs(memory.events) do
        if self:append(event[2], event[3], event[4]) then added = true end
      end
      if added then self:save(now) end
    end
  end
  -- Adds one worn item to this binding's journal unless it is already listed.
  function self:append(id, name, env)
    local journal = self.journal
    for _, event in ipairs(journal.events) do
      if event[2] == id then return false end
    end
    if #journal.events >= M.JOURNAL then
      self.full = true
      return false
    end
    journal.events[#journal.events + 1] = env and {journal.next, id, name, env} or {journal.next, id, name}
    journal.next = journal.next + 1
    return true
  end
  -- Journals items newly worn since the last read that aren't already listed.
  function self:note(rows, world, now)
    local worn, changed = {}, false
    local env = cleanWorld(world)
    -- Slot order, so the same outfit always gets the same event numbers.
    for _, row in ipairs(rows) do
      local id, name = row[2], row[4]
      if not worn[id] and not (self.lastWorn and self.lastWorn[id]) then
        if self:append(id, name, env) then changed = true end
      end
      worn[id] = true
    end
    self.lastWorn = worn
    if changed then self:save(now) end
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
    -- Storage that failed is tried again: a failed load reopens, a failed save writes again.
    if self.retryAt and now >= self.retryAt and self.journal then
      if self.journal.owner then self:save(now) else self:open(now) end
    elseif self.migrateAt and now >= self.migrateAt and self.bindingOwner and self.slot then
      local name, destination = binding(store)
      if name == self.bindingOwner and destination == self.destination then
        self.migrateAt = not migrate(name, destination) and now + M.STORE_RETRY or nil
      end
    end
    if (self.promptAt and now >= self.promptAt) or (self.readAt and now - self.readAt >= M.PERIOD) then
      self:readNow(now, world ~= nil and world or self.lastWorld)
    end
  end
  -- The items field for the next report and a key naming its content, or nil when the picker
  -- has this reading and journal. extras.pouch, extras.toolbelt and extras.world add those
  -- fields, for a picker that accepts them. The snapshot names exactly the containers sent and
  -- the world setting they were read under.
  -- Steps: re-read if the key or character changed; a migrated journal still draining goes
  -- before this binding's own; nothing when the picker's acknowledgement already covers this
  -- snapshot and every journal event; nothing when the same content went less than RESEND
  -- seconds ago; else every journal event past the acknowledged one, trimmed to fit MAX_BYTES.
  -- main.lua calls sent(key) once the report has actually gone.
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
    local journal, acked = self.journal, self.acked
    if self.drain and #self.drain.events > 0 then journal = self.drain end
    local last = journal.events[#journal.events] and journal.events[#journal.events][1] or 0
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
    for _, event in ipairs(journal.events) do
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
  -- The picker's status names the last reading and journal event it holds; events it holds leave
  -- the journal. A migrated journal's slot goes once it is empty.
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
    local journal = self.journal
    local draining = self.drain ~= nil and ack.id == self.drain.id
    if draining then journal = self.drain end
    if not journal or ack.id ~= journal.id then return end
    local kept = {}
    for _, row in ipairs(journal.events) do
      if row[1] > event then kept[#kept + 1] = row end
    end
    if #kept == #journal.events then return end
    journal.events = kept
    if draining then
      local oldKey = self.slot .. ".old"
      if #kept == 0 then
        if store:delete(oldKey) then self.drain = nil end
      else
        wrote(oldKey, encodedSlot(journal, self.writer))
      end
      return
    end
    self.full = false
    self:save(now)
  end
  function self:refused(now)
    self.refusedUntil = now + M.REFUSED
    self.sentKey = nil
    self.state = "refused by picker"
  end
  function self:describe()
    local function count(rows, via) return rows and (#rows .. " via " .. tostring(via)) or "unreadable" end
    local journal = self.journal
    return self.state .. "; worn=" .. count(self.worn, self.via.worn)
      .. "; backpack=" .. count(self.backpack, self.via.backpack)
      .. "; pouch=" .. (self.pouch and (M.coins(self.pouch) .. " coins") or "unreadable")
      .. "; belt=" .. (self.toolbelt and #self.toolbelt or "unreadable")
      .. "; journal=" .. (journal and (#journal.events
        .. (journal.owner and (self.saved == false and " (not saved)" or "") or " (memory only)")) or "-")
      .. (self.drain and ("; migrated journal draining=" .. #self.drain.events) or "")
      .. (self.storage and ("; storage: " .. self.storage) or "")
      .. (self.full and "; journal full" or "")
      .. (self.retentionFull and "; journal storage full; pending journals kept" or "")
  end
  self:reset()
  return self
end
return M
