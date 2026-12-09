-- Each manifest server keeps its own key and owner; switching never hands one to another.
local values, broken = {}, {}
-- broken[op..':'..key] makes that call throw; a function decides per call.
local function db(op, k) local b = broken[op .. ':' .. k]; if b == true or type(b) == 'function' and b() then error('storage unavailable') end end
PersistentDB = {CheckExists = function(_, k) db('get', k); return values[k] ~= nil end,
  Delete = function(_, k) db('delete', k); values[k] = nil end,
  GetString = function(_, k) db('get', k); return values[k] end,
  SetString = function(_, k, v) db('set', k); values[k] = v; return true end}
local who = 'Alpha'
Player = {GetEntity = function() return who and {displayName = who} or nil end}
local identity = require('identity')
local store = require('store').new(PersistentDB)
local check = identity.new(store)
local function select(to) return identity.switch(store, store:server(), to) end
local function key() return identity.key(store) end
local function owner(k, o) local ok, _, whoSaved = identity.read(store, k, o); return ok and whoSaved or nil end
local function parkedKey(server) local ok, k = identity.read(store, identity.parked(server)); return ok and k or nil end
local function parkedOwner(server) local ok, _, o = identity.read(store, identity.parked(server)); return ok and o or nil end

-- Upgrade: a legacy key saved before atomic records/servers belongs to the server selected now,
-- here the default, and goes with it when another is chosen.
values.personalKey, values.keyOwner = 'oldkey', 'Alpha'
assert(check:check(key()) == nil)
assert(select('home') == nil and values.server == 'home')
assert(values.personalKey == nil and values.keyOwner == nil, 'home has no key yet')
assert(parkedKey('scratch') == 'oldkey' and parkedOwner('scratch') == 'Alpha')
assert(check:check(key()) == identity.STORAGE, 'nothing to send without a key')

-- Saving on home leaves scratch's key alone; each comes back with its own server.
assert(identity.save(store, 'homekey') == nil and key() == 'homekey' and owner() == 'Alpha')
assert(values.keyOwner == nil, 'atomic record needs no separate keyOwner')
assert(select('scratch') == nil and key() == 'oldkey' and owner() == 'Alpha')
assert(parkedKey('home') == 'homekey' and values.personalKey_scratch == nil, 'the selected pair lives in one place')
assert(select('home') == nil and key() == 'homekey')
assert(select('home') == nil and key() == 'homekey', 'choosing the selected server changes nothing')

-- Owner travels with its key: Bravo's home key never becomes Alpha's scratch key.
who = 'Bravo'; assert(identity.save(store, 'bravokey') == nil and owner() == 'Bravo')
assert(select('scratch') == nil and owner() == 'Alpha' and check:check(key()) == identity.MISMATCH)
who = 'Alpha'; assert(check:check(key()) == nil)
assert(select('home') == nil and key() == 'bravokey' and check:check(key()) == identity.MISMATCH)
who = 'Bravo'; assert(check:check(key()) == nil)

-- An unbound legacy key stays unbound across switches and pauses until explicitly bound.
values.personalKey, values.keyOwner = 'bravokey', ''
assert(select('scratch') == nil and parkedOwner('home') == '')
assert(select('home') == nil and owner() == '' and check:check(key()) == identity.UNBOUND and owner() == '')
assert(identity.bind(store, 'Bravo') and check:check(key()) == nil and owner() == 'Bravo')
-- Saving a key before a character is identified refuses instead of storing an unbound key.
who = nil
assert(identity.save(store, 'preloginkey') ~= nil and key() == 'bravokey' and owner() == 'Bravo')
who = 'Bravo'

-- Forget removes only the selected server's key, and any parked copy of it.
assert(store:forget() and store:forget(identity.parked('home')))
assert(values.personalKey == nil and values.personalKey_home == nil)
assert(select('scratch') == nil and key() == 'oldkey')
assert(select('home') == nil and key() == '' and parkedKey('scratch') == 'oldkey')

-- Failures: nothing is sent with a key that belongs to another server or character.
assert(select('scratch') == nil and key() == 'oldkey')
broken['set:server'] = true
assert(select('home') ~= nil and values.server == 'scratch' and key() == 'oldkey' and owner() == 'Alpha', 'a refused switch changes nothing')
broken['set:server'] = nil
broken['get:personalKey_home'] = true
assert(select('home') ~= nil and values.server == 'scratch' and owner() == 'Alpha', "unreadable parked record")
broken['get:personalKey_home'] = nil
values.personalKey_home, values.keyOwner_home = 'homekey', 'Alpha'
local keyWrites = 0
broken['set:personalKey'] = function() keyWrites = keyWrites + 1; return keyWrites == 2 end
assert(select('home'):find('save the key again') and values.server == 'home')
assert(owner() == identity.PENDING and check:check(key()) == identity.UNFINISHED, "scratch's key never goes to home")
broken['set:personalKey'] = nil
assert(identity.save(store, 'homekey') == nil and check:check(key()) == nil)
-- A legacy parked key whose owner went missing waits for Save rather than going to whoever is on.
values.personalKey_scratch, values.keyOwner_scratch = 'oldkey', nil
assert(select('scratch') == nil and key() == 'oldkey' and check:check(key()) == identity.UNFINISHED)

-- A switch that stops partway. The server write fails outright: the owner comes back and the
-- parked copy goes, so the pair still lives in one place.
local function fresh()
  for k in pairs(values) do values[k] = nil end
  values.server, values.personalKey, values.keyOwner = 'scratch', 'scratchkey', 'Alpha'
  values.personalKey_home, values.keyOwner_home = 'homekey', 'Alpha'
  who = 'Alpha'
end
fresh(); broken['set:server'] = true
assert(select('home') == "Couldn't switch servers; try again"); broken['set:server'] = nil
assert(values.server == 'scratch' and owner() == 'Alpha' and check:check(key()) == nil)
assert(values.personalKey_scratch == nil and values.keyOwner_scratch == nil, 'no parked copy left behind')
-- The server write lands but can't be read back: the server may be home now, so scratch's key
-- must not stay live; owner stays PENDING and Save settles it.
fresh()
local realGet = PersistentDB.GetString
PersistentDB.GetString = function(self, k) if k == 'server' and values.server == 'home' then error('storage unavailable') end return realGet(self, k) end
assert(select('home'):find('save the key again')); PersistentDB.GetString = realGet
assert(values.server == 'home' and owner() == identity.PENDING and check:check(key()) == identity.UNFINISHED)
assert(parkedKey('scratch') == 'scratchkey', "scratch's key stays parked for its own server")
assert(identity.save(store, 'homekey') == nil and check:check(key()) == nil)
-- The PENDING write fails: the owner is put back (it never changed) and nothing pauses.
fresh(); broken['set:personalKey'] = true
local reply = select('home'); broken['set:personalKey'] = nil
assert(reply == "Couldn't switch servers; try again" and values.server == 'scratch' and owner() == 'Alpha' and check:check(key()) == nil)
-- Loading home's key fails after the server changed: paused, never scratch's key under home.
fresh(); keyWrites = 0
broken['set:personalKey'] = function() keyWrites = keyWrites + 1; return keyWrites == 2 end
assert(select('home'):find('save the key again')); broken['set:personalKey'] = nil
assert(values.server == 'home' and check:check(key()) == identity.UNFINISHED)

-- Use key on this character: only an unbound key, never another character's.
fresh(); who = 'Bravo'
assert(not identity.unbound(store))
local ok, line = identity.bind(store, 'Bravo')
assert(ok == false and line == identity.OTHERS and owner() == 'Alpha', "Alpha's key never moves to Bravo")
ok, line = identity.bind(store, 'Alpha'); assert(ok and line == 'Key already used on Alpha')
values.keyOwner = identity.PENDING
ok, line = identity.bind(store, 'Bravo'); assert(not ok and line == 'Save the key again first' and owner() == identity.PENDING)
broken['get:keyOwner'] = true
assert(not identity.unbound(store))
ok, line = identity.bind(store, 'Bravo'); assert(not ok and line == 'Save the key again first'); broken['get:keyOwner'] = nil
values.keyOwner = ''; assert(identity.unbound(store))
broken['set:personalKey'] = true
ok, line = identity.bind(store, 'Bravo'); assert(not ok and line == "Couldn't save that; try again"); broken['set:personalKey'] = nil
ok, line = identity.bind(store, 'Bravo'); assert(ok and line == 'Key now used on Bravo' and owner() == 'Bravo')
assert(not identity.unbound(store))
ok, line = identity.bind(store, nil); assert(not ok and line == 'Log in to the character first')
values.personalKey = nil; values.keyOwner = nil; assert(not identity.unbound(store))
ok, line = identity.bind(store, 'Bravo'); assert(not ok and line == 'Save a key first')

-- Before any choice: scratch while the manifest lists it (beta), else its first server, so a
-- Hub build with only production connects there.
values.server = nil
assert(store:server() == 'scratch', 'no manifest')
Plugin = {urls = {home = {}, production = {}, scratch = {}}}
assert(store:server() == 'scratch')
Plugin = {urls = {production = {}}}
assert(store:server() == 'production')
values.server = 'home'
assert(store:server() == 'home', 'a saved choice wins')
-- A server choice that can't be read is never replaced by the default: readServer gives nil
-- (callers pause), and server() only names it for display.
broken['get:server'] = true
assert(store:readServer() == nil and store:server() == 'unreadable', 'a read error never falls back to the default')
broken['get:server'] = nil
values.server = ''; assert(store:readServer() == 'production', 'an empty choice is no choice')

-- An unfinished pair is never parked over a good parked copy. A switch scratch -> home stopped
-- after the server changed: home's key never loaded, scratch's key is live under PENDING.
Plugin = {urls = {home = {}, scratch = {}}}
local function stopped()
  for k in pairs(values) do values[k] = nil end
  values.server, values.personalKey, values.keyOwner = 'home', 'scratchkey', identity.PENDING
  values.personalKey_scratch, values.keyOwner_scratch = 'scratchkey', 'Alpha'
  values.personalKey_home, values.keyOwner_home = 'homekey', 'Alpha'
  who = 'Alpha'
end
-- Choosing scratch again recovers: home's parked pair stays exactly as it was.
stopped()
assert(identity.switch(store, 'home', 'scratch') == nil and values.server == 'scratch')
assert(key() == 'scratchkey' and owner() == 'Alpha' and check:check(key()) == nil)
assert(parkedKey('home') == 'homekey' and parkedOwner('home') == 'Alpha', "home's parked pair survives")
-- Choosing home again does the same, and home's key goes live.
stopped()
assert(identity.switch(store, 'home', 'home') == nil and key() == 'homekey' and owner() == 'Alpha')
assert(values.personalKey_home == nil, 'the recovered pair lives in one place')
-- With no good parked copy to recover, the unfinished pair is left for Save; nothing is parked.
stopped(); values.personalKey_home, values.keyOwner_home = 'homekey', identity.PENDING
assert(identity.switch(store, 'home', 'scratch') == nil and key() == 'scratchkey' and owner() == 'Alpha')
assert(parkedKey('home') == 'homekey' and parkedOwner('home') == identity.PENDING, 'nothing parked over it')
-- A parked pair that can't be read stops the switch.
stopped(); broken['get:keyOwner_home'] = true
assert(identity.switch(store, 'home', 'scratch') == "Couldn't switch servers; try again"); broken['get:keyOwner_home'] = nil
assert(parkedKey('home') == 'homekey' and parkedOwner('home') == 'Alpha' and values.server == 'home')

-- Save refuses a key already saved for another character, on this server or parked for another.
for k in pairs(values) do values[k] = nil end
values.server = 'scratch'; who = 'Alpha'
assert(identity.save(store, 'alphakey') == nil and owner() == 'Alpha')
who = 'Bravo'
assert(identity.save(store, 'alphakey') == identity.OTHERS and owner() == 'Alpha', "Alpha's key is not Bravo's")
assert(identity.switch(store, 'scratch', 'home') == nil and parkedKey('scratch') == 'alphakey')
assert(identity.save(store, 'alphakey') == identity.OTHERS and values.personalKey == nil, 'a parked copy counts too')
assert(identity.save(store, 'bravokey') == nil and owner() == 'Bravo', "Bravo's own key saves")
who = 'Alpha'; assert(identity.save(store, 'alphakey') == nil and owner() == 'Alpha', 'the owner may save it again')
-- Saved keys that can't be read refuse too: one of them might be that key.
who = 'Bravo'; broken['get:personalKey_scratch'] = true
assert(identity.save(store, 'newkey') == identity.UNCHECKED and key() == 'alphakey'); broken['get:personalKey_scratch'] = nil
Plugin = nil

-- Overlapping saves from two clients: key and owner are stored as one atomic record, so one
-- character can never be paired with another character's key under any interleaving.
for k in pairs(values) do values[k] = nil end
values.server = 'home'
local realSet = PersistentDB.SetString
local interleaved = false
PersistentDB.SetString = function(selfDb, k, v)
  if k == 'personalKey' and not interleaved and who == 'Alpha' then
    interleaved = true
    -- Bravo finishes saving its own key right before Alpha's write executes.
    who = 'Bravo'
    assert(identity.save(store, 'bravokey') == nil)
    who = 'Alpha'
  end
  return realSet(selfDb, k, v)
end
who = 'Alpha'
assert(identity.save(store, 'alphakey') == nil)
PersistentDB.SetString = realSet
assert(interleaved, 'overlap hook ran')
assert(key() == 'alphakey' and owner() == 'Alpha', 'Alpha write is atomic: never paired with Bravo key')
assert(check:check('bravokey') ~= nil, 'Alpha is never authorized under Bravo key')
who = 'Bravo'; assert(check:check('alphakey') == identity.MISMATCH, 'Bravo is never authorized under Alpha key')
-- Even if a stale legacy keyOwner is written beside an atomic record, check() ignores it.
assert(identity.save(store, 'bravokey') == nil)
values.keyOwner = 'Alpha'
who = 'Alpha'; assert(check:check('bravokey') == identity.MISMATCH, 'legacy keyOwner cannot override atomic record')
who = 'Bravo'; assert(check:check('bravokey') == nil, 'atomic owner stays Bravo')

-- Legacy unfinished PENDING record compatibility: a PENDING key without a recorded owner is
-- unclaimable until Forget, and a recorded owner only lets that owner finish it.
for k in pairs(values) do values[k] = nil end
values.server = 'home'
values.personalKey, values.keyOwner = 'alphakey', identity.PENDING
who = 'Charlie'; assert(identity.save(store, 'alphakey') == identity.UNSETTLED, 'no record: nobody claims it')
who = 'Alpha'; assert(identity.save(store, 'alphakey') == identity.UNSETTLED)
values.keySaving = require('sha256').hex('alphakey') .. ' Alpha'
who = 'Charlie'; assert(identity.save(store, 'alphakey') == identity.OTHERS, 'recorded owner refuses others')
who = 'Alpha'; assert(identity.save(store, 'alphakey') == nil and owner() == 'Alpha' and values.keySaving == nil)
values.personalKey, values.keyOwner, values.keySaving = 'alphakey', identity.PENDING, 'stale'
assert(store:forget() and values.keySaving == nil and values.personalKey == nil, 'Forget clears the record')
who = 'Charlie'; assert(identity.save(store, 'alphakey') == nil and owner() == 'Charlie')
print('server key tests passed')
