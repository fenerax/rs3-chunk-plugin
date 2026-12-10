-- The real plugin against two loopback pickers, driven by tests/scratch-sync.mjs (run that file;
-- this one only works under it). The client mock is lifecycle.lua's; HTTPRequest is new: each
-- request the plugin builds goes, as built, to a scratch picker over real HTTP, and its reply
-- comes back to the plugin's own callback. A reply can be held back and delivered later, as a
-- late answer from a session the plugin has since dropped.
-- The scenario runs as a coroutine. It yields {op = ...} whenever it needs the driver (HTTP, a
-- look at a picker's save, a partner's move, a picker stopped or started); step() resumes it.
local json = require('json')
local values, handlers, logs, windows, views, requests = {}, {}, {}, {}, {}, {}
local broken = {}
local function db(op, k) if broken[op .. ':' .. k] then error('storage unavailable') end end
PersistentDB = {CheckExists = function(_, k) db('get', k); return values[k] ~= nil end,
  Delete = function(_, k) db('delete', k); values[k] = nil end}
for _, kind in ipairs({'Bool', 'Int', 'String'}) do
  PersistentDB['Get' .. kind] = function(_, k) db('get', k); return values[k] end
  PersistentDB['Set' .. kind] = function(_, k, v) db('set', k)
    if kind == 'String' and type(v) == 'string' then v = v:match('^[^\0]*') end
    values[k] = v; return true end
end
Event = setmetatable({}, {__index = function(t, k)
  local event = {Subscribe = function(ref, fn) handlers[k] = {ref = ref, fn = fn} end,
    Unsubscribe = function(ref) assert(handlers[k].ref == ref); handlers[k] = nil end}
  rawset(t, k, event); return event
end})
local function emit(name, event) assert(handlers[name], name); handlers[name].fn(event or {}) end
local function component(parent, opts)
  opts = opts or {}
  local c = {width = opts.width or 100, height = opts.height or 24, x = opts.x or 0, y = opts.y or 0,
    content = opts.text or '', children = {}}
  function c:SetPos(x, y) self.x = x; self.y = y end
  function c:SetSize(w, h) self.width = w; self.height = h end
  function c:Destroy() self.destroyed = true end
  function c:SetText(text) self.content = text end
  function c:GetText() return self.content end
  if parent then parent.children[#parent.children + 1] = c end
  return c
end
local function host(parent, opts, isWindow)
  local h = component(nil, opts); h.parent = parent; h.root = component(nil, opts); h.closeButton = {}
  h.title = opts.title; h.options = opts
  function h:SetTitle(t) self.title = t end
  function h:AddText(v) return component(self, type(v) == 'string' and {text = v} or v) end
  function h:AddTitle(t) return self:AddText(t) end
  function h:AddSimpleButton(text, action, o) local b = component(self, {text = text}); b.action = action; b.options = o; return b end
  function h:AddTabs(tabs) self.tabs = tabs; return {GetPage = function() return self end} end
  function h:AddColourPicker(o)
    local p = component(self, o); p.options = o; p.value = o.value
    function p:SetValue(v) self.value = v end
    return p
  end
  function h:AddTextField(o) local c = component(self, o); c.placeholder = o.placeholder; return c end
  function h:AddComboBox(o) local b = component(self, o); b.options = o; return b end
  function h:AddCheckboxButton(choices, o)
    self.groups = self.groups or {}; self.groups[#self.groups + 1] = {choices = choices, options = o}
  end
  if isWindow then windows[#windows + 1] = h else views[#views + 1] = h end
  return h
end
local root = component(nil, {width = 1400, height = 900})
ui = {Interfaces = {GetComponent = function() return root end}, TextContentVisibilityMode = {VISIBLE = 0}}
id = {Component = {TOPLEVEL_V2__PLUGIN_BUILD_LAYER_TOP = 1}, Quest = {}}
prettyui = {Window = {new = function(p, o) return host(p, o, true) end},
  SimpleView = {new = function(p, o) return host(p, o, false) end},
  SimpleButton = {new = function(p, _, action, o) local b = component(p, o); b.action = action; return b end}}
PluginPermissions = {httpAccess = 1}
Chat = {AddMessage = function() end}
-- The manifest's two servers; the driver maps each name to its loopback picker.
Plugin = {urls = {scratch = {name = 'scratch'}, home = {name = 'home'}},
  HasPermission = function(p) assert(p == 1); return true end}
log = function(line) logs[#logs + 1] = line end
GameState = {GAME = 30}
local who = 'Alpha'
local sq = {x = 53, z = 45}
Player = {IsAvailable = function() return true end,
  GetEntity = function() return {displayName = who, isValid = true, coordGrid = {mapSquareX = sq.x, mapSquareZ = sq.z, level = 0}} end,
  GetLevelUncapped = function() return 10 end, GetXPUncapped = function() return 1000 end}
SkillType = {FromID = function(n) return 'skill' .. n end}
for n, name in ipairs({'ATTACK', 'DEFENCE', 'STRENGTH', 'HITPOINTS', 'RANGED', 'PRAYER', 'MAGIC', 'COOKING', 'WOODCUTTING',
  'FLETCHING', 'FISHING', 'FIREMAKING', 'CRAFTING', 'SMITHING', 'MINING', 'HERBLORE', 'AGILITY', 'THIEVING', 'SLAYER', 'FARMING',
  'RUNECRAFTING', 'HUNTER', 'CONSTRUCTION', 'SUMMONING', 'DUNGEONEERING', 'DIVINATION', 'INVENTION', 'ARCHAEOLOGY', 'NECROMANCY'}) do
  SkillType[name] = n - 1
end
QuestType = {NORMAL = 0}
config = {Quest = {Q = {id = 1, type = 0, name = 'Mock quest', hasStartedQuest = false, hasFinishedQuest = true, masterQuestVars = {}}},
  Achievement = {A = {id = 11, name = 'Mock achievement', category = 3, subCategory = -1, progress = -2}},
  Inv = {}}
World = {IsRegion = function() return false end, GetGroundHeight = function() return 1500, true end}
local shapes = {}
Vector3 = {new = function(x, y, z) return {x = x, y = y, z = z} end}
ShapeData = {new = function() return {} end}
ShapeList = {GetInstance = function(n) return shapes[n] end, CreateInstance = function(n)
  local i = {isValid = true, visible = true, SetShapeData = function(self, d) self.data = d; return true end}; shapes[n] = i; return i
end, DestroyInstance = function(i) i.isValid = false; for k, v in pairs(shapes) do if v == i then shapes[k] = nil end end; return true end}
-- Containers by the classic fallback ids (93 backpack, 94 worn); each item one per slot.
local invs = {}
Inventory = {Find = function(which) return invs[which] end}
local function container(...)
  local rows = {...}
  return {slotCount = #rows, isValid = true, GetSlot = function(_, i)
    local row = rows[i]
    return row and {obj = {id = row[1], name = row[2]}, count = 1} or nil
  end}
end
-- Requests as the plugin builds them: the manifest handle names the server; headers, method and
-- body are what the plugin set.
HTTPRequest = {new = function(handle, path)
  local r = {n = #requests + 1, server = type(handle) == 'table' and handle.name or nil, path = path, headers = {}}
  function r:AddHeader(k, v) self.headers[k] = v end
  function r:Cancel() self.cancelled = true end
  function r:Get(cb) self.method = 'GET'; self.callback = cb end
  function r:Post(body, cb) self.method = 'POST'; self.body = body; self.callback = cb end
  requests[#requests + 1] = r
  return r
end}

local REPORT, STATUS = '/api/plugin/v1/report', '/api/plugin/v1/status'
local function yield(op) return coroutine.yield(op) end
local function plain(v) if v == json.null then return nil end return v end

-- The network. `hold(r)` (set by a phase) keeps a reply back: the picker has processed the
-- request, but the plugin hears nothing until deliver(r).
local hold = nil
local function deliver(r)
  assert(r.reply and not r.delivered, 'one reply per request')
  r.delivered = true
  r.callback(r.reply)
end
local function flush()
  local batch = json.array()
  for _, r in ipairs(requests) do
    if r.callback and not r.performed then
      r.performed = true
      -- Dropped before it left: the client never sends it.
      if not r.cancelled then
        batch[#batch + 1] = {n = r.n, server = r.server, path = r.path, method = r.method,
          headers = r.headers, body = r.body}
      end
    end
  end
  if #batch == 0 then return end
  local results = yield({op = 'http', requests = batch})
  for _, row in ipairs(batch) do
    local r, res = requests[row.n], results[tostring(row.n)]
    r.sent = true
    r.reply = {responseCode = res.code, data = plain(res.data), failed = plain(res.failed),
      errorInfo = plain(res.errorInfo), header = {Date = plain(res.date), ['Retry-After'] = plain(res.retryAfter)}}
    if hold and hold(r) then r.held = true else deliver(r) end
  end
end
local function body(r) return r.body and json.decode(r.body) or nil end
local function tick(dt)
  emit('Draw', {timeDeltaSecs = dt or 1.1}); emit('ServerLogic'); emit('Logic')
  flush()
end
-- Logic redraws once per plugin second; a reply delivered after a tick shows on the next one.
local function render() emit('Draw', {timeDeltaSecs = 1}); emit('Logic') end
local function waitFor(what, test, limit)
  for _ = 1, limit or 120 do
    tick()
    if test() then return end
  end
  error('timed out waiting for: ' .. what, 2)
end
local function sentSince(n, test)
  local out = {}
  for i = n + 1, #requests do
    local r = requests[i]
    if r.sent and (not test or test(r)) then out[#out + 1] = r end
  end
  return out
end
local function withKey(key) return function(r) return r.headers.Authorization == 'Bearer ' .. key end end

-- The panel and the hub's settings page, found the way lifecycle.lua finds them.
local function panelWindow()
  for i = #windows, 1, -1 do
    local t = windows[i].title or ''
    if not windows[i].destroyed and (t == 'Chunk Picker' or t:find(' · ') or t:find('^Chunk %d')) then return windows[i] end
  end
end
local function panelText()
  local w, lines = panelWindow(), {}
  for _, c in ipairs(w and w.children or {}) do lines[#lines + 1] = tostring(c.content) end
  return table.concat(lines, ' | ')
end
local function shows(text) return panelText():find(text, 1, true) ~= nil end
local function hubView()
  for i = #views, 1, -1 do
    for _, c in ipairs(views[i].children) do if c.content == 'Open in a bigger window' then return views[i] end end
  end
end
local function find(match)
  for _, c in ipairs(hubView().children) do if match(c) then return c end end
end
local function pick(name)
  local button = find(function(c) return c.content == name and c.action end)
  assert(button, 'server button ' .. name); button.action()
end
local function paste(key)
  find(function(c) return c.placeholder and c.placeholder:find('key') end).content = key
  find(function(c) return c.content == 'Save & connect' end).action()
end
local function checkbox(name, value)
  for _, g in ipairs(hubView().groups) do
    for _, c in ipairs(g.choices) do if c.value == name then return g.options.onChange(nil, nil, name, value) end end
  end
  error('no checkbox ' .. name)
end

-- The plugin's own journals as stored: id -> {owner, destination, events, sealed}.
local function journals()
  local out = {}
  for _, jid in ipairs(json.decode(values.itemJournals or '[]')) do
    local text = values['itemJournal.' .. jid]
    if text then out[jid] = json.decode(text) end
  end
  return out
end
local function journalEvents(jid)
  local text = values['itemJournal.' .. jid]
  return text and json.decode(text).events or nil
end
-- Whether a picker's save holds item `item` for player `member` in `file` (a sidecar name).
local function holds(saved, file, member, item)
  local doc = plain(saved.sidecars[file])
  local player = doc and doc.players[member]
  return player ~= nil and player.items[tostring(item)] ~= nil
end
local function inspect(server) return yield({op = 'inspect', server = server}) end
-- A report body's journal: its id and the item ids of its events.
local function journalOf(r)
  local b = body(r)
  local items = b and plain(b.items)
  if not items then return nil end
  local ids = {}
  for _, e in ipairs(items.journal.events) do ids[#ids + 1] = e[2] end
  return items.journal.id, ids, items
end
local function carries(r, jid, item)
  local id, ids = journalOf(r)
  if not id then return false end
  if jid and id == jid then return true end
  for _, n in ipairs(ids) do if n == item then return true end end
  return false
end
-- Whether any of the plugin's stored journals still holds an event for `item`.
local function journalHas(item)
  for _, j in pairs(journals()) do
    for _, e in ipairs(j.events) do if e[2] == item then return true end end
  end
  return false
end
-- Whether a report's worn snapshot lists `item`.
local function wornIn(r, item)
  local _, _, items = journalOf(r)
  for _, row in ipairs(items and plain(items.worn) or {}) do if row[2] == item then return true end end
  return false
end
-- Whether `task` is ticked for `member` in an inspected save.
local function completed(saved, member, task)
  for _, m in ipairs(saved.state.members) do
    if m.id == member then
      for _, t in ipairs(m.completedTasks or {}) do if t == task then return true end end
    end
  end
  return false
end
-- The hub's settings page as one line, for before/after comparisons.
local function hubText()
  local lines = {}
  for _, c in ipairs(hubView().children) do lines[#lines + 1] = tostring(c.content) end
  return table.concat(lines, ' | ')
end
-- A plugin reload, as the client does it: shutdown, then a fresh copy of every plugin module
-- over the same stored values.
local preloaded = {}
local function reload()
  PluginShutdown()
  for name in pairs(package.loaded) do if not preloaded[name] then package.loaded[name] = nil end end
  require('main')
  emit('SettingsLayerReady', {component = root})
end
-- Deep equality of decoded JSON, naming the first path that differs.
local function same(a, b, path)
  path = path or '$'
  if type(a) ~= type(b) then return false, path end
  if type(a) ~= 'table' then return a == b, path end
  for k, v in pairs(a) do
    local ok, where = same(v, b[k], path .. '.' .. tostring(k))
    if not ok then return false, where end
  end
  for k in pairs(b) do if a[k] == nil then return false, path .. '.' .. tostring(k) end end
  return true
end

local function scenario()
  local checks = {}
  local function check(cond, what) assert(cond, what); checks[#checks + 1] = what end
  local MACE, HATCHET = 'rs3:goal:equipment:000654', 'rs3:goal:equipment:0009f8'
  local keys = yield({op = 'keys'})
  emit('SettingsLayerReady', {component = root})

  -- 1. Alpha saves its scratch key and wears a chainbody: the picker holds it and the plugin's
  -- journal drains.
  invs[93] = container({857, 'Yew shortbow'})
  invs[94] = container({34830, 'Gud raider chainbody'})
  pick('scratch'); paste(keys.alpha)
  local start = #requests
  waitFor('Alpha\'s first item report to be acknowledged', function()
    for jid, j in pairs(journals()) do
      if j.owner == 'Alpha' and #j.events == 0 and #sentSince(start, function(r) return carries(r, jid) end) > 0 then return true end
    end
  end)
  local saved = inspect('scratch')
  check(holds(saved, 'plugin-items.json', 'synthetic', 34830), 'a live report reaches the picker\'s live item evidence')
  check(shows('Synthetic third: no recent report'), 'the partner line before the partner reports')

  -- 2. World hop with a reply still out. The partner moves just before the old session's last
  -- report, so that reply names a partner chunk the panel has never shown. It lands while the new
  -- session's first report is still out, when only the request generation tells them apart; the
  -- new reply then lands as usual.
  yield({op = 'partner', x = 50, z = 50})
  local stale
  hold = function(r) if not stale and r.path == REPORT and body(r).position.z == 46 then stale = r; return true end end
  sq.z = 46
  waitFor('a report from z=46', function() return stale ~= nil end)
  hold = nil
  emit('GameStateChanged', {newState = 37})
  check(stale.cancelled, 'a world hop drops the request under way')
  yield({op = 'partner', x = 50, z = 51})
  local n = #requests
  for _ = 1, 5 do tick() end
  check(#requests == n and shows('Reconnecting'), 'nothing goes out during the hop')
  sq.z = 47
  local replacement
  hold = function(r) if not replacement and r.path == REPORT and body(r).position.z == 47 then replacement = r; return true end end
  emit('GameStateChanged', {newState = 30})
  waitFor('the new session\'s report from z=47', function() return replacement ~= nil end)
  hold = nil
  render()
  local during, seq, kept = panelText(), values.sequence, journals()
  check(not during:find('Synthetic Lumbridge', 1, true), 'the panel never showed the old reply\'s partner chunk: ' .. during)
  n = #requests
  deliver(stale); render()
  check(panelText() == during, 'the old session\'s late reply leaves the panel as it was: ' .. panelText())
  check(same(journals(), kept) and #requests == n and values.sequence == seq,
    'and changes no journal, sends nothing and moves no sequence')
  deliver(replacement); render()
  check(shows('Synthetic third: Chunk 12851'), 'the new session\'s reply still lands, with the partner where it is now: ' .. panelText())
  local status = yield({op = 'status', server = 'scratch', member = 'synthetic'})
  check(status.chunkId == tostring(53 * 256 + 47), 'the picker keeps the new position')

  -- 3. Character hop. Alpha's report of an axe is answered only once Bravo has logged in on the
  -- same client, saved a key of its own and has its first request out.
  invs[94] = container({34830, 'Gud raider chainbody'}, {34828, 'Gud raider axe'})
  emit('InventoryUpdated', {})
  local late
  hold = function(r) if not late and carries(r, nil, 34828) then late = r; return true end end
  waitFor('Alpha\'s report of the axe', function() return late ~= nil end)
  hold = nil
  local alphaJournal = journalOf(late)
  check(journalEvents(alphaJournal) and #journalEvents(alphaJournal) == 1, 'the axe waits in Alpha\'s journal')
  emit('GameStateChanged', {newState = 37})
  who = 'Bravo'
  invs[94] = container({34834, 'Gud raider helm'})
  emit('GameStateChanged', {newState = 30})
  n = #requests
  for _ = 1, 3 do tick() end
  check(shows(require('identity').MISMATCH), 'Bravo is paused on Alpha\'s key: ' .. panelText())
  check(#requests == n, 'nothing goes out for Bravo on Alpha\'s key')
  -- Save & connect checks the new key at once; that check is Bravo's first request.
  local bravoFrom, first = #requests, nil
  hold = function(r) if not first and withKey(keys.bravo)(r) then first = r; return true end end
  paste(keys.bravo)
  waitFor('Bravo\'s first request', function() return first ~= nil end)
  hold = nil
  render()
  local hub
  during, hub, kept = panelText(), hubText(), journals()
  deliver(late); render()
  check(panelText() == during and hubText() == hub, 'Alpha\'s late reply leaves Bravo\'s panel and settings as they were: '
    .. panelText() .. ' / ' .. hubText())
  check(same(journals(), kept), 'and changes no journal')
  local alphaSlot = journals()[alphaJournal]
  check(alphaSlot and alphaSlot.sealed and #alphaSlot.events == 1 and alphaSlot.events[1][2] == 34828,
    'the axe stays in Alpha\'s sealed journal')
  deliver(first); render()
  check(first.path == STATUS and hubText():find('Connected as Synthetic second', 1, true) and not shows(require('identity').MISMATCH),
    'Bravo\'s own connection check still lands: ' .. panelText())
  waitFor('Bravo\'s helm at the picker', function()
    return #sentSince(bravoFrom, function(r) return carries(r, nil, 34834) and r.delivered end) > 0
      and holds(inspect('scratch'), 'plugin-items.json', 'synthetic2', 34834)
  end)
  for _, r in ipairs(sentSince(bravoFrom, withKey(keys.bravo))) do
    check(not carries(r, alphaJournal, 34828) and not carries(r, nil, 34830), 'Bravo\'s reports carry nothing of Alpha\'s journal')
  end
  saved = inspect('scratch')
  check(not holds(saved, 'plugin-items.json', 'synthetic2', 34828) and not holds(saved, 'plugin-items.json', 'synthetic2', 34830),
    'the picker files none of Alpha\'s items under Bravo')
  check(not holds(saved, 'plugin-items.json', 'synthetic', 34834), 'nor Bravo\'s under Alpha')

  -- 4. Alpha back, now on the home picker with a key of its own there. Home is the control save
  -- for step 7: live evidence of a mace and a hatchet ticks their goals there.
  emit('GameStateChanged', {newState = 10}); who = 'Alpha'
  invs[94] = container({1205, 'Bronze dagger'}, {1420, 'Iron mace'}, {1359, 'Rune hatchet'})
  emit('GameStateChanged', {newState = 30})
  for _ = 1, 2 do tick() end
  check(shows(require('identity').MISMATCH), 'Alpha is paused on Bravo\'s key')
  local homeFrom = #requests
  pick('home'); paste(keys.alphaHome)
  waitFor('Alpha\'s items at the home picker', function()
    local home = inspect('home')
    return holds(home, 'plugin-items.json', 'synthetic', 1205) and completed(home, 'synthetic', MACE)
      and completed(home, 'synthetic', HATCHET)
  end)
  check(true, 'live evidence of the mace and the hatchet ticks their goals in the control save')
  for _, r in ipairs(sentSince(homeFrom, function(r) return r.server == 'home' end)) do
    check(not carries(r, alphaJournal, 34828), 'the home picker never gets the scratch journal')
  end
  check(not holds(inspect('home'), 'plugin-items.json', 'synthetic', 34828), 'nor the axe it holds')
  check(journals()[alphaJournal] ~= nil, 'the scratch journal waits on disk')
  invs[94] = container({1205, 'Bronze dagger'})
  emit('InventoryUpdated', {})
  for _ = 1, 3 do tick() end

  -- 5. Back on scratch with Alpha's key: the sealed journal drains there and is deleted.
  local backFrom = #requests
  pick('scratch'); paste(keys.alpha)
  waitFor('the sealed journal to drain', function() return values['itemJournal.' .. alphaJournal] == nil end)
  local drained = sentSince(backFrom, function(r) return carries(r, alphaJournal) end)
  check(#drained > 0 and drained[1].server == 'scratch' and drained[1].headers.Authorization == 'Bearer ' .. keys.alpha,
    'the journal drains to scratch under Alpha\'s key')
  check(not values.itemJournals or not values.itemJournals:find(alphaJournal, 1, true), 'and leaves the journal list')
  for _, r in ipairs(sentSince(backFrom, function(r) return r.server == 'scratch' end)) do
    check(not carries(r, nil, 1420) and not carries(r, nil, 1359), 'scratch never gets the home journal\'s mace or hatchet')
  end

  -- 6a. A reply that never comes: the plugin times out and retries. The stuck reply lands while
  -- the retry is still out, and changes nothing; the retry then lands as usual.
  for _ = 1, 3 do tick() end
  local stuck
  hold = function(r) if not stuck and r.path == REPORT and body(r).position.z == 48 then stuck = r; return true end end
  sq.z = 48
  waitFor('a report from z=48', function() return stuck ~= nil end)
  hold = nil
  yield({op = 'partner', x = 50, z = 52})
  waitFor('the stuck report to time out', function() return shows('Can\'t reach the picker') end, 40)
  local retry
  hold = function(r) if not retry and r.path == REPORT and body(r).position.z == 48 then retry = r; return true end end
  waitFor('a retried report from z=48', function() return retry ~= nil end)
  hold = nil
  render()
  during, seq, kept = panelText(), values.sequence, journals()
  n = #requests
  deliver(stuck); render()
  check(panelText() == during and same(journals(), kept) and #requests == n and values.sequence == seq,
    'the timed-out reply, landing while the retry is out, changes nothing: ' .. panelText())
  deliver(retry); render()
  check(shows('Synthetic third: Chunk 12852') and not shows('Can\'t reach'), 'the retry still lands, with the partner\'s new chunk: ' .. panelText())

  -- 6b. The picker goes away and comes back. While it is down Alpha puts a shield on and takes it
  -- off again, so only the journal knows. After the restart the shield reaches the picker as a
  -- journal event, not in the worn snapshot, and leaves the plugin's storage once acknowledged.
  -- With `reloaded`, the plugin also reloads before the picker returns.
  local function offline(item, name, reloaded)
    yield({op = 'stop', server = 'scratch'})
    local from = #requests
    invs[94] = container({1205, 'Bronze dagger'}, {item, name})
    emit('InventoryUpdated', {})
    waitFor('the ' .. name .. ' in Alpha\'s journal', function() return journalHas(item) end)
    invs[94] = container({1205, 'Bronze dagger'})
    emit('InventoryUpdated', {})
    waitFor('reports to fail', function()
      return #sentSince(from, function(r) return r.reply.responseCode == 0 end) >= 2 and shows('Can\'t reach the picker; retrying')
    end)
    if reloaded then
      reload()
      check(journalHas(item), 'the ' .. name .. ' survives a plugin reload in storage')
      for _ = 1, 3 do tick() end
    end
    yield({op = 'start', server = 'scratch'})
    waitFor('the ' .. name .. ' at the restarted picker', function()
      return not shows('Can\'t reach') and holds(inspect('scratch'), 'plugin-items.json', 'synthetic', item)
    end, 200)
    local arrived = sentSince(from, function(r) return r.delivered and r.reply.responseCode == 200 and carries(r, nil, item) end)
    check(#arrived > 0, 'the ' .. name .. ' arrives as a journal event' .. (reloaded and ' after a reload' or ''))
    for _, r in ipairs(sentSince(from, function(r) return r.reply.responseCode == 200 end)) do
      check(not wornIn(r, item), 'and never in the worn snapshot')
    end
    waitFor('the ' .. name .. ' to leave the plugin\'s storage', function() return not journalHas(item) end)
  end
  offline(34832, 'Gud raider shield', false)
  offline(46845, 'Rune full helm + 3', true)

  -- 7. Beta and unknown-world reports: evidence goes to the picker's beta and unknown journals,
  -- and the goals that the same live evidence ticked at home stay open here.
  for _ = 1, 5 do tick() end
  local baseline = inspect('scratch')
  check(not completed(baseline, 'synthetic', MACE) and not completed(baseline, 'synthetic', HATCHET), 'both goals start open on scratch')
  checkbox('beta', true)
  invs[94] = container({1205, 'Bronze dagger'}, {1420, 'Iron mace'})
  emit('InventoryUpdated', {})
  n = #requests
  waitFor('the mace in the beta journal', function()
    return holds(inspect('scratch'), 'plugin-item-journal-beta.json', 'synthetic', 1420)
  end)
  local betaReports = sentSince(n, function(r) return r.path == REPORT end)
  local skills = false
  for _, r in ipairs(betaReports) do
    check(body(r).world.beta == true, 'every report after the tick says beta')
    skills = skills or plain(body(r).skills) ~= nil
  end
  check(skills, 'a beta report carried levels')
  for _ = 1, 3 do tick() end
  local after = inspect('scratch')
  check(not completed(after, 'synthetic', MACE), 'beta evidence of the mace leaves its goal open')
  local ok, where = same(baseline.state, after.state)
  check(ok, 'beta reports leave the save\'s state as it was (first difference at ' .. tostring(where) .. ')')
  ok, where = same(baseline.sidecars['plugin-items.json'], after.sidecars['plugin-items.json'])
  check(ok, 'and the live item evidence (first difference at ' .. tostring(where) .. ')')
  -- An unreadable setting pauses reports; an item worn then is journalled for no known world and
  -- reaches only the unknown-world journal.
  broken['get:beta'] = true
  for _ = 1, 2 do tick() end
  check(shows('Couldn\'t read the beta world setting'), 'an unreadable beta setting pauses reports')
  n = #requests
  invs[94] = container({1205, 'Bronze dagger'}, {1359, 'Rune hatchet'})
  emit('InventoryUpdated', {})
  for _ = 1, 4 do tick() end
  check(#requests == n, 'nothing goes out while the setting can\'t be read')
  local unknownEvent = false
  for _, j in pairs(journals()) do
    for _, e in ipairs(j.events) do if e[2] == 1359 and e[4] == 'unknown' then unknownEvent = true end end
  end
  check(unknownEvent, 'the hatchet is journalled for an unknown world')
  invs[94] = container({1205, 'Bronze dagger'})
  emit('InventoryUpdated', {})
  for _ = 1, 4 do tick() end
  broken['get:beta'] = nil
  checkbox('beta', false)
  waitFor('the hatchet in the unknown-world journal', function()
    return holds(inspect('scratch'), 'plugin-item-journal-unknown.json', 'synthetic', 1359)
  end)
  for _ = 1, 3 do tick() end
  after = inspect('scratch')
  check(not completed(after, 'synthetic', HATCHET), 'unknown-world evidence of the hatchet leaves its goal open')
  ok, where = same(baseline.state, after.state)
  check(ok, 'unknown-world evidence leaves the state as it was (first difference at ' .. tostring(where) .. ')')
  check(not holds(after, 'plugin-items.json', 'synthetic', 1359) and not holds(after, 'plugin-items.json', 'synthetic', 1420),
    'neither beta nor unknown items reach the live evidence')

  check(#logs == 0, 'no event handler failed: ' .. table.concat(logs, ' | '))
  return #checks .. ' checks over ' .. #requests .. ' plugin requests: world hop, character hop, two pickers, '
    .. 'timeout, restart and reload, beta and unknown worlds against a live control'
end

local co = coroutine.create(scenario)
for name in pairs(package.loaded) do preloaded[name] = true end
require('main')
function step(input)
  local ok, out = coroutine.resume(co, json.decode(input))
  if not ok then return json.encode({error = tostring(out) .. ' [panel: ' .. panelText() .. ']'}) end
  if coroutine.status(co) == 'dead' then return json.encode({done = true, summary = out}) end
  return json.encode(out)
end
