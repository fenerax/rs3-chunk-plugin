-- Chunk Picker companion. Own-player observations only; never executes game commands.
-- Wires the modules to client events: reads on ServerLogic, sends reports through net.lua,
-- and keeps the panel, Home page, windows and chunk shading up to date.
local store = require("store").new(PersistentDB)
local storeGet = function(...) return store:get(...) end
local location = require("location")
local access = require("access")
local progressModule = require("progress")
local progress = progressModule.new()
local achievements = require("achievements").new()
local items = require("items").new(store)
local bank = require("bank").new()
local sync = require("sync").new()
local shadingModule = require("shading")
local shading = shadingModule.new({
  enabled = function() return store:get("shadeChunks", "Bool", true) end,
  style = function() return shadingModule.style(function(...) return store:get(...) end) end,
})
local warning = require("warning").new(store)
local identity = require("identity").new(store)
local netModule = require("net")
local tasksModule = require("tasks")
-- Windows and pages, created below once the callbacks they need exist.
local panel, settings, settingsWindow, diagnostics, home
-- A window that was never moved opens beside the panel.
local tasksWindow = tasksModule.new(store, {anchor = function() return panel:geometry() end})
-- Chunk names seen in any status or task reply this session, so a chunk crossed into by
-- `nearby` alone is still shown by name.
local chunkNames = access.names()
-- Timing, in seconds.
local SYNC_NOW_GAP = 10       -- Sync now presses count this far apart (inside the picker's rate limit)
local DIAGNOSTICS_EVERY = 60  -- diagnostics ride along with an ordinary report at most this often
-- GameStateChanged's in-game state. The GameState enum may not be exposed as a global, so its
-- GAME value (30, see docs/api-notes.md) is the fallback.
local GAME_STATE_FALLBACK = 30
-- Settings that change what goes to the picker: changing one reconnects and resends everything.
-- Every other toggle (warnLocked, warnRoll, showPartner) is read again at the next render.
local RECONNECT_SETTINGS = {beta = true, sendSkills = true, sendQuests = true,
  sendAchievements = true, sendItems = true}

-- When the task list was last asked for, for which reported chunk, and the "All active" row it
-- started at.
local tasksAt = -1000
local tasksChunk = nil
local tasksFrom = 0
-- The plugin clock in seconds, advanced by Draw.
local now = 0
-- False once PluginShutdown has run; event handlers then do nothing.
local alive = true
-- The player's map square (or nil) and the reason the panel shows while there is none.
local position = nil
local reason = "Waiting for login"
-- Logged in to the game.
local playing = false
-- Event subscriptions to undo at shutdown, and handlers already logged as failing.
local subscriptions = {}
local warned = {}
local net = netModule.new({
  sequence = store:get("sequence", "Int", 0),
  now = function() return now end,
  saveSequence = function(n) store:set("sequence", "Int", n) end,
})

-- Event handlers run inside pcall, and each failing one is logged once rather than every tick.
local function guard(name, fn)
  return function(event)
    if not alive then return end
    local ok = pcall(fn, event)
    if not ok and not warned[name] then
      warned[name] = true
      log("Chunk Picker: " .. name .. " unavailable; see Diagnostics")
    end
  end
end
local function subscribe(name, fn)
  local ok = pcall(function()
    local event = Event[name]
    if not event then return end
    local ref = "chunk-picker-" .. name
    event.Subscribe(ref, guard(name, fn))
    subscriptions[#subscriptions + 1] = {event = event, ref = ref}
  end)
  if not ok then log("Chunk Picker: event unavailable: " .. name) end
end
local function permission(name)
  local ok, allowed = pcall(function()
    return Plugin.HasPermission(PluginPermissions[name or "httpAccess"])
  end)
  return ok and allowed == true
end
local permissionEvents = {}

-- The API can't tell a beta world from a live one, so the player says so in Settings. Off by
-- default: Hub players are on live worlds, and testers tick it before playing on beta. A
-- setting that can't be read gives nil, and reports pause rather than guess live.
local function onBeta()
  local ok, value = store:read("beta", "Bool")
  if not ok then return nil end
  return value == true
end
local function worldEnv()
  local beta = onBeta()
  if beta == nil then return "unknown" end
  return beta and "beta" or "live"
end
-- The `world` field of a report. The public API exposes no current-world number, so `id` is
-- always 1: a fixed channel name the picker expects, not a game world. Only `beta` varies, so the
-- picker can tell a beta copy of a character from the live one. No account or character
-- identifier is sent.
local function world()
  local beta = onBeta()
  if beta == nil then return nil end
  return {id = 1, beta = beta}
end

-- The server handle and key to report with, or nil, nil and the reason the panel shows instead.
local function connection()
  if not permission() then return nil, nil, "Allow web access in the plugin's permissions to connect" end
  local key = store:get("personalKey", "String", "")
  if key == "" then return nil, nil, "Open plugin Settings, paste your personal key and Save" end
  local paused = identity:check(key)
  if paused then return nil, nil, paused end
  if onBeta() == nil then return nil, nil, "Couldn't read the beta world setting; open Settings and Save" end
  local ok, handle = pcall(function() return Plugin.urls[store:server()] end)
  if not ok or not handle then return nil, nil, "Choose a manifest server in Settings" end
  return handle, key
end
-- A Sync now is in progress until the next ordinary report lands (or the connection fails).
local syncing, syncNotify = false, nil
-- The server and character the cached names and seen rolls belong to.
local pickerServer, pickerCharacter = nil, nil
-- Another server, key or character: what the last picker said (chunk names, rolls already
-- toasted) must not show for this one.
local function forgetPicker()
  chunkNames:clear()
  warning:reset(true)
end
-- Called every game tick: a server switch or a different character forgets the picker's
-- names and rolls. A character name that can't be read yet (loading) changes nothing.
local function checkPicker()
  local server = store:server()
  local character = require("identity").current()
  if pickerServer ~= nil and server ~= pickerServer then forgetPicker() end
  if character and pickerCharacter and character ~= pickerCharacter then forgetPicker() end
  pickerServer = server
  if character then pickerCharacter = character end
end
local function changed()
  net:reset()
  sync:reset()
  local notify = syncNotify
  syncing = false
  syncNotify = nil
  if notify then
    local _, _, msg = connection()
    if msg then pcall(notify, msg) end
  end
  -- Resend progress after reconnect/server/world changes; leave its review to the picker.
  if playing then
    progress:reset()
    progress:login(now)
  end
  achievements:resend()
  items:resend()
  bank:resend()
end
-- A send switch is on when saved on or never saved. One that can't be read stays off, so a
-- storage hiccup never overrides an opt-out.
local function allowed(name)
  local ok, value = store:read(name, "Bool")
  return ok and value ~= false
end
-- Sync now reads everything again and reports from the next game tick, without waiting for a
-- move or the timers. A reading the picker already holds isn't sent twice. Presses count
-- SYNC_NOW_GAP seconds apart, so they stay inside the picker's rate limit.
local lastDiagnostics = nil  -- when diagnostics last reached the picker
local syncNowAt = -1000      -- the last Sync now press that counted
-- Returns a short line for whoever pressed it (Settings shows it; Home shows "Syncing…").
-- A connection that can't send says what it needs instead of "Syncing…".
local function syncNow(notify)
  if not playing then return "Log in to sync" end
  local _, _, message = connection()
  if message then return message end
  if net.blocked then return "Key not accepted; paste a new key in Settings" end
  if net.message:find("unavailable") then return "Picker reply incomplete; retrying" end
  if not position then return reason or "Waiting for location" end
  if now - syncNowAt < SYNC_NOW_GAP then return "Already syncing; try again in a few seconds" end
  syncNowAt = now
  syncing = true
  syncNotify = type(notify) == "function" and notify or nil
  progress:reset()
  progress:login(now)
  achievements:readNow(now)
  items:readNow(now, worldEnv())
  bank:readNow(now)
  bank:clearRefusal()
  sync:force()
  lastDiagnostics = nil
  return "Syncing now…"
end
panel = require("panel").new(store, {
  openTasks = function() tasksWindow:open() end,
  openSettings = function() settingsWindow:open() end,
})
local settingsCallbacks = {
  -- A key saved, forgotten or moved, or another server: a different picker identity.
  connectionChanged = function()
    forgetPicker()
    changed()
  end,
  openWindow = function() settingsWindow:open() end,
  syncNow = syncNow,
  settingChanged = function(name)
    if name == "showPanel" then
      panel:build()
      -- Home's Show/Hide panel label is fixed when built; relabel it now.
      if home.view then home.rebuild = true end
    elseif name:find("^shade") then
      shading:update(position, net.status, now)
    elseif RECONNECT_SETTINGS[name] then
      changed()
    end
  end,
  test = function(done)
    local handle, key, message = connection()
    if not handle then
      done(message)
      return
    end
    if net.busy then
      done("Request in progress; try again shortly")
      return
    end
    if not net:ready(now) then
      done(net.message .. "; wait for retry or save a new key")
      return
    end
    done("Testing connection…")
    net:test(now, handle, key, function(ok, _, code)
      done(ok and "Connected to picker" or (net.message .. " (HTTP " .. tostring(code) .. ")"))
    end)
  end,
}
-- The same settings controls on the hub's settings page and in our own resizable window.
settings = require("settings").new(store, settingsCallbacks)
settingsWindow = require("settings").new(store, settingsCallbacks, {windowed = true})

-- Shown on the Diagnostics view of the content page, printed to the console by its Print to
-- console button, and sent to the picker.
local function diagnosticLines()
  local lines = {
    "Chunk Picker 1.0.0",
    "Stdlib: os=" .. type(os) .. " io=" .. type(io) .. " utf8=" .. type(utf8) .. " load=" .. type(load),
    "Quests: " .. progress.questMethod .. "; count=" .. progress.questCount,
    "Skills: " .. progress.skillCount .. "/" .. progressModule.SKILL_COUNT
      .. "; quest vars mapped=" .. tostring(progress.varMapped),
    "World.IsRegion: " .. tostring(World and type(World.IsRegion) == "function"),
    "Drag position saved: " .. panel.positionSaved,
    "Server reached: " .. tostring(net.serverConnected),
    "Clock: " .. (net:epoch(now) and "available" or "awaiting HTTP Date"),
    "World channel: id=1; beta=" .. (onBeta() == nil and "unreadable" or tostring(onBeta())),
    "Panel: " .. (panel.error or "ready") .. "; storage=" .. tostring(store.writeOK)
      .. "; resizable=" .. tostring(panel.resizable),
    "Payload: " .. (net.payloadWarning or "within 16 KB"),
    "Achievements: " .. achievements:describe()
      .. "; picker accepts=" .. tostring(net:accepts("achievements")),
    "Items: " .. items:describe() .. "; picker accepts=" .. tostring(net:accepts("items"))
      .. "; pouch=" .. tostring(net:accepts("pouch")) .. "; belt=" .. tostring(net:accepts("toolbelt")),
    "Bank: " .. bank:describe(now) .. "; picker accepts=" .. tostring(net:accepts("bank")),
    "Shading: " .. shading:describe(),
    "Tasks window: " .. tasksWindow:describe(),
    "Locked warning: " .. warning:describe(),
    "Home page: " .. home:describe(),
    "Key character: " .. identity:describe(),
    "Permissions now: http=" .. tostring(permission("httpAccess"))
      .. "; changes=" .. (#permissionEvents == 0 and "none" or table.concat(permissionEvents, ",")),
    "Settings page: " .. (#settings.failures == 0 and "built" or table.concat(settings.failures, "; ")),
    "Settings window: " .. (not settingsWindow.window and (settingsWindow.error and "failed" or "closed")
      or (#settingsWindow.failures == 0 and "built" or table.concat(settingsWindow.failures, "; "))),
  }
  for _, key in ipairs(require("store").keys) do
    lines[#lines + 1] = "DB " .. key .. ": " .. store:present(key)
  end
  -- Whether each server has a key of its own, never the key.
  pcall(function()
    local active, names = store:server(), {}
    for name in pairs(Plugin.urls) do names[#names + 1] = tostring(name) end
    table.sort(names)
    for i, name in ipairs(names) do
      local keyName = name == active and "personalKey" or (require("identity").parked(name))
      names[i] = name .. "=" .. store:present(keyName)
    end
    lines[#lines + 1] = "Keys by server: " .. table.concat(names, ", ")
  end)
  for i = 1, 5 do
    local entry = net.history[i]
    lines[#lines + 1] = entry and ("HTTP " .. i .. ": " .. entry.code
        .. " timedOut=" .. tostring(entry.timedOut) .. " failed=" .. tostring(entry.failed)
        .. " errorInfo=" .. entry.errorInfo)
      or ("HTTP " .. i .. ": none")
  end
  return lines
end
-- The picker shows these under the key, so they go there instead of the console.
local function pickerLines()
  local lines = diagnosticLines()
  for _, line in ipairs(shading:debugLines()) do lines[#lines + 1] = line end
  return lines
end
diagnostics = require("diagnostics").new(diagnosticLines)
home = require("home").new({
  panelShown = function() return store:get("showPanel", "Bool", true) end,
  togglePanel = function()
    store:set("showPanel", "Bool", not store:get("showPanel", "Bool", true))
    panel:build()
  end,
  openTasks = function() tasksWindow:open() end,
  openSettings = function() settingsWindow:open() end,
  syncNow = syncNow,
}, diagnostics)

-- The connection, in calm words for the panel and Home: `problem` needs the player (or at
-- least means nothing is reaching the picker), `activity` is passing. Both are nil when all is
-- well, so a healthy panel says nothing about the connection. HTTP codes and the clock check
-- stay in Diagnostics. `message` is connection()'s setup reason, if any.
-- A problem always comes before "Syncing…", which only ever describes a healthy connection.
local function connectionLines(message)
  if message then return message, nil end
  if net.blocked then return "Key not accepted; paste a new key in Settings", nil end
  if net.payloadWarning then return "Some progress is too large to send; see Diagnostics", nil end
  if playing and not net.status and net.failures > 0 then
    return net.message:find("slow down") and "Picker is busy; retrying soon" or "Can't reach the picker; retrying", nil
  end
  if playing and net.message:find("unavailable") then
    return "Picker reply incomplete; retrying", nil
  end
  if syncing then
    if not position then return reason or "Waiting for location", nil end
    return nil, "Syncing…"
  end
  if net.status or not playing then return nil, nil end
  -- A key is saved and the first answer is on its way.
  return nil, "Connecting…"
end
-- The Tasks window alone: on every render, and straight after a click in it.
local function renderTasks()
  local _, _, message = connection()
  tasksWindow:render(not message and net.tasks or nil, message or net.tasksMessage,
    position and tostring(position.chunk) or nil, reason)
end
-- Redraws the panel, the Tasks window and the Home page from the current state.
local function render()
  local _, _, message = connection()
  -- A blocked connection or one that needs the player ends a Sync now; its problem shows.
  if message or net.blocked then
    syncing = false
    if syncNotify then
      local fn = syncNotify
      syncNotify = nil
      pcall(fn, message or "Key not accepted; paste a new key in Settings")
    end
  end
  -- Only a connection that may send is trusted: a paused character's status names nothing.
  if not message then
    chunkNames:remember(net.status)
    chunkNames:remember(net.tasks)
  end
  local problem, activity = connectionLines(message)
  local summary = access.summary({position = position, reason = reason,
    status = not message and net.status or nil, names = chunkNames,
    problem = problem, activity = activity,
    showPartner = store:get("showPartner", "Bool", true), get = storeGet})
  local ok = pcall(function() panel:render(summary) end)
  if not ok then
    panel:destroy()
    panel:build()
  end
  renderTasks()
  home:refresh(summary, now)
end
local function enterGame()
  playing = true
  changed()
  achievements:login(now)
  items:login(now, worldEnv())
  bank:login(now)
  -- The panel may already be up (built at start-up or by a missed login event).
  if not panel.window then panel:build() end
end
subscribe("SettingsLayerReady", function(e) settings:mount(e.component) end)
subscribe("ContentLayerReady", function(e) home:mount(e.component) end)
subscribe("OptionalPermissionChanged", function(e)
  if #permissionEvents < 8 then
    permissionEvents[#permissionEvents + 1] = tostring(e.permissionName) .. "=" .. tostring(e.enabled)
  end
  if e.permissionName == "httpAccess" then
    changed()
    render()
  end
end)
-- Logged out, in the lobby or switching worlds: forget everything read and close the windows.
local function leaveGame()
  playing = false
  syncing = false
  position = nil
  reason = "Waiting for login"
  net:reset()
  sync:reset()
  progress:reset()
  achievements:reset()
  items:reset()
  bank:reset()
  panel:destroy()
  tasksWindow:destroy()
  warning:reset()
  shading:clear("waiting for login")
end
-- Whether a GameStateChanged state is the in-game one: GameState.GAME when the enum exists,
-- else its numeric value.
local function inGame(state)
  local ok, game = pcall(function() return GameState.GAME end)
  if ok and game ~= nil and state == game then return true end
  return tonumber(state) == GAME_STATE_FALLBACK
end
subscribe("GameStateChanged", function(e)
  if inGame(e.newState) then enterGame() else leaveGame() end
end)
-- Move windows back on screen in place; each rebuilds only if it can't be moved.
subscribe("WindowSizeChanged", function()
  panel:clamp()
  tasksWindow:clamp()
  settingsWindow:build()
end)
-- Terrain heights may load after the shading was built.
subscribe("WorldCreated", function() shading:worldChanged() end)
subscribe("WorldUpdated", function() shading:worldChanged() end)
subscribe("SkillTransmit", function(e)
  if playing then progress:skill(e, now) end
end)
subscribe("VarTransmit", function(e)
  if playing then
    progress:var(e, now)
    achievements:var(e, now)
  end
end)
for _, name in ipairs({"InventoryAdded", "InventoryUpdated", "InventoryRemoved"}) do
  subscribe(name, function(e)
    if playing then
      items:inventory(now)
      bank:inventory(e, now)
    end
  end)
end

-- ServerLogic runs once per game tick: readAll(), then at most one request. Either a report
-- (chooseReport() and sendReport(), with onReply() for the answer) or, with no report due, a
-- task list for an open Tasks window (maybeFetchTasks()). Then the shading, banners and panel
-- follow the new state.

-- Lets each reader take its turn: position, skills and quests, achievements, items and bank.
local function readAll()
  position, reason = location.read()
  sync:observe(position, now)
  progress:tick(now)
  achievements:tick(now)
  items:tick(now, worldEnv())
  bank:tick(now)
  net:tick(now)
end

-- What the next report carries. One standalone part (achievements first, then items, then bank)
-- travels alone, and only to a picker that lists that field in `accepts`. With none due, the
-- report carries the ordinary fields: skills and quests (and diagnostics, added in sendReport).
-- The position always goes. Returns {skills, quests, achievements, items, itemsKey, bank,
-- standalone, hasProgress}.
local function chooseReport()
  local choice = {}
  if allowed("sendAchievements") and net:accepts("achievements") then
    choice.achievements = achievements:pending(now)
  end
  if not choice.achievements and allowed("sendItems") and net:accepts("items") then
    choice.items, choice.itemsKey = items:pending(now, {pouch = net:accepts("pouch"),
      toolbelt = net:accepts("toolbelt"), world = net:accepts("item-journal-world")})
  end
  -- Bank parts share the items switch.
  if not choice.achievements and not choice.items and allowed("sendItems") and net:accepts("bank") then
    choice.bank = bank:pending(now)
  end
  choice.standalone = choice.achievements ~= nil or choice.items ~= nil or choice.bank ~= nil
  if not choice.standalone then
    local skills, quests = progress:pending(now, allowed("sendSkills"), allowed("sendQuests"))
    choice.skills = skills
    choice.quests = net:filterQuests(quests)
  end
  choice.hasProgress = choice.standalone or choice.skills ~= nil or choice.quests ~= nil
  return choice
end

-- Standalone parts and the module that backs off when the picker refuses one.
local STANDALONE = {{"achievements", achievements}, {"items", items}, {"bank", bank}}
-- Answers that mean the picker refused the report's content: 400 Bad Request, 413 Too Large.
local REFUSED = {[400] = true, [413] = true}

-- The picker's answer to a report. `choice` is what went (chooseReport), `reported` the position.
local function onReply(choice, reported, ok, payload, status, code)
  if ok then
    progress:ack(payload.skills, payload.quests)
    sync:ack(reported, now)
    -- The status says what the picker holds now; each module catches up from it.
    if net:accepts("achievements") then achievements:sync(status, now) end
    if net:accepts("items") then items:sync(status, now) end
    if choice.bank then bank:partSent(choice.bank, now) end
    if net:accepts("bank") then bank:sync(status, now) end
    if payload.diagnostics then lastDiagnostics = now end
    -- A Sync now is done once an ordinary report lands, after any standalone parts.
    if not choice.standalone then
      syncing = false
      sync:force(false)
      if syncNotify then
        local fn = syncNotify
        syncNotify = nil
        pcall(fn, "Synced")
      end
    end
    return
  end
  -- A refused key ends a Sync now at once, so its problem shows instead of "Syncing…".
  if code == 401 then
    syncing = false
    if syncNotify then
      local fn = syncNotify
      syncNotify = nil
      pcall(fn, "Key not accepted; paste a new key in Settings")
    end
  end
  -- A refused standalone part backs off that sender; ordinary reports just retry.
  if not REFUSED[code] or not payload then return end
  for _, entry in ipairs(STANDALONE) do
    local field, sender = entry[1], entry[2]
    if payload[field] then
      sender:refused(now)
      return
    end
  end
end

-- Sends `choice` with the current position.
local function sendReport(handle, key, reportWorld, choice)
  -- The position this report carries; the reply acknowledges it even if the player moved since.
  local reported = position
  local diagnosticsDue = not lastDiagnostics or now - lastDiagnostics >= DIAGNOSTICS_EVERY
  local lines = not choice.standalone and diagnosticsDue and pickerLines() or nil
  local result = net:report(now, {handle = handle, key = key, world = reportWorld, position = reported,
    skills = choice.skills, quests = choice.quests, diagnostics = lines,
    achievements = choice.achievements, items = choice.items, bank = choice.bank},
    function(ok, payload, status, code) onReply(choice, reported, ok, payload, status, code) end)
  -- Items count as offered only once the report has gone, not for a clock check; the reply
  -- arrives on a later tick.
  if result == "sent" and choice.items then items:sent(choice.itemsKey, now) end
end

-- With no report due, an open Tasks window may fetch its list.
local function maybeFetchTasks(handle, key)
  if not tasksWindow:isOpen() or not net:ready(now) or not net:tasksDue(now) then return end
  -- "Here" follows the chunk the picker last accepted, so refresh soon after a report moves it.
  local chunk = net.status and net.status.chunkId
  -- More/Back past the rows held asks for that page at once; a repeat of the same ask waits.
  local want = tasksWindow.wantFrom
  local since = now - tasksAt
  local due = tasksWindow.wanted                                         -- just opened
    or since >= tasksModule.REFRESH                                      -- regular refresh
    or (chunk ~= tasksChunk and since >= tasksModule.MIN_GAP)            -- the picker's chunk moved
    or (want and (want ~= tasksFrom or since >= tasksModule.MIN_GAP))    -- another page
  if not due then return end
  tasksWindow.wanted = nil
  tasksAt = now
  tasksChunk = chunk
  tasksFrom = want or (net.tasks and net.tasks.allFrom) or 0
  net:fetchTasks(now, handle, key, function() render() end, tasksFrom)
end

subscribe("ServerLogic", function()
  if not playing then
    -- In case the login GameStateChanged was missed or carried a state not recognised above.
    local ok, available = pcall(Player.IsAvailable)
    if ok and available then enterGame() else return end
  end
  readAll()
  checkPicker()
  local handle, key, message = connection()
  local choice = chooseReport()
  -- Read once per send, so a setting that fails between checks still can't go out as live.
  local reportWorld = handle and world()
  if reportWorld and sync:due(now, choice.hasProgress) and net:ready(now) then
    sendReport(handle, key, reportWorld, choice)
  elseif handle then
    maybeFetchTasks(handle, key)
  end
  shading:update(position, net.status, now)
  -- The toast follows the same reading as the panel: this chunk's status, or its `nearby` row,
  -- and only from a connection that may send (never a paused character's last status).
  local status = not message and net.status or nil
  chunkNames:remember(status)
  warning:update(access.resolve(position, status, chunkNames), now, not message)
  warning:roll(status, now)
  render()
end)
-- Draw supplies a documented elapsed time even when the Lua os library is absent.
subscribe("Draw", function(e)
  local delta = tonumber(e.timeDeltaSecs)
  if delta and delta >= 0 and delta < 60 then now = now + delta end
end)
local lastRender = -1
subscribe("Logic", function()
  net:tick(now)
  -- A click in the Tasks window redraws it on the very next client tick.
  if tasksWindow.dirty then renderTasks() end
  if panel.rebuild or home.rebuild or math.floor(now) ~= lastRender then
    -- PrettyUI moves root in its own hooks. Persist a changed position about once a second,
    -- not on every client tick of a drag.
    lastRender = math.floor(now)
    panel:savePosition()
    panel:ensure()
    settingsWindow:tick()
    if playing then tasksWindow:tick() end
    render()
    if playing and store:get("showPanel", "Bool", true) and not panel.window then panel:build() end
  end
end)
function PluginShutdown()
  if not alive then return end
  alive = false
  for _, s in ipairs(subscriptions) do pcall(function() s.event.Unsubscribe(s.ref) end) end
  subscriptions = {}
  net:cancel()
  panel:destroy()
  tasksWindow:destroy()
  warning:destroy()
  settings:destroy()
  settingsWindow:destroy()
  home:destroy()
  shading:destroy()
end

-- Start-up: build the windows and catch a plugin that loads while already logged in (which
-- builds the panel once, in enterGame). The console stays quiet; the Diagnostics view's Print
-- to console button prints the lines on request.
settingsWindow:build()
local ok, available = pcall(Player.IsAvailable)
if ok and available then enterGame() else panel:build() end
render()
