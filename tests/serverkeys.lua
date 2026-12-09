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
local function key() return store:get('personalKey', 'String', '') end

-- Upgrade: a key saved before servers had their own belongs to the server selected now,
-- here the default, and goes with it when another is chosen.
values.personalKey, values.keyOwner = 'oldkey', 'Alpha'
assert(check:check(key()) == nil)
assert(select('home') == nil and values.server == 'home')
assert(values.personalKey == nil and values.keyOwner == nil, 'home has no key yet')
assert(values.personalKey_scratch == 'oldkey' and values.keyOwner_scratch == 'Alpha')
assert(check:check(key()) == identity.STORAGE, 'nothing to send without a key')

-- Saving on home leaves scratch's key alone; each comes back with its own server.
assert(identity.save(store, 'homekey') == nil and values.personalKey == 'homekey')
assert(select('scratch') == nil and key() == 'oldkey' and values.keyOwner == 'Alpha')
assert(values.personalKey_home == 'homekey' and values.personalKey_scratch == nil, 'the selected pair lives in one place')
assert(select('home') == nil and key() == 'homekey')
assert(select('home') == nil and key() == 'homekey', 'choosing the selected server changes nothing')

-- keyOwner travels with its key: Bravo's home key never becomes Alpha's scratch key.
who = 'Bravo'; assert(identity.save(store, 'bravokey') == nil and values.keyOwner == 'Bravo')
assert(select('scratch') == nil and values.keyOwner == 'Alpha' and check:check(key()) == identity.MISMATCH)
who = 'Alpha'; assert(check:check(key()) == nil)
assert(select('home') == nil and key() == 'bravokey' and check:check(key()) == identity.MISMATCH)
who = 'Bravo'; assert(check:check(key()) == nil)

-- An unbound key stays unbound across switches and pauses until explicitly bound.
values.keyOwner = ''
assert(select('scratch') == nil and values.keyOwner_home == '')
assert(select('home') == nil and values.keyOwner == '' and check:check(key()) == identity.UNBOUND and values.keyOwner == '')
assert(identity.bind(store, 'Bravo') and check:check(key()) == nil and values.keyOwner == 'Bravo')
-- Saving a key before a character is identified refuses instead of storing an unbound key.
who = nil
assert(identity.save(store, 'preloginkey') ~= nil and key() == 'bravokey' and values.keyOwner == 'Bravo')
who = 'Bravo'

-- Forget removes only the selected server's key, and any parked copy of it.
assert(store:forget() and store:forget(identity.parked('home')))
assert(values.personalKey == nil and values.personalKey_home == nil)
assert(select('scratch') == nil and key() == 'oldkey')
assert(select('home') == nil and key() == '' and values.personalKey_scratch == 'oldkey')

-- Failures: nothing is sent with a key that belongs to another server or character.
assert(select('scratch') == nil and key() == 'oldkey')
broken['set:server'] = true
assert(select('home') ~= nil and values.server == 'scratch' and key() == 'oldkey' and values.keyOwner == 'Alpha', 'a refused switch changes nothing')
broken['set:server'] = nil
broken['get:keyOwner_home'] = true
assert(select('home') ~= nil and values.server == 'scratch' and values.keyOwner == 'Alpha', "unreadable parked owner")
broken['get:keyOwner_home'] = nil
values.personalKey_home, values.keyOwner_home = 'homekey', 'Alpha'
broken['set:personalKey'] = true
assert(select('home'):find('save the key again') and values.server == 'home')
assert(values.keyOwner == identity.PENDING and check:check(key()) == identity.UNFINISHED, "scratch's key never goes to home")
broken['set:personalKey'] = nil
assert(identity.save(store, 'homekey') == nil and check:check(key()) == nil)
-- A parked key whose owner went missing waits for Save rather than going to whoever is on.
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
assert(values.server == 'scratch' and values.keyOwner == 'Alpha' and check:check(key()) == nil)
assert(values.personalKey_scratch == nil and values.keyOwner_scratch == nil, 'no parked copy left behind')
-- The server write lands but can't be read back: the server may be home now, so scratch's key
-- must not stay live; keyOwner stays PENDING and Save settles it.
fresh()
local realGet = PersistentDB.GetString
PersistentDB.GetString = function(self, k) if k == 'server' and values.server == 'home' then error('storage unavailable') end return realGet(self, k) end
assert(select('home'):find('save the key again')); PersistentDB.GetString = realGet
assert(values.server == 'home' and values.keyOwner == identity.PENDING and check:check(key()) == identity.UNFINISHED)
assert(values.personalKey_scratch == 'scratchkey', "scratch's key stays parked for its own server")
assert(identity.save(store, 'homekey') == nil and check:check(key()) == nil)
-- The PENDING write fails: the owner is put back (it never changed) and nothing pauses.
fresh(); broken['set:keyOwner'] = true
local reply = select('home'); broken['set:keyOwner'] = nil
assert(reply == "Couldn't switch servers; try again" and values.server == 'scratch' and values.keyOwner == 'Alpha' and check:check(key()) == nil)
-- Loading home's key fails after the server changed: paused, never scratch's key under home.
fresh(); broken['set:personalKey'] = true
assert(select('home'):find('save the key again')); broken['set:personalKey'] = nil
assert(values.server == 'home' and check:check(key()) == identity.UNFINISHED)

-- Use key on this character: only an unbound key, never another character's.
fresh(); who = 'Bravo'
assert(not identity.unbound(store))
local ok, line = identity.bind(store, 'Bravo')
assert(ok == false and line == identity.OTHERS and values.keyOwner == 'Alpha', "Alpha's key never moves to Bravo")
ok, line = identity.bind(store, 'Alpha'); assert(ok and line == 'Key already used on Alpha')
values.keyOwner = identity.PENDING
ok, line = identity.bind(store, 'Bravo'); assert(not ok and line == 'Save the key again first' and values.keyOwner == identity.PENDING)
broken['get:keyOwner'] = true
assert(not identity.unbound(store))
ok, line = identity.bind(store, 'Bravo'); assert(not ok and line == 'Save the key again first'); broken['get:keyOwner'] = nil
values.keyOwner = ''; assert(identity.unbound(store))
broken['set:keyOwner'] = true
ok, line = identity.bind(store, 'Bravo'); assert(not ok and line == "Couldn't save that; try again"); broken['set:keyOwner'] = nil
ok, line = identity.bind(store, 'Bravo'); assert(ok and line == 'Key now used on Bravo' and values.keyOwner == 'Bravo')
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
assert(values.personalKey == 'scratchkey' and values.keyOwner == 'Alpha' and check:check(key()) == nil)
assert(values.personalKey_home == 'homekey' and values.keyOwner_home == 'Alpha', "home's parked pair survives")
-- Choosing home again does the same, and home's key goes live.
stopped()
assert(identity.switch(store, 'home', 'home') == nil and values.personalKey == 'homekey' and values.keyOwner == 'Alpha')
assert(values.personalKey_home == nil, 'the recovered pair lives in one place')
-- With no good parked copy to recover, the unfinished pair is left for Save; nothing is parked.
stopped(); values.personalKey_home, values.keyOwner_home = 'homekey', identity.PENDING
assert(identity.switch(store, 'home', 'scratch') == nil and values.personalKey == 'scratchkey' and values.keyOwner == 'Alpha')
assert(values.personalKey_home == 'homekey' and values.keyOwner_home == identity.PENDING, 'nothing parked over it')
-- A parked pair that can't be read stops the switch.
stopped(); broken['get:keyOwner_home'] = true
assert(identity.switch(store, 'home', 'scratch') == "Couldn't switch servers; try again"); broken['get:keyOwner_home'] = nil
assert(values.personalKey_home == 'homekey' and values.keyOwner_home == 'Alpha' and values.server == 'home')

-- Save refuses a key already saved for another character, on this server or parked for another.
for k in pairs(values) do values[k] = nil end
values.server = 'scratch'; who = 'Alpha'
assert(identity.save(store, 'alphakey') == nil and values.keyOwner == 'Alpha')
who = 'Bravo'
assert(identity.save(store, 'alphakey') == identity.OTHERS and values.keyOwner == 'Alpha', "Alpha's key is not Bravo's")
assert(identity.switch(store, 'scratch', 'home') == nil and values.personalKey_scratch == 'alphakey')
assert(identity.save(store, 'alphakey') == identity.OTHERS and values.personalKey == nil, 'a parked copy counts too')
assert(identity.save(store, 'bravokey') == nil and values.keyOwner == 'Bravo', "Bravo's own key saves")
who = 'Alpha'; assert(identity.save(store, 'alphakey') == nil and values.keyOwner == 'Alpha', 'the owner may save it again')
-- Saved keys that can't be read refuse too: one of them might be that key.
who = 'Bravo'; broken['get:personalKey_scratch'] = true
assert(identity.save(store, 'newkey') == identity.UNCHECKED and values.personalKey == 'alphakey'); broken['get:personalKey_scratch'] = nil
Plugin = nil

-- A Save that stops after keyOwner turned PENDING: keySaving still says whose the key being saved
-- and the key being replaced are, so Save on another character refuses both, and saving again on
-- the right character finishes it. A PENDING key that record doesn't name is nobody's until Forget.
for k in pairs(values) do values[k] = nil end
values.server = 'home'
who = 'Bravo'; assert(identity.save(store, 'bravokey') == nil and values.keySaving == nil, 'a finished Save leaves no record')
broken['set:personalKey'] = true
who = 'Alpha'; assert(identity.save(store, 'alphakey') ~= nil); broken['set:personalKey'] = nil
assert(values.personalKey == 'bravokey' and values.keyOwner == identity.PENDING)
assert(not values.keySaving:find('key', 1, true), 'only hashes of the keys are recorded')
who = 'Charlie'; assert(identity.save(store, 'bravokey') == identity.OTHERS, "Bravo's key stays Bravo's mid-save")
who = 'Bravo'; assert(identity.save(store, 'bravokey') == nil and values.keyOwner == 'Bravo', 'its owner can save it again')
local calls = 0
broken['set:keyOwner'] = function() calls = calls + 1; return calls == 2 end
who = 'Alpha'; assert(identity.save(store, 'alphakey') ~= nil); broken['set:keyOwner'] = nil
assert(values.personalKey == 'alphakey' and values.keyOwner == identity.PENDING)
who = 'Charlie'; assert(identity.save(store, 'alphakey') == identity.OTHERS, "Alpha's unfinished key can't be claimed")
assert(values.personalKey == 'alphakey' and values.keyOwner == identity.PENDING)
who = 'Alpha'; assert(identity.save(store, 'alphakey') == nil and values.keyOwner == 'Alpha' and values.keySaving == nil)
values.keyOwner = identity.PENDING
who = 'Charlie'; assert(identity.save(store, 'alphakey') == identity.UNSETTLED, 'no record: nobody claims it')
who = 'Alpha'; assert(identity.save(store, 'alphakey') == identity.UNSETTLED)
values.keySaving = 'stale'; assert(store:forget() and values.keySaving == nil and values.personalKey == nil, 'Forget clears the record')
who = 'Charlie'; assert(identity.save(store, 'alphakey') == nil and values.keyOwner == 'Charlie')
print('server key tests passed')
