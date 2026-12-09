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
-- The shading style, read from storage once and kept until a shade setting changes: the
-- shading asks for it every game tick.
local styleCache = nil
local shading = shadingModule.new({
  enabled = function() return store:get("shadeChunks", "Bool", true) end,
  style = function()
    if not styleCache then styleCache = shadingModule.style(function(...) return store:get(...) end) end
    return styleCache
  end,
})
local warning = require("warning").new(store)
local identityModule = require("identity")
local identity = identityModule.new(store)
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
-- GameStateChanged states (see docs/api-notes.md). The GameState enum may not be exposed as a
-- global, so these numeric values are the fallback.
local GAME_STATES = {LOGINSCREEN = 10, LOBBY = 20, GAME = 30, SWITCH_WORLD = 37, LOADING = 40}
-- A pause (world hop, loading screen) that no GAME state ends is lifted by ServerLogic after
-- this long, in case that event was missed.
local PAUSE_FALLBACK = 15
-- Without Draw (a minimised client), Logic keeps the clock going: it counts this many of its
-- own ticks with no Draw before adding LOGIC_STEP seconds per tick.
local DRAWLESS_TICKS, LOGIC_STEP = 25, 0.02
-- A Test connection waiting on a request already under way gives up after this long.
local TEST_WAIT = 60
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
-- Logged in to the game, and while a world hop or loading screen pauses reporting, the line
-- the panel shows ("Reconnecting…", "Loading…") and when the pause began.
local playing = false
local paused, pausedAt = nil, nil
-- The character this login reads for; another one seen later starts everything afresh.
local sessionCharacter = nil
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

-- Report switches (beta and the send* boxes) whose last change didn't read back, by name, with
-- the value the player chose. Reports pause until each saves; Logic retries them once a second.
local unsaved = {}
-- The API can't tell a beta world from a live one, so the player says so in Settings. Off by
-- default: Hub players are on live worlds, and testers tick it before playing on beta. A
-- setting that can't be read, or that didn't save, gives nil, and reports pause rather than
-- guess.
local function onBeta()
  if unsaved.beta ~= nil then return nil end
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
  local okKey, key = identityModule.read(store)
  if not okKey then return nil, nil, identityModule.STORAGE end
  if key == "" then return nil, nil, "Open plugin Settings, paste your personal key and Save" end
  local refused = identity:check(key)
  if refused then return nil, nil, refused end
  if next(unsaved) ~= nil then
    return nil, nil, "Couldn't save a setting; retrying (or change it again in Settings)"
  end
  if onBeta() == nil then return nil, nil, "Couldn't read the beta world setting; open Settings and Save" end
  -- A server choice that can't be read pauses: falling back to the default would send this
  -- key to a server it may not belong to.
  local server = store:readServer()
  if not server then return nil, nil, "Couldn't read the server setting; paused (choose a server in Settings)" end
  local ok, handle = pcall(function() return Plugin.urls[server] end)
  if not ok or not handle then return nil, nil, "Choose a manifest server in Settings" end
  return handle, key
end
-- A Sync now is in progress until the next ordinary report sent after the press lands (or the
-- connection fails). syncToken numbers the presses: a report carries the one it was sent under,
-- so a reply to a report that left before the press never ends it.
local syncing, syncNotify, syncToken = false, nil, 0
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
    pcall(notify, msg or "Sync interrupted; reconnecting…")
  end
  -- Resend progress after reconnect/server/world changes; leave its review to the picker. The
  -- quest configs found at login stay: the game's quest list hasn't changed.
  if playing then
    progress:resend()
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
  if not playing then return paused or "Log in to sync" end
  local _, _, message = connection()
  if message then return message end
  if net.blocked then return "Key not accepted; paste a new key in Settings" end
  if net.message:find("unavailable") then return "Picker reply incomplete; retrying" end
  if not position then return reason or "Waiting for location" end
  if now - syncNowAt < SYNC_NOW_GAP then return "Already syncing; try again in a few seconds" end
  syncNowAt = now
  syncing = true
  syncToken = syncToken + 1
  syncNotify = type(notify) == "function" and notify or nil
  progress:resend()
  progress:login(now)
  achievements:readNow(now)
  items:readNow(now, worldEnv())
  bank:readNow(now)
  bank:clearRefusal()
  sync:force()
  lastDiagnostics = nil
  return "Syncing now…"
end
-- The world (beta or live) the cached readings belong to. Achievements, items and the bank read
-- on one world say nothing about the other, so a change drops them and reads again; journal
-- events keep the world they were seen in. Their snapshot names carry the world too.
-- Readings taken while the setting couldn't be read belong to "unknown": even after a known
-- state, dropping into "unknown" marks lastEnv as "unknown" so that once it reads beta or live
-- again, every collector is reset and re-read before anything is sent.
-- A change made while not in the game (a world hop, a loading screen) waits: the readings can
-- only be taken again in the game, so the switch happens on the first game tick back, before
-- anything is sent. Returns true when it switched (and changed() ran).
local lastEnv = nil
local function setEnv(env)
  achievements:setEnv(env)
  bank:setEnv(env)
end
local function checkEnv()
  local env = worldEnv()
  if lastEnv == nil then
    lastEnv = env
    setEnv(env)
    return false
  end
  if env == "unknown" then
    if lastEnv ~= "unknown" then
      lastEnv = "unknown"
      setEnv("unknown")
    end
    return false
  end
  if env == lastEnv then return false end
  if not playing then return false end
  lastEnv = env
  setEnv(env)
  achievements:reset()
  bank:reset()
  achievements:login(now)
  bank:login(now)
  items:envChanged(now, env)
  items:readNow(now, env)
  -- changed() reconnects and reads skills and quests again (progress:login).
  changed()
  return true
end
-- Report switches that didn't read back: write them again, and once they all hold, reconnect.
local function retryUnsaved()
  if next(unsaved) == nil then return end
  local saved = false
  for name, value in pairs(unsaved) do
    store:set(name, "Bool", value)
    local ok, stored = store:read(name, "Bool")
    if ok and stored == value then
      unsaved[name] = nil
      saved = true
    end
  end
  if saved then
    pcall(function() settings:saved() end)
    pcall(function() settingsWindow:saved() end)
  end
  if saved and next(unsaved) == nil and not checkEnv() then changed() end
end
-- "Connected as <name>", from the picker's status, never more than a short plain line.
local function connectedLine()
  local player = type(net.status) == "table" and net.status.player or nil
  local name = type(player) == "table" and type(player.name) == "string" and player.name or ""
  name = name:gsub("[%c]", " "):gsub("^%s+", ""):gsub("%s+$", "")
  if name == "" then return "Connected to picker" end
  return "Connected as " .. name:sub(1, 40)
end
local KEY_REFUSED = "Key not accepted; paste a new key and Save"
-- Test connection presses waiting for an answer from the picker given after the press:
-- {done, at, failures, replies}. One status request answers them all (testInFlight); a report
-- reply that lands after a press answers it too: net.replies counts replies, so one received
-- before the press never answers it, even in the same clock second. render() answers them, and
-- starts the request once the connection is free.
local pendingTests = {}
local testInFlight = false
local function answerTests(reply, which)
  local kept = {}
  for _, waiting in ipairs(pendingTests) do
    if which == nil or which(waiting) then pcall(waiting.done, reply) else kept[#kept + 1] = waiting end
  end
  pendingTests = kept
end
local function startTest(handle, key)
  testInFlight = true
  net:test(now, handle, key, function(ok, _, code)
    testInFlight = false
    if ok then answerTests(connectedLine())
    elseif net.blocked then answerTests(KEY_REFUSED)
    else answerTests(net.message .. " (HTTP " .. tostring(code) .. ")") end
  end)
end
local function answerTest(message)
  if #pendingTests == 0 then return end
  if message then return answerTests(message) end
  if net.blocked then return answerTests(KEY_REFUSED) end
  -- A check dropped by a reconnect (its reply is ignored) is started again below.
  if testInFlight and not net.busy then testInFlight = false end
  if net.status then
    answerTests(connectedLine(), function(waiting) return net.replies > waiting.replies end)
  end
  answerTests("Can't reach the picker; retrying", function(waiting) return net.failures > waiting.failures end)
  answerTests("No answer from the picker yet; try again", function(waiting) return now - waiting.at >= TEST_WAIT end)
  if #pendingTests > 0 and not testInFlight and net:ready(now) then
    local handle, key = connection()
    if handle then startTest(handle, key) end
  end
end
panel = require("panel").new(store, {
  openTasks = function() tasksWindow:open() end,
  openSettings = function() settingsWindow:open() end,
})
local settingsCallbacks = {
  -- A key saved, forgotten or moved, or another server: a different picker identity.
  connectionChanged = function()
    forgetPicker()
    require("items").invalidateBinding()
    -- A press waiting on the old connection hears back from the new one: render() checks it.
    testInFlight = false
    changed()
  end,
  openWindow = function() settingsWindow:open() end,
  syncNow = syncNow,
  -- `verified` is false when a checkbox write didn't read back; `value` is what was chosen.
  settingChanged = function(name, verified, _, value)
    if name == "showPanel" then
      panel:build()
      -- Home's Show/Hide panel label is fixed when built; relabel it now.
      if home.view then home.rebuild = true end
    elseif name:find("^shade") then
      styleCache = nil
      local _, _, message = connection()
      shading:update(position, not message and net.status or nil, now)
    elseif RECONNECT_SETTINGS[name] then
      if verified == false and type(value) == "boolean" then unsaved[name] = value else unsaved[name] = nil end
      if not checkEnv() then changed() end
    end
  end,
  -- Says how the connection stands: a setup problem or a refused key at once; otherwise a fresh
  -- answer from the picker (the character it knows the key by), from a status request made now
  -- or shared with one already under way, or from the next reply if the connection is busy.
  -- A cached status from before the press never answers it.
  test = function(done)
    local handle, key, message = connection()
    if not handle then
      done(message)
      return
    end
    if net.blocked then
      done(KEY_REFUSED)
      return
    end
    pendingTests[#pendingTests + 1] = {done = done, at = now, failures = net.failures, replies = net.replies}
    if testInFlight and net.busy then
      done("Checking the connection…")
      return
    end
    testInFlight = false
    if net:ready(now) then
      done("Checking the connection…")
      startTest(handle, key)
      return
    end
    done(net.failures > 0 and "Can't reach the picker; retrying" or "Checking the connection…")
  end,
}
-- The same settings controls on the hub's settings page and in our own resizable window.
settings = require("settings").new(store, settingsCallbacks)
settingsWindow = require("settings").new(store, settingsCallbacks, {windowed = true})
-- Each keeps the other in step: a choice made in one shows in both.
settings.peer = settingsWindow
settingsWindow.peer = settings

-- Shown on the Diagnostics view of the content page, printed to the console by its Print to
-- console button, and sent to the picker. `outbound` (the copy sent to the picker) leaves out
-- what a switched-off send box covers: with items off, no item, pouch, coin, belt or bank
-- details; with achievements off, no achievement counts.
local function diagnosticLines(outbound)
  local itemsLine = "Items: " .. items:describe() .. "; picker accepts=" .. tostring(net:accepts("items"))
    .. "; pouch=" .. tostring(net:accepts("pouch")) .. "; belt=" .. tostring(net:accepts("toolbelt"))
  local bankLine = "Bank: " .. bank:describe(now) .. "; picker accepts=" .. tostring(net:accepts("bank"))
  local achievementsLine = "Achievements: " .. achievements:describe()
    .. "; picker accepts=" .. tostring(net:accepts("achievements"))
  if outbound and not allowed("sendItems") then itemsLine, bankLine = "Items: off", "Bank: off" end
  if outbound and not allowed("sendAchievements") then achievementsLine = "Achievements: off" end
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
    "Game: " .. (playing and "playing" or paused and "paused (world hop or loading)" or "not in game")
      .. "; unsaved settings=" .. (function()
        local names = {}
        for name in pairs(unsaved) do names[#names + 1] = name end
        table.sort(names)
        return #names == 0 and "none" or table.concat(names, ",")
      end)(),
    "Panel: " .. (panel.error or "ready") .. "; storage=" .. tostring(store.writeOK)
      .. "; resizable=" .. tostring(panel.resizable),
    "Payload: " .. (net.payloadWarning or "within 16 KB"),
    achievementsLine,
    itemsLine,
    bankLine,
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
  local lines = diagnosticLines(true)
  for _, line in ipairs(shading:debugLines()) do lines[#lines + 1] = line end
  return lines
end
diagnostics = require("diagnostics").new(function() return diagnosticLines(false) end)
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
  answerTest(message)
  -- A blocked connection or one that needs the player ends a Sync now; its problem shows.
  if message or net.blocked then
    syncing = false
    sync:force(false)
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
  paused, pausedAt = nil, nil
  sessionCharacter = require("identity").current()
  local env = worldEnv()
  lastEnv = env
  setEnv(env)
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
-- Ends a Sync now that can't finish, telling whoever pressed it why.
local function endSync(why)
  syncing = false
  sync:force(false)
  if syncNotify then
    local fn = syncNotify
    syncNotify = nil
    pcall(fn, why)
  end
end
-- Logged out or in the lobby: forget everything read and close the windows.
local function leaveGame()
  playing = false
  paused, pausedAt = nil, nil
  sessionCharacter = nil
  endSync("Log in to sync")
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
-- A world hop or loading screen: the same character comes back, so keep the windows and what
-- was read (quest configs, belt vars, achievements, bank), but stop reporting. The position is
-- unknown until the game is back, and a request under way is dropped.
local function pauseGame(label)
  if not playing and not paused then return end
  playing = false
  if not paused then pausedAt = now end
  paused = label
  position = nil
  reason = label
  net:cancel()
  endSync(label)
  warning:reset()
  shading:clear(label)
end
-- Back in the game after a pause: carry on without resending; ServerLogic checks the character.
local function resumeGame()
  playing = true
  paused, pausedAt = nil, nil
  reason = "Waiting for location"
  if not panel.window then panel:build() end
end
-- Whether a GameStateChanged state is `name`: the GameState enum value when it exists, else
-- the documented number.
local function stateIs(state, name)
  local ok, value = pcall(function() return GameState[name] end)
  if ok and value ~= nil and state == value then return true end
  return tonumber(state) == GAME_STATES[name]
end
subscribe("GameStateChanged", function(e)
  local state = e.newState
  if stateIs(state, "GAME") then
    if paused then resumeGame() else enterGame() end
  elseif stateIs(state, "LOGINSCREEN") or stateIs(state, "LOBBY") then
    leaveGame()
  elseif stateIs(state, "SWITCH_WORLD") then
    pauseGame("Reconnecting…")
  elseif playing or paused then
    pauseGame("Loading…")
  end
end)
-- Move windows back on screen in place; each rebuilds only if it can't be moved.
subscribe("WindowSizeChanged", function()
  panel:clamp()
  tasksWindow:clamp()
  settingsWindow:clamp()
end)
-- Terrain heights may load after the shading was built; a new region retries afresh.
subscribe("WorldCreated", function() shading:worldChanged(true) end)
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
    -- A Sync now is done once an ordinary report sent after the press lands, after any
    -- standalone parts. A reply to an older report leaves "Syncing…" up.
    if syncing and not choice.standalone and choice.syncToken == syncToken then endSync("Synced") end
    return
  end
  -- A refused key ends a Sync now at once, so its problem shows instead of "Syncing…".
  if code == 401 then endSync("Key not accepted; paste a new key in Settings") end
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
  -- Only a report sent under the current Sync now press can end it.
  choice.syncToken = syncing and syncToken or nil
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

-- Another character in the same session (a missed lobby event): start everything afresh.
-- A name that can't be read yet (loading) changes nothing.
local function checkCharacter()
  local character = require("identity").current()
  if not character then return end
  if sessionCharacter and character ~= sessionCharacter then
    forgetPicker()
    leaveGame()
    enterGame()
  end
  sessionCharacter = character
end
subscribe("ServerLogic", function()
  if not playing then
    -- In case the login GameStateChanged was missed or carried a state not recognised above. A
    -- pause lifts this way only once it has outlasted any loading screen.
    if paused and now - (pausedAt or now) < PAUSE_FALLBACK then return end
    local ok, available = pcall(Player.IsAvailable)
    if not ok or not available then return end
    if paused then resumeGame() else enterGame() end
  end
  checkCharacter()
  checkEnv()
  readAll()
  checkPicker()
  local handle, key, message = connection()
  local choice = chooseReport()
  -- Read once per send, so a setting that fails between checks still can't go out as live.
  local reportWorld = handle and world()
  if handle and not reportWorld then checkEnv() end
  if reportWorld and sync:due(now, choice.hasProgress) and net:ready(now) then
    sendReport(handle, key, reportWorld, choice)
  elseif handle then
    maybeFetchTasks(handle, key)
  end
  -- The shading, the toast and the panel follow the same reading: this chunk's status, or its
  -- `nearby` row, and only from a connection that may send (never a paused character's status).
  local status = not message and net.status or nil
  shading:update(position, status, now)
  chunkNames:remember(status)
  warning:update(access.resolve(position, status, chunkNames), now, not message)
  warning:roll(status, now)
  render()
end)
-- Draw supplies a documented elapsed time even when the Lua os library is absent. A client that
-- stops drawing (minimised) stops Draw, so Logic advances the clock in its place, and the time
-- it added is taken off the next Draw's delta.
local logicTicks, logicCredit = 0, 0
subscribe("Draw", function(e)
  local delta = tonumber(e.timeDeltaSecs)
  if delta and delta >= 0 and delta < 60 then now = now + math.max(0, delta - logicCredit) end
  logicTicks, logicCredit = 0, 0
end)
local lastRender = -1
subscribe("Logic", function()
  logicTicks = logicTicks + 1
  if logicTicks > DRAWLESS_TICKS then
    now = now + LOGIC_STEP
    logicCredit = logicCredit + LOGIC_STEP
  end
  -- The only place a stuck request times out: once per client tick.
  net:tick(now)
  -- A click in the Tasks window redraws it on the very next client tick.
  if tasksWindow.dirty then renderTasks() end
  if panel.rebuild or home.rebuild or math.floor(now) ~= lastRender then
    -- PrettyUI moves root in its own hooks. Persist a changed position about once a second,
    -- not on every client tick of a drag.
    lastRender = math.floor(now)
    panel:savePosition()
    panel:ensure()
    retryUnsaved()
    settings:tick()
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
  items:seal()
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
