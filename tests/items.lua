-- Runner sets package.path to the plugin directory before loading this file.
local items = require("items")
local json = require("json")
local sha256 = require("sha256")
local function eq(actual, expected, why)
  assert(actual == expected, (why or "") .. ": " .. tostring(actual) .. " ~= " .. tostring(expected))
end
-- PersistentDB mock: strings stop at a NUL, as in the game. broken[key] makes calls on it throw;
-- unwritable[key] only its writes.
local values, broken, unwritable = {}, {}, {}
local db = {CheckExists = function(_, k) if broken[k] then error("storage") end return values[k] ~= nil end,
  Delete = function(_, k) if broken[k] then error("storage") end values[k] = nil end}
for _, kind in ipairs({"Bool", "Int", "String"}) do
  db["Get" .. kind] = function(_, k) if broken[k] then error("storage") end return values[k] end
  db["Set" .. kind] = function(_, k, v) if broken[k] or unwritable[k] then error("storage") end
    if type(v) == "string" then v = v:match("^[^\0]*") end
    values[k] = v; return true end
end
local store = require("store").new(db)
local who = "Alpha"
Player = {GetEntity = function() return {displayName = who, isValid = true} end}
values.keyOwner = "Alpha"
values.personalKey = "synthetic-alpha-key"
values.server = "scratch"
local function as(name, keyText) who, values.keyOwner, values.personalKey = name, name, keyText end
-- Each binding (character + server and key) has its own destination; each session its own
-- journal, under itemJournal.<journal id>.
local function destination() return sha256.hex(json.encode(json.array({values.server, values.personalKey}))) end
local tracker
local function slotName(session) return items.slotKey((session or tracker).journal.id) end
local function savedJournal(session)
  local text = values[slotName(session)]
  return text and json.decode(text)
end
-- The journal ids listed in itemJournals; list(id) adds one.
local function listing() return json.decode(values.itemJournals or "[]") end
local function list(id)
  local ids = listing(); ids[#ids + 1] = id
  values.itemJournals = json.encode(ids)
end
-- A journal's events as "number:item,...".
local function ids(journal)
  local out = {}
  for _, event in ipairs(journal.events) do out[#out + 1] = event[1] .. ":" .. event[2] end
  return table.concat(out, ",")
end
-- Every journal key in storage, as one comparable text.
local function journalKeys()
  local names = {}
  for k in pairs(values) do if k:find("^itemJournal") then names[#names + 1] = k end end
  table.sort(names)
  for i, k in ipairs(names) do names[i] = k .. "=" .. tostring(values[k]) end
  return table.concat(names, "\n")
end
local function clearJournals()
  for k in pairs(values) do if k:find("^itemJournal") then values[k] = nil end end
end
-- Fills `n` listed slots with values this version can't read: they count toward the budget.
local function fill(n)
  for i = 1, n do
    local id = string.format("f00000000000%04x", i)
    values[items.slotKey(id)] = "not json"; list(id)
  end
end
eq(sha256.hex(""), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", "SHA-256 empty")
eq(sha256.hex("abc"), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", "SHA-256 abc")
eq(sha256.hex("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"),
  "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1", "SHA-256 multiple blocks")
-- Containers by numeric id; config.Inv names are absent unless a test adds them.
local invs = {}
local function slot(id, name, count) return {obj = {id = id, name = name}, count = count or 1} end
local function inv(slots, total)
  return {slotCount = total or #slots, isValid = true, GetSlot = function(_, i) return slots[i] end}
end
config = {Inv = {}}
Inventory = {Find = function(which) return invs[which] end}

-- Rows are [slot from 0, id, count, name]; empty slots, id -1 and bad counts are skipped.
invs[93] = inv({slot(857, "Yew shortbow"), false, slot(-1, "", 0), slot(995, "Coins", 12345678901),
  slot(1205, "Tab\tname\0cut"), {obj = 1351, count = 1}, slot(4587, nil, 2.0), slot(30, "Zero", 0)})
local rows, via = items.container(items.BACKPACK)
eq(via, 93, "falls back to the classic id"); eq(#rows, 5, "backpack rows")
eq(json.encode(rows[1]), '[0,857,1,"Yew shortbow"]', "row shape")
eq(rows[2][1], 3, "slots count from 0"); eq(rows[2][3], 2147483647, "counts are capped")
eq(rows[3][4], "Tab name cut", "control characters"); eq(rows[4][4], "Item 1351", "a bare id gets a placeholder name")
eq(rows[5][3], 2, "integral float counts")
config.Inv.INV = "named"; invs.named = inv({slot(1, "Named")}); eq(select(2, items.container(items.BACKPACK)), "INV", "names first")
config.Inv.INV = nil
-- Unreadable is nil, never an empty list.
eq(items.container({94}), nil, "absent container")
invs[94] = inv({}); eq(#items.container({94}), 0, "empty but readable")
invs[94] = {slotCount = 2, isValid = false, GetSlot = function() end}; eq(items.container({94}), nil, "invalid container")
invs[94] = inv({slot(1, "One"), setmetatable({}, {__index = function() error("no access") end})}); eq(items.container({94}), nil, "throwing slot")
local far = {}; for i = 1, 70 do far[i] = false end; far[65] = slot(5, "Far")
invs[94] = inv(far); eq(items.container({94}), nil, "an item past slot 64 makes the read unavailable")
far[65] = false; eq(#items.container({94}), 0, "empty slots past 64 are fine")
Inventory = nil; eq(items.container({94}), nil, "no Inventory API")
Inventory = {Find = function(which) return invs[which] end}


-- First read: the journal starts, worn items become events and the payload names both containers.
invs[93] = inv({slot(857, "Yew shortbow")})
invs[94] = inv({slot(34830, "Gud raider chainbody"), slot(1205, "Adamant dagger")})
tracker = items.new(store)
eq(tracker:pending(0), nil, "nothing before a read")
tracker:login(0)
local body, key = tracker:pending(0)
eq(#body.snapshot, 16, "snapshot"); eq(#body.worn, 2); eq(#body.backpack, 1)
eq(#body.journal.id, 16, "journal id"); eq(#body.journal.events, 2, "worn items journalled")
local saved = savedJournal()
eq(saved.owner, "Alpha"); eq(saved.next, 3); eq(saved.id, body.journal.id); eq(saved.version, 4)
eq(saved.destination, destination()); eq(saved.writer, nil, "no writer: only its own session writes it")
eq(values.itemJournal, nil, "nothing in the old single key")
eq(json.encode(listing()), json.encode({body.journal.id}), "journal listed")
local encoded = json.encode(body)
assert(encoded:find('"journal":{"events":%[%[1,'), encoded)
-- The same content waits a minute while the picker hasn't acknowledged it.
tracker:sent(key, 0)
eq(tracker:pending(30), nil, "no flood"); assert(tracker:pending(61), "then again")
-- The acknowledgement drops held events and stops resending.
tracker:sync({items = {snapshot = body.snapshot, journal = {id = body.journal.id, event = 1}}}, 61)
eq(#savedJournal().events, 1, "event 1 dropped")
body = tracker:pending(62); eq(#body.journal.events, 1, "event 2 still offered"); eq(body.journal.events[1][1], 2)
tracker:sync({items = {snapshot = body.snapshot, journal = {id = body.journal.id, event = 2}}}, 62)
eq(tracker:pending(63), nil, "all acknowledged")
-- An ack for another journal id drops nothing.
tracker:tick(63)
invs[94] = inv({slot(1205, "Adamant dagger"), slot(34828, "Gud raider shield")})
tracker:inventory(64); tracker:tick(65); eq(tracker:pending(65), nil, "reads wait for the delay")
tracker:tick(66); body, key = tracker:pending(66); assert(body, "a change is offered"); tracker:sent(key, 66)
eq(#body.journal.events, 1); eq(body.journal.events[1][2], 34828, "only the newly worn item")
tracker:sync({items = {snapshot = body.snapshot, journal = {id = "ffffffffffffffff", event = 9}}}, 66)
eq(#savedJournal().events, 1, "foreign ack ignored")
-- A picker restart forgets everything; the plugin offers the reading again.
tracker:sync({items = {snapshot = body.snapshot, journal = {id = body.journal.id, event = 3}}}, 67)
eq(tracker:pending(67), nil); tracker:sync({state = "locked"}, 68); assert(tracker:pending(68), "resent after restart")
-- A refusal waits half an hour.
tracker:refused(68); eq(tracker:pending(1000), nil); assert(tracker:pending(68 + 1801))

-- A new session starts a journal of its own; after the last session ends (reset/logout), its
-- emptied journal is deleted and unlisted.
invs[94] = inv({slot(34828, "Gud raider shield"), slot(34832, "Gud raider axe")})
local id = savedJournal().id
tracker:reset()
eq(values[items.slotKey(id)], nil, "the emptied journal is deleted on logout")
tracker = items.new(store); tracker:login(100)
body = tracker:pending(100); assert(body.journal.id ~= id, "a journal of its own")
eq(values[items.slotKey(id)], nil, "the emptied journal stays gone")
eq(json.encode(listing()), json.encode({body.journal.id}), "and unlisted")
eq(ids(body.journal), "1:34828,2:34832", "numbered in the new journal")
id = body.journal.id

-- An unreadable container is null, and a different reading.
local before = body.snapshot
invs[93] = nil; tracker:readNow(101); body = tracker:pending(101)
eq(body.backpack, json.null); assert(json.encode(body):find('"backpack":null')); assert(body.snapshot ~= before)
invs[93] = inv({}); tracker:readNow(102); assert(tracker:pending(102).snapshot ~= body.snapshot, "empty differs from unreadable")

-- Only the key's character journals. Another character leaves the journals untouched.
local stored = journalKeys()
who = "Bravo"; tracker = items.new(store); tracker:login(200)
eq(journalKeys(), stored, "another character leaves the journal alone")
assert(tracker:describe():find("memory only"), tracker:describe())
eq(tracker:pending(200), nil, "another character cannot upload even a memory journal")
-- A second legitimate key gets its own journal while Alpha's brief wearing stays pending.
values.keyOwner, values.personalKey = "Bravo", "synthetic-bravo-key"
invs[94] = inv({slot(2222, "Bravo boots")}); tracker:readNow(201)
saved = savedJournal(); eq(saved.owner, "Bravo"); assert(saved.id ~= id, "new journal id")
eq(#listing(), 2, "both legitimate destinations retained")
assert(values[items.slotKey(id)], "Alpha's journal untouched by Bravo's save")
body, key = tracker:pending(201); tracker:sent(key, 201)
eq(#body.journal.events, 1); eq(body.journal.events[1][2], 2222, "no Alpha items under Bravo key")
local bravoId = body.journal.id
-- A late Alpha ack cannot remove Bravo events.
tracker:sync({items = {journal = {id = id, event = 99}}}, 202)
eq(#savedJournal().events, 1, "foreign destination ack ignored")
tracker:sync({items = {snapshot = body.snapshot, journal = {id = bravoId, event = 1}}}, 202)
eq(#savedJournal().events, 0, "only Bravo delivered prefix removed")
as("Alpha", "synthetic-alpha-key")
invs[94] = inv({}) -- Alpha no longer wears the items; only the earlier journal observes them.
tracker = items.new(store); tracker:login(203)
body = tracker:pending(203); eq(body.journal.id, id, "the earlier session's journal drains first")
eq(#body.journal.events, 2, "Alpha pending observations survive")
eq(body.journal.events[2][2], 34832, "briefly worn axe still offered")
-- Changing just the key, or just the server, also selects an independent journal immediately.
local alphaPending = values[items.slotKey(id)]
values.personalKey = "synthetic-alpha-second-key"
tracker:sync({items = {journal = {id = id, event = 99}}}, 204)
values.personalKey = "synthetic-alpha-key"
eq(values[items.slotKey(id)], alphaPending, "late ack after key change cannot remove old events")
values.personalKey = "synthetic-alpha-second-key"
body = tracker:pending(204); assert(body.journal.id ~= id); eq(#body.journal.events, 0, "old events cannot use a new key")
values.server = "home"; body = tracker:pending(205); eq(#body.journal.events, 0, "server has its own destination")
values.server, values.personalKey = "scratch", "synthetic-alpha-key"
body = tracker:pending(206); eq(values[items.slotKey(id)], alphaPending, "key and server switches preserve pending journal")
eq(body.journal.id, id)
-- A journal that can't be read is never rewritten or deleted, and is read again later.
local alphaSlot = items.slotKey(id); stored = values[alphaSlot]; broken[alphaSlot] = true
invs[94] = inv({slot(7777, "Memory ring")})
tracker = items.new(store); tracker:login(300)
eq(values[alphaSlot], stored, "unreadable journal kept")
assert(tracker:pending(300).journal.id ~= id, "not offered while unreadable")
broken[alphaSlot] = nil
tracker:tick(305); assert(tracker:pending(305).journal.id ~= id, "waits for the retry time")
tracker:tick(310); eq(tracker:pending(310).journal.id, id, "read again and drained first")
-- A failed save is written again on a later tick.
unwritable[slotName()] = true
invs[94] = inv({slot(7777, "Memory ring"), slot(8888, "Late cape")}); tracker:readNow(320)
unwritable[slotName()] = nil
assert(tracker:describe():find("not saved"), tracker:describe())
tracker:tick(330); eq(savedJournal().events[#savedJournal().events][2], 8888, "saved on retry")
assert(not tracker:describe():find("not saved"), tracker:describe())
-- A slot in a format this version doesn't know, or holding another journal than its key names,
-- is never offered, rewritten or deleted.
local odd = {["0123456789abcdef"] = "not json",
  ["0123456789abcde0"] = '{"version":5,"id":"0123456789abcde0"}',
  ["0123456789abcde1"] = json.encode({version = 4, id = "0123456789abcde2", owner = "Alpha",
    destination = destination(), next = 2, events = {{1, 5, "Hat"}}})}
for oddId, text in pairs(odd) do values[items.slotKey(oddId)] = text; list(oddId) end
tracker = items.new(store); tracker:login(399)
for oddId, text in pairs(odd) do
  eq(values[items.slotKey(oddId)], text, "left alone: " .. oddId)
  assert(tracker:pending(399).journal.id ~= oddId, "not offered: " .. oddId)
end
-- Malformed old-catalog journals are never migrated or rewritten; the binding starts afresh.
for _, text in ipairs({'{"id":"zz","owner":"Alpha","next":1,"events":[]}', '{"id":"0123456789abcdef","owner":"Alpha","next":2,"events":[5]}',
  '{"id":"0123456789abcdef","owner":"Alpha","next":2,"events":[[1,5,"A"],[1,6,"B"]]}',
  '{"version":7,"journals":[]}', 'not json'}) do
  clearJournals(); values.itemJournal = text; tracker = items.new(store); tracker:login(400)
  eq(values.itemJournal, text, "unknown catalog untouched: " .. text)
  local fresh = savedJournal(); eq(fresh.owner, "Alpha", text); assert(fresh.id ~= "0123456789abcdef", text)
end

-- Migration follows the recorded owner even when another properly bound character opens first.
clearJournals()
local legacy = '{"id":"0123456789abcdef","owner":"Alpha","next":3,"events":[[1,51,"Old hat"],[2,52,"Old boots"]]}'
values.itemJournal = legacy
as("Bravo", "synthetic-bravo-key")
invs[94] = inv({slot(2222, "Bravo boots")}); tracker = items.new(store); tracker:login(410)
eq(values.itemJournal, legacy, "another character's old journal stays where it is")
body, key = tracker:pending(410); tracker:sent(key, 410)
tracker:sync({items = {snapshot = body.snapshot, journal = {id = body.journal.id, event = 1}}}, 411)
eq(values.itemJournal, legacy, "Bravo ack keeps the old Alpha events")
as("Alpha", "synthetic-alpha-key")
invs[94] = inv({}); tracker = items.new(store); tracker:login(412)
eq(values.itemJournal, nil, "a version 1 journal leaves the old key once moved")
local movedSlot = items.slotKey("0123456789abcdef")
saved = json.decode(values[movedSlot]); eq(saved.id, "0123456789abcdef", "keeps its id")
eq(saved.destination, destination()); eq(saved.version, 4)
body, key = tracker:pending(412); eq(body.journal.id, "0123456789abcdef"); eq(#body.journal.events, 2)
tracker:sent(key, 412)
tracker:sync({items = {snapshot = body.snapshot, journal = {id = body.journal.id, event = 1}}}, 413)
body = tracker:pending(413); eq(ids(body.journal), "2:52", "the unacknowledged rest goes next")
eq(#json.decode(values[movedSlot]).events, 2, "read-only: the slot stays whole until the picker holds all of it")
tracker = items.new(store); tracker:login(414)
body, key = tracker:pending(414); eq(body.journal.id, "0123456789abcdef", "migration survives restart"); tracker:sent(key, 414)
tracker:sync({items = {snapshot = body.snapshot, journal = {id = body.journal.id, event = 2}}}, 415)
eq(values[movedSlot], nil, "deleted once the picker holds all of it")

-- A version 2 catalog: this binding's journal moves out to its own key and drains first; the
-- others stay.
local alphaDestination = destination()
local catalog = json.encode({version = 2, journals = {
  {id = "1111111111111111", owner = "Alpha", destination = alphaDestination, next = 4,
    events = {{1, 61, "Old ring"}, {2, 62, "Old amulet"}, {3, 63, "Old cape"}}},
  {id = "2222222222222222", owner = "Charlie", next = 2, events = {{1, 71, "Charlie hat"}}}}})
values.itemJournal = catalog
tracker = items.new(store); tracker:login(420)
local kept = json.decode(values.itemJournal)
eq(kept.version, 2); eq(#kept.journals, 1); eq(kept.journals[1].owner, "Charlie", "Charlie's journal kept")
local oldSlot = items.slotKey("1111111111111111")
eq(json.decode(values[oldSlot]).id, "1111111111111111", "Alpha's moved to its own key")
body, key = tracker:pending(420); eq(body.journal.id, "1111111111111111", "the migrated journal goes first")
eq(#body.journal.events, 3); tracker:sent(key, 420)
-- A partial acknowledgement sends the rest at once, not a minute later.
tracker:sync({items = {snapshot = body.snapshot, journal = {id = "1111111111111111", event = 2}}}, 421)
body, key = tracker:pending(421); assert(body, "the rest goes straight away")
eq(body.journal.id, "1111111111111111"); eq(ids(body.journal), "3:63")
tracker:sent(key, 421)
tracker:sync({items = {snapshot = body.snapshot, journal = {id = "1111111111111111", event = 3}}}, 422)
eq(values[oldSlot], nil, "a drained journal is deleted")
eq(tracker:pending(422), nil, "nothing left: this session's own journal is empty")
-- Migrating again is harmless: a journal this binding already holds is never overwritten by a
-- stale copy, and just leaves the catalog. Another binding's journal under that id stays too.
local heldText = json.encode({version = 4, id = "5555555555555555", owner = "Alpha", destination = alphaDestination,
  next = 2, events = {{1, 51, "Old hat"}}})
local otherText = json.encode({version = 4, id = "6666666666666666", owner = "Delta", destination = alphaDestination,
  next = 2, events = {{1, 81, "Delta hat"}}})
values[items.slotKey("5555555555555555")] = heldText; list("5555555555555555")
values[items.slotKey("6666666666666666")] = otherText; list("6666666666666666")
values.itemJournal = json.encode({version = 2, journals = {
  {id = "5555555555555555", owner = "Alpha", destination = alphaDestination, next = 3,
    events = {{1, 51, "Old hat"}, {2, 52, "Old boots"}}},
  {id = "2222222222222222", owner = "Charlie", next = 2, events = {{1, 71, "Charlie hat"}}}}})
tracker = items.new(store); tracker:login(423)
eq(values[items.slotKey("5555555555555555")], heldText, "the slot is never overwritten by a stale copy")
eq(#json.decode(values.itemJournal).journals, 1)
local clash = json.encode({version = 2, journals = {{id = "6666666666666666", owner = "Alpha",
  destination = alphaDestination, next = 2, events = {{1, 91, "Alpha hat"}}}}})
values.itemJournal = clash; tracker = items.new(store); tracker:login(424)
eq(values.itemJournal, clash, "an id another binding holds: the catalog keeps it")
eq(values[items.slotKey("6666666666666666")], otherText, "and the other binding's journal stays")
values[items.slotKey("6666666666666666")] = nil
-- Charlie moves out too, and the empty catalog goes.
values.itemJournal = json.encode({version = 2, journals = {{id = "2222222222222222", owner = "Charlie", next = 2,
  events = {{1, 71, "Charlie hat"}}}}})
as("Charlie", "synthetic-charlie-key")
tracker = items.new(store); tracker:login(425)
eq(values.itemJournal, nil, "the emptied catalog is deleted")
eq(tracker:pending(425).journal.id, "2222222222222222")
-- A catalog that can't be read now is moved on a later tick.
clearJournals(); values.itemJournal = catalog; broken.itemJournal = true
as("Alpha", "synthetic-alpha-key")
tracker = items.new(store); tracker:login(430)
broken.itemJournal = nil; eq(values.itemJournal, catalog, "unreadable catalog untouched")
tracker:tick(440); eq(json.decode(values.itemJournal).journals[1].owner, "Charlie", "moved on retry")
eq(json.decode(values[oldSlot]).id, "1111111111111111", "into its own key")
eq(tracker:pending(440).journal.id, "1111111111111111")

-- Two game clients on one PC (two characters): each saves only its own journal.
clearJournals()
as("Alpha", "synthetic-alpha-key"); invs[94] = inv({slot(101, "Alpha hat")})
local alphaTracker = items.new(store); alphaTracker:login(450)
as("Bravo", "synthetic-bravo-key"); invs[94] = inv({slot(201, "Bravo hat")})
local bravoTracker = items.new(store); bravoTracker:login(450)
as("Alpha", "synthetic-alpha-key"); invs[94] = inv({slot(101, "Alpha hat"), slot(102, "Alpha boots")})
alphaTracker:readNow(451)
as("Bravo", "synthetic-bravo-key"); invs[94] = inv({slot(201, "Bravo hat"), slot(202, "Bravo boots")})
bravoTracker:readNow(451)
eq(ids(savedJournal(bravoTracker)), "1:201,2:202", "Bravo's journal has both"); as("Alpha", "synthetic-alpha-key")
eq(ids(savedJournal(alphaTracker)), "1:101,2:102", "Alpha's journal was not overwritten by Bravo's save")
-- Two sessions of one binding (two clients on one character, or a session not yet stopped):
-- each numbers events only in its own journal, so one journal event never names two items.
invs[94] = inv({slot(101, "Alpha hat"), slot(102, "Alpha boots")})
local first = items.new(store); first:login(460)
local second = items.new(store); second:login(461)
assert(first.journal.id ~= second.journal.id, "a journal each")
invs[94] = inv({slot(101, "Alpha hat"), slot(103, "Alpha gloves")}); second:readNow(462)
invs[94] = inv({slot(101, "Alpha hat"), slot(104, "Alpha ring")}); first:readNow(463)
eq(ids(savedJournal(second)), "1:103"); eq(ids(savedJournal(first)), "1:104", "both number from 1, apart")
eq(ids(savedJournal(alphaTracker)), "1:101,2:102", "neither writes the earlier session's journal")
-- Whatever either session offers is what is stored under that journal and number; each drains
-- the earlier session's journal first, and it is deleted once the picker holds all of it.
local named = {}
for _, session in ipairs({alphaTracker, first, second}) do
  local journal = savedJournal(session)
  for _, event in ipairs(journal.events) do named[journal.id .. ":" .. event[1]] = event[2] end
end
local function drain(session, t)
  local offered = {}
  for step = 0, 4 do
    local offer, sentKey = session:pending(t + step)
    if not offer or #offer.journal.events == 0 then break end
    for _, event in ipairs(offer.journal.events) do
      local at = offer.journal.id .. ":" .. event[1]
      eq(named[at], event[2], "offered as stored: " .. at)
      offered[#offered + 1] = at
    end
    session:sent(sentKey, t + step)
    session:sync({items = {snapshot = offer.snapshot,
      journal = {id = offer.journal.id, event = offer.journal.events[#offer.journal.events][1]}}}, t + step)
  end
  return table.concat(offered, ",")
end
local alphaId = alphaTracker.journal.id
eq(drain(first, 464), alphaId .. ":1," .. alphaId .. ":2," .. first.journal.id .. ":1", "first")
assert(values[slotName(alphaTracker)] ~= nil, "active unsealed journal is never deleted by another session")
eq(drain(second, 470), alphaId .. ":1," .. alphaId .. ":2," .. second.journal.id .. ":1", "second, consistently")
-- A draining session never deletes an active (unsealed) slot even if it reads it as empty
-- right before the owning session appends a new worn-item event.
invs[94] = inv({}); local liveA = items.new(store); liveA:login(472)
local liveAKey = slotName(liveA)
assert(values[liveAKey] ~= nil and #json.decode(values[liveAKey]).events == 0, "liveA starts empty on disk")
local realGetString = db.GetString
local appended = false
db.GetString = function(selfDb, k)
  local v = realGetString(selfDb, k)
  if k == liveAKey and not appended then
    appended = true
    invs[94] = inv({slot(909, "Mid-scan amulet")})
    liveA:readNow(473)
    invs[94] = inv({})
  end
  return v
end
local liveB = items.new(store); liveB:login(473)
db.GetString = realGetString
assert(appended, "race hook ran")
assert(values[liveAKey] ~= nil, "Client B must not delete Client A's active unsealed slot")
eq(ids(json.decode(values[liveAKey])), "1:909", "event saved mid-scan survives")
local liveAId = liveA.journal.id
named[liveAId .. ":1"] = 909
liveA:reset(); liveB:reset()
local afterRestart = items.new(store); afterRestart:login(474)
assert(drain(afterRestart, 474):find(liveAId .. ":1", 1, true), "mid-scan event drains after restart")
eq(values[liveAKey], nil, "and is deleted once sealed and drained")
afterRestart:reset()
-- A journal its still-running session added to after another session read it: the added events
-- drain too; once the owning session ends and seals it, draining deletes it.
invs[94] = inv({slot(101, "Alpha hat"), slot(105, "Alpha cape")}); alphaTracker:readNow(476)
local third = items.new(store); third:login(477)
invs[94] = inv({slot(101, "Alpha hat"), slot(106, "Alpha belt")}); alphaTracker:readNow(478)
eq(ids(savedJournal(alphaTracker)), "1:101,2:102,3:105,4:106")
for _, event in ipairs(savedJournal(alphaTracker).events) do named[alphaId .. ":" .. event[1]] = event[2] end
alphaTracker:reset()
assert(json.decode(values[items.slotKey(alphaId)]).sealed == true, "reset seals non-empty journal")
eq(drain(third, 479), alphaId .. ":1," .. alphaId .. ":2," .. alphaId .. ":3," .. alphaId .. ":4", "third")
eq(values[items.slotKey(alphaId)], nil, "sealed journal is deleted once the picker holds all of it")

-- The destination hash is computed once per server and key, not on every pending() call.
local hashes = items.bindingHashes
for t = 490, 500 do third:pending(t) end
eq(items.bindingHashes, hashes, "cached")
values.personalKey = "synthetic-alpha-key-2"; values.keyOwner = "Alpha"; third:pending(501)
eq(items.bindingHashes, hashes + 1, "a new key hashes again")
values.personalKey = "synthetic-alpha-key"; third:pending(502)
-- The world setting is part of the snapshot: a beta reading never matches a live one.
clearJournals(); invs[94] = inv({slot(101, "Alpha hat")})
tracker = items.new(store); tracker:login(490, "live")
local liveSnapshot = tracker:pending(490).snapshot
tracker:envChanged(491, "beta"); tracker:tick(491)
body = tracker:pending(491, {world = true}); assert(body.snapshot ~= liveSnapshot, "beta snapshot differs")
eq(body.journal.events[1][4], "live", "journal events keep the world they were seen in")
-- Still worn after the switch: the item is observed again on beta, as its own event.
eq(#body.journal.events, 2, "worn on live, then on beta")
eq(body.journal.events[2][2], 101); eq(body.journal.events[2][4], "beta", "the beta observation is not hidden by the live one")
tracker:envChanged(492, "live"); tracker:tick(492)
eq(#tracker:pending(492, {world = true}).journal.events, 2, "already listed for live: not added again")

-- Capacity never evicts pending observations, and the binding's own journals still drain when
-- the budget is full.
clearJournals()
for i = 1, items.MAX_JOURNALS do
  as("Character" .. i, "synthetic-key-" .. i)
  local outfit = {}; for n = 1, items.JOURNAL do outfit[n] = slot(i * 100 + n, string.rep('"', 80)) end
  invs[94] = inv(outfit); tracker = items.new(store); tracker:login(420 + i)
  eq(#savedJournal().events, items.JOURNAL); assert(#values[slotName()] <= items.STORE_BYTES // items.MAX_JOURNALS)
  tracker:reset()
end
local atCapacity = journalKeys()
as("Overflow", "synthetic-overflow-key")
tracker = items.new(store); tracker:login(440)
eq(journalKeys(), atCapacity, "all pending journals kept at capacity")
assert(tracker:describe():find("journal storage full")); assert(tracker:describe():find("memory only"))
as("Character1", "synthetic-key-1")
invs[94] = inv({}); tracker = items.new(store); tracker:login(441)
assert(tracker:describe():find("journal storage full"), tracker:describe())
body, key = tracker:pending(441); eq(#body.journal.events, items.JOURNAL, "drains with the budget full")
tracker:sent(key, 441)
tracker:sync({items = {snapshot = body.snapshot, journal = {id = body.journal.id, event = items.JOURNAL}}}, 442)
as("Overflow", "synthetic-overflow-key")
tracker = items.new(store); tracker:login(443)
eq(#listing(), items.MAX_JOURNALS, "room made within the bound")
assert(savedJournal(), "new destination persisted after room made")
-- Oversized persisted documents are never overwritten or decoded into an unbounded store.
local overSlot = slotName()
values[overSlot] = string.rep(" ", items.STORE_BYTES) .. "{}"
local oversized = values[overSlot]
tracker = items.new(store); tracker:login(444); eq(values[overSlot], oversized)
assert(tracker:describe():find("memory only"))
as("Alpha", "synthetic-alpha-key")

-- A binding's journals from earlier sessions, and one moved out of the old catalog, drain even
-- when the eight-journal budget is full.
clearJournals(); fill(items.MAX_JOURNALS - 2)
values[items.slotKey("7777777777777777")] = json.encode({version = 4, id = "7777777777777777", owner = "Alpha",
  destination = destination(), next = 2, events = {{1, 91, "Earlier hat"}}, sealed = true})
list("7777777777777777")
values.itemJournal = json.encode({version = 2, journals = {{id = "8888888888888888", owner = "Alpha",
  destination = destination(), next = 2, events = {{1, 92, "Catalog hat"}}}}})
invs[94] = inv({}); tracker = items.new(store); tracker:login(4400)
assert(tracker:describe():find("journal storage full"), tracker:describe())
eq(values.itemJournal, nil, "moved out with the budget full")
local drained = {}
for t = 4400, 4401 do
  body, key = tracker:pending(t); drained[#drained + 1] = ids(body.journal); tracker:sent(key, t)
  tracker:sync({items = {snapshot = body.snapshot, journal = {id = body.journal.id, event = 1}}}, t)
end
eq(table.concat(drained, ";"), "1:91;1:92", "both drained")
eq(values[items.slotKey("7777777777777777")], nil); eq(values[items.slotKey("8888888888888888")], nil)
eq(savedJournal(), nil, "this session's journal waits in memory")
tracker:tick(4460); assert(savedJournal(), "and is saved once there is room")

-- The journal holds at most 32 events. A full one is saved and drains like an earlier
-- session's; a new journal takes the rest.
clearJournals()
local many = {}; for i = 1, 40 do many[i] = slot(1000 + i, "Ring " .. i) end
local function rings(first, last, number)
  local out = {}
  for i = first, last do out[#out + 1] = (number + i - first) .. ":" .. (1000 + i) end
  return table.concat(out, ",")
end
invs[94] = inv(many); tracker = items.new(store); tracker:login(500)
assert(not tracker:describe():find("journal full"), tracker:describe())
eq(#tracker.siblings, 1); local fullId = tracker.siblings[1].journal.id
eq(ids(json.decode(values[items.slotKey(fullId)])), rings(1, 32, 1), "the full journal is saved")
eq(ids(savedJournal()), rings(33, 40, 1), "the rest start a new journal")
body, key = tracker:pending(500); eq(body.journal.id, fullId); eq(#body.journal.events, 32); tracker:sent(key, 500)
tracker:sync({items = {snapshot = body.snapshot, journal = {id = fullId, event = 32}}}, 501)
eq(values[items.slotKey(fullId)], nil, "drained and deleted")
eq(ids(tracker:pending(501).journal), rings(33, 40, 1))
-- No room for a new journal: the rest wait in a memory side journal, under its own id and
-- numbers, sent first.
clearJournals(); fill(items.MAX_JOURNALS - 1)
tracker = items.new(store); tracker:login(510)
assert(tracker:describe():find("held in memory=8"), tracker:describe())
assert(not tracker:describe():find("journal full"), tracker:describe())
body = tracker:pending(510); assert(body.journal.id ~= tracker.journal.id); eq(ids(body.journal), rings(33, 40, 1))
-- Nowhere at all to keep an item: it isn't counted as seen, so a later read journals it once
-- there is room.
local maxExtras = items.MAX_EXTRAS
clearJournals(); fill(items.MAX_JOURNALS - 1); items.MAX_EXTRAS = 0
tracker = items.new(store); tracker:login(520)
assert(tracker:describe():find("journal full"), tracker:describe())
body, key = tracker:pending(520); eq(ids(body.journal), rings(1, 32, 1)); tracker:sent(key, 520)
tracker:sync({items = {snapshot = body.snapshot, journal = {id = body.journal.id, event = 32}}}, 521)
tracker:readNow(522)
eq(ids(savedJournal()), rings(33, 40, 33), "the eight are journalled on the next read")
items.MAX_EXTRAS = maxExtras
-- Reports stay under 16 KB: the newest journal events wait, and oversized containers are held.
local long = string.rep("n", 80)
local full, bag = {}, {}
for i = 1, 64 do full[i] = slot(2000 + i, long); bag[i] = slot(3000 + i, long) end
clearJournals(); invs[94] = inv(full); invs[93] = inv({slot(1, "One")})
tracker = items.new(store); tracker:login(600)
body = tracker:pending(600)
assert(#json.encode(body) <= items.MAX_BYTES, "within the cap"); eq(#body.journal.events, 32, "fits")
invs[93] = inv(bag); tracker:readNow(601); body, key = tracker:pending(601)
assert(body and #json.encode(body) <= items.MAX_BYTES and #body.journal.events < 32, "journal trimmed")
local delivered = #body.journal.events
tracker:sent(key, 601)
tracker:sync({items = {snapshot = body.snapshot, journal = {id = body.journal.id, event = 999}}}, 601)
eq(#tracker.siblings[1].journal.events, 32 - delivered, "ack cannot discard events omitted to fit report")
-- Two full containers at the widest values still fit without the journal.
local wide = {}; for i = 1, 64 do wide[i] = slot(999990 + i % 10, long, 2147483647) end
invs[93], invs[94] = inv(wide), inv(wide); tracker:readNow(602)
body = tracker:pending(602); assert(body and #json.encode(body) <= items.MAX_BYTES, "widest containers fit")
-- Names never carry a NUL into storage.
assert(not values[slotName()]:find("\0", 1, true))
-- Tool belt: TOOLBELT_<TOOL> varbits only, bookkeeping left out, nonzero values from 1 to 1000.
eq(items.beltName("TOOLBELT_NOOSE_WAND"), "NOOSE_WAND"); eq(items.beltName("TOOLBELT_HATCHET_LEVEL"), "HATCHET_LEVEL")
for _, name in ipairs({"TOOLBELT_RAND_CHISEL", "TOOLBELT_LAST_SLOT", "TOOLBELT_CURRENT_CATEGORY", "TOOLBELT_HATCHET_LEVEL_OLD",
  "TOOLBELT_BONECRUSHER_BOUGHT", "TOOLBELT_BONECRUSHER_ENABLED", "TOOLBELT_GOLD_ACC", "CHEEVO_TOOLBELT", "TASK_TOOLBELT_ADD_SHEARS",
  "TOOLBELT_lower", "TOOLBELT_", "TOOLBELT_" .. string.rep("A", 41)}) do
  eq(items.beltName(name), nil, name)
end
local vars = {}
local function variable(key, name, id, value, varbit) vars[key] = {configName = name, id = id, value = value, isVarBit = varbit} end
variable(1, "TOOLBELT_NOOSE_WAND", -3008, 1, true); variable(2, "TOOLBELT_HATCHET", -2986, 1, true)
variable(3, "TOOLBELT_HATCHET_LEVEL", -18523, 6, true); variable(4, "TOOLBELT_HOLY_MOULD", -2973, 0, true)
variable(5, "TOOLBELT_FREE_TOOLS", 1102, 806354927, false); variable(6, "TOOLBELT_STRUCT", 7863, nil, false)
variable(7, "TOOLBELT_RAND_HATCHET", -3010, 6, true); variable(8, "TOOLBELT_MATTOCK", -46000, 3, true)
variable(9, "TOOLBELT_SEXTANT", -686, 5000, true); variable(10, "QUEST_POINTS", 101, 50, false)
var = {VarPlayer = vars}
local found = items.beltVars(); eq(#found, 6, "tool varbits")
eq(json.encode(items.belt(found)), '[["HATCHET",1],["HATCHET_LEVEL",6],["MATTOCK",3],["NOOSE_WAND",1]]', "belt rows")
-- Each read looks the var up again, so a change shows.
vars[4] = {configName = "TOOLBELT_HOLY_MOULD", id = -2973, value = 1, isVarBit = true}
assert(json.encode(items.belt(found)):find('"HOLY_MOULD",1'), "a new tool")
vars[4] = setmetatable({}, {__index = function() error("gone") end}); eq(items.belt(found), nil, "a throwing value")
vars[4] = {configName = "TOOLBELT_HOLY_MOULD", id = -2973, value = "x"}; eq(items.belt(found), nil, "a value that isn't a number")
vars[4] = {configName = "TOOLBELT_HOLY_MOULD", id = -2973, value = 0}
var = {VarPlayer = {{configName = "QUEST_POINTS", id = 1, value = 3}}}; eq(items.beltVars(), nil, "no tool names is unreadable, not empty")
var = nil; eq(items.beltVars(), nil, "no var API")
var = {VarPlayer = vars}

-- Coin pouch and belt ride along only for a picker that accepts them, and change the snapshot.
clearJournals()
invs[93] = inv({slot(995, "Coins", 120)}); invs[94] = inv({slot(1205, "Adamant dagger")})
invs[623] = inv({slot(995, "Coins", 82094), slot(54830, "Coins (billions)", 2)})
tracker = items.new(store); tracker:login(700)
body = tracker:pending(700)
eq(body.pouch, nil, "no pouch for an older picker"); eq(body.toolbelt, nil, "no belt for an older picker")
local plainSnapshot = body.snapshot
body, key = tracker:pending(700, {pouch = true, toolbelt = true})
eq(json.encode(body.pouch), '[[0,995,82094,"Coins"],[1,54830,2,"Coins (billions)"]]', "pouch rows")
eq(#body.toolbelt, 4, "belt rows"); assert(body.snapshot ~= plainSnapshot, "the snapshot covers what is sent")
eq(items.coins(body.pouch), "2000082094", "coins with billions")
assert(tracker:describe():find("pouch=2000082094 coins; belt=4"), tracker:describe())
tracker:sent(key, 700)
tracker:sync({items = {snapshot = body.snapshot, journal = {id = body.journal.id, event = body.journal.events[#body.journal.events][1]}}}, 701)
eq(tracker:pending(702, {pouch = true, toolbelt = true}), nil, "acknowledged")
-- A tool added to the belt is a new reading.
vars[4] = {configName = "TOOLBELT_HOLY_MOULD", id = -2973, value = 1, isVarBit = true}
tracker:readNow(800); body = tracker:pending(800, {pouch = true, toolbelt = true})
assert(body and #body.toolbelt == 5, "the belt change goes")
-- An unreadable pouch or belt is null, never empty.
invs[623] = nil; var = nil; items.forgetBeltVars()
tracker = items.new(store); tracker:login(900); body = tracker:pending(900, {pouch = true, toolbelt = true})
eq(body.pouch, json.null); eq(body.toolbelt, json.null); assert(json.encode(body):find('"toolbelt":null'))
assert(tracker:describe():find("pouch=unreadable; belt=unreadable"), tracker:describe())
-- The belt search isn't repeated on every read; it tries again after ten minutes.
var = {VarPlayer = vars}; tracker:readNow(905); eq(tracker.toolbelt, nil, "not searched again yet")
tracker:readNow(1501); eq(#tracker.toolbelt, 5, "searched again")
-- Too big with two full containers: the belt goes as unreadable before the whole report is held.
local beltVars = {}
for i = 1, 128 do beltVars[i] = {configName = "TOOLBELT_" .. string.rep("T", 36) .. string.format("%04d", i), id = -i, value = 1000, isVarBit = true} end
var = {VarPlayer = beltVars}; items.forgetBeltVars()
clearJournals(); invs[93], invs[94] = inv(wide), inv(wide)
tracker = items.new(store); tracker:login(2000)
body, key = tracker:pending(2000, {pouch = true, toolbelt = true})
assert(body and #json.encode(body) <= items.MAX_BYTES, "within the cap"); eq(body.toolbelt, json.null, "belt dropped")
local initialEvents = #savedJournal().events
tracker:sent(key, 2000); tracker:sync({items = {snapshot = body.snapshot, journal = {id = body.journal.id, event = 1000}}}, 2001)
eq(#savedJournal().events, initialEvents - #body.journal.events, "only delivered events leave the trimmed reading")
assert(tracker:pending(2100, {pouch = true, toolbelt = true}), "omitted events remain retryable")
-- 4-field item-journal-world: recorded per observation, persisted across reload, sent only when accepted.
clearJournals()
invs[93] = inv({slot(857, "Yew shortbow")}); invs[94] = inv({slot(34830, "Gud raider chainbody")})
tracker = items.new(store); tracker:login(3000, "live")
body = tracker:pending(3000)
eq(#body.journal.events[1], 3, "older picker gets 3-field journal event")
body = tracker:pending(3000, {world = true})
eq(#body.journal.events[1], 4, "accepting picker gets 4-field journal event")
eq(body.journal.events[1][4], "live", "observation environment preserved")
tracker = items.new(store); tracker:login(3001, "beta")
body = tracker:pending(3001, {world = true})
eq(body.journal.events[1][4], "live", "persisted world survives reload")
-- One successful belt search serves the session: a new login doesn't scan again.
var = {VarPlayer = vars}; items.forgetBeltVars(); eq(#items.beltVars(), 6)
var = {VarPlayer = setmetatable({}, {__pairs = function() error("must not scan again") end,
  __index = function(_, k) return vars[k] end})}
tracker = items.new(store); tracker:login(3100); assert(tracker.toolbelt, "belt read from the cached var list")
var = nil

-- Cached belt entries hold identifiers only, never var objects: a var that can't be found now
-- makes the belt unreadable instead of reading a stale object.
var = {VarPlayer = vars}; items.forgetBeltVars()
found = items.beltVars()
for _, entry in ipairs(found) do eq(entry.variable, nil, "no object cached"); assert(entry.key and entry.name) end
local hatchet = vars[2]; vars[2] = nil
eq(items.belt(found), nil, "a var that disappeared is unreadable, not a stale value")
vars.TOOLBELT_HATCHET = {configName = "TOOLBELT_HATCHET", id = -2986, value = 1, isVarBit = true}
assert(items.belt(found), "found again by its config name")
vars.TOOLBELT_HATCHET = nil; vars[2] = hatchet; var = nil; items.forgetBeltVars()

-- A journal list that can't be read: the journal stays in memory under its own id and numbers,
-- offered meanwhile, and is saved as it is once the list reads again.
clearJournals(); invs[93] = inv({}); broken.itemJournals = true
invs[94] = inv({slot(6001, "Memory 1"), slot(6002, "Memory 2"), slot(6003, "Memory 3")})
tracker = items.new(store); tracker:login(4000)
assert(tracker:describe():find("memory only"), tracker:describe())
body, key = tracker:pending(4000); tracker:sent(key, 4000)
local memoryId = body.journal.id; eq(ids(body.journal), "1:6001,2:6002,3:6003", "memory journal offered")
broken.itemJournals = nil
tracker:tick(4005); assert(tracker:describe():find("memory only"), "waits for the retry time")
tracker:tick(4010); assert(not tracker:describe():find("memory only"), tracker:describe())
eq(savedJournal().id, memoryId); eq(ids(savedJournal()), "1:6001,2:6002,3:6003", "with the numbers already offered")

-- A journal is listed before it is written, so another session's scan always counts it; a list
-- that can't be written leaves it unsaved and retries.
clearJournals()
unwritable.itemJournals = true
tracker = items.new(store); tracker:login(4300)
eq(savedJournal(), nil, "not written before it is listed")
assert(tracker:describe():find("journal list unwritable"), tracker:describe())
unwritable.itemJournals = nil; tracker:tick(4310)
assert(savedJournal(), "saved once listed")
eq(json.encode(listing()), json.encode({tracker.journal.id}), "listed")
-- A journal deleted while its session holds it (another session found it empty) is listed and
-- written again on its next save.
values.itemJournals = nil; values[slotName()] = nil
invs[94] = inv({slot(7001, "Relisted hat")}); tracker:readNow(4311)
eq(ids(savedJournal()), "1:6001,2:6002,3:6003,4:7001", "written again")
eq(json.encode(listing()), json.encode({tracker.journal.id}), "and listed again")
print("items tests passed")
