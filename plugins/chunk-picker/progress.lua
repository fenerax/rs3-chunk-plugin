-- Reads only the logged-in player's skill levels and quest status, for the picker's skill and
-- quest reports. Values are copied into plain tables: no client proxy object ever enters a payload.
-- Skills are read in full at login, then one at a time from SkillTransmit events. Quests are
-- re-read when one of their progress vars changes (VarTransmit), or every QUEST_POLL seconds
-- when some quest has no var to watch. A new connection resends by calling resend() then login();
-- reset() also forgets the quest configs, for a new character.
local json = require("json")
-- Times are in seconds.
local M = {
  SKILL_DELAY = 10,    -- a changed skill waits this long, so a burst of XP drops goes as one report
  QUEST_DELAY = 30,    -- the same for a quest var change
  QUEST_RETRY = 5,     -- retry after a quest read that was incomplete or found no quests
  MAX_QUEST_RETRY = 300, -- the longest wait between lookups that found no quests at all
  QUEST_POLL = 180,    -- re-read quests this often when some quest has no var to watch
  MAX_QUEST_ID = 4095, -- the last id the FromID probe tries
  MAX_LEVEL = 120,
  MAX_XP = 200000000,
}
local Progress = {}
Progress.__index = Progress
-- Skill ids 0 to #names - 1 in order; names[id + 1] is also the key the picker expects.
local names = {
  "ATTACK", "DEFENCE", "STRENGTH", "HITPOINTS", "RANGED", "PRAYER", "MAGIC",
  "COOKING", "WOODCUTTING", "FLETCHING", "FISHING", "FIREMAKING", "CRAFTING",
  "SMITHING", "MINING", "HERBLORE", "AGILITY", "THIEVING", "SLAYER", "FARMING",
  "RUNECRAFTING", "HUNTER", "CONSTRUCTION", "SUMMONING", "DUNGEONEERING",
  "DIVINATION", "INVENTION", "ARCHAEOLOGY", "NECROMANCY",
}
M.SKILL_COUNT = #names
-- Client objects can throw on a missing field, so every read is guarded.
local function get(object, key)
  local ok, value = pcall(function() return object[key] end)
  if ok then return value end
end
local function call(fn, ...)
  -- Client functions can be callable userdata (config.Quest.FromID is), not only Lua functions.
  if fn == nil then return nil end
  local ok, value = pcall(fn, ...)
  if ok then return value end
end
-- Beta: SkillType.ATTACK is the number the Player calls take; SkillType.FromID(n) returns
-- text they reject. Prefer the named constants and accept FromID only when it is numeric.
local function skillType(n)
  local skill = get(SkillType, names[n + 1])
  if skill == nil then
    skill = call(get(SkillType, "FromID"), n)
    if type(skill) == "string" then skill = nil end
  end
  return skill
end
local function available()
  return call(get(Player, "IsAvailable")) == true
end
local function equal(a, b)
  if type(a) ~= "table" or type(b) ~= "table" then return a == b end
  for k, v in pairs(a) do if not equal(v, b[k]) then return false end end
  for k in pairs(b) do if a[k] == nil then return false end end
  return true
end
-- Deep copy that keeps json.array markers, so an empty quest list still encodes as [].
local function copy(value)
  if type(value) ~= "table" then return value end
  local result = getmetatable(value) and json.array() or {}
  for k, v in pairs(value) do result[k] = copy(v) end
  return result
end
local function finite(value)
  return type(value) == "number" and value == value and value >= 0 and value < math.huge
end
local function skillValue(skill)
  local level = call(get(Player, "GetLevelUncapped"), skill)
  if level == nil then level = call(get(Player, "GetLevelCapped"), skill) end
  local xp = call(get(Player, "GetXPUncapped"), skill)
  if xp == nil then xp = call(get(Player, "GetXPCapped"), skill) end
  -- Official Player docs specify current XP; no internal fixed-point conversion.
  if finite(level) and level >= 1 and level <= M.MAX_LEVEL and level % 1 == 0
      and finite(xp) and xp <= M.MAX_XP then
    return {level = level, xp = xp}
  end
end
-- Normal quests only: no deprecated, tutorial or seasonal entries.
local function normalQuest(quest)
  if quest == nil or get(quest, "deprecated") == true then return false end
  local kind = get(quest, "type")
  local normal = get(QuestType, "NORMAL")
  if normal ~= nil then return kind == normal end
  -- The QuestType enum may not be a global. Keep every quest except ones that are
  -- clearly tutorial or seasonal, rather than dropping them all.
  local text = tostring(kind or ""):upper()
  return not text:find("TUTORIAL") and not text:find("SEASONAL")
end
-- Finds every normal quest config. The client has offered the list in different places, so
-- this tries config.Quest, then the id.Quest table, then probing FromID for ids 0 to MAX_QUEST_ID.
-- Returns the quests and which method found them (shown in diagnostics).
local function enumerate()
  local source = get(config, "Quest")
  local fromID = get(source, "FromID")
  local function collect(container, resolve)
    local found, seen = {}, {}
    pcall(function()
      for _, value in pairs(container) do
        local quest = resolve and call(fromID, value) or value
        local key = get(quest, "id") or get(quest, "configName")
        if key ~= nil and normalQuest(quest) and not seen[key] then
          seen[key], found[#found + 1] = true, quest
        end
      end
    end)
    return found
  end
  local quests = collect(source, false)
  if #quests > 0 then return quests, "config.Quest" end
  quests = collect(get(id, "Quest"), true)
  if #quests > 0 then return quests, "id.Quest" end
  quests = {}
  for n = 0, M.MAX_QUEST_ID do
    local quest = call(fromID, n)
    if normalQuest(quest) then quests[#quests + 1] = quest end
  end
  return quests, #quests > 0 and ("FromID(0.." .. M.MAX_QUEST_ID .. ")") or "unavailable"
end
-- Var objects may be fresh wrappers each time, so they are matched by id or name.
local function varKey(variable)
  return get(variable, "id") or get(variable, "configName") or variable
end
-- skillDue/questDue hold back a send until that time, so a burst of changes goes as one report.
-- questRetryAt/questRetryDue are set while a quest read was incomplete; nextQuestRetry while
-- no quests could be found at all.
-- The wait after `failures` lookups in a row that found no quests: 5, 15, 45 ... seconds,
-- capped at MAX_QUEST_RETRY. The FromID probe makes up to 4096 calls, so it must not run
-- every few seconds on a client that has no quest list at all.
function M.questBackoff(failures)
  local n = math.max(1, math.min(failures or 1, 8))
  return math.min(M.MAX_QUEST_RETRY, M.QUEST_RETRY * 3 ^ (n - 1))
end
-- Clears what was read and sent, but keeps the quest configs found so far, the var mapping and
-- the lookup backoff. A new connection, a world hop or Sync now resends this way: login() then
-- re-reads every value and marks it to send, without probing for quests again.
function Progress:resend()
  -- Last values read: skill name -> {level, xp}, and the {finished, started} quest snapshot.
  self.skills = {}
  self.quests = nil
  self.questStatus = {}
  -- What still has to be sent, and from when.
  self.skillDirty = {}
  self.questDirty = false
  self.skillDue = nil
  self.questDue = nil
  -- Shown in diagnostics.
  self.skillCount = 0
  -- Login and retry state.
  self.loginPending = false
  self.lastQuestCheck = nil
  self.questRetryAt = nil
  self.questRetryDue = nil
end
-- Forgets everything, including the quest configs: a new character or a return from the lobby.
function Progress:reset()
  self:resend()
  -- Quest configs found at login, var key -> set of quests it affects.
  self.questConfigs = {}
  self.varQuests = {}
  self.questCount = 0
  self.questMethod = "unavailable"
  self.varMapped = false
  self.nextQuestRetry = nil
  self.questLookups = 0
end
function M.new()
  local self = setmetatable({}, Progress)
  self:reset()
  return self
end
-- Reads quest status into a sorted {finished, started} snapshot of names. `matching` limits the
-- fresh reads to the quests one var change affects; the rest reuse their last status.
-- A changed snapshot is sent `delay` seconds later. Returns false if a quest couldn't be read
-- or none are known.
function Progress:readQuests(now, delay, matching)
  local snapshot = {finished = json.array(), started = json.array()}
  local statuses = {}
  for _, quest in ipairs(self.questConfigs) do
    local status = self.questStatus[quest]
    if not matching or matching[quest] or not status then
      status = {name = get(quest, "name"), finished = get(quest, "hasFinishedQuest"),
        started = get(quest, "hasStartedQuest")}
    end
    local name, finished, started = status.name, status.finished, status.started
    -- A not-yet-readable status must not masquerade as an unstarted quest.
    if type(name) ~= "string" or type(finished) ~= "boolean" or type(started) ~= "boolean" then
      -- A proxy can become unreadable between an event and this observation.
      -- Retain the last complete snapshot and retry even when every var is mapped.
      self.questRetryAt = now + M.QUEST_RETRY
      self.questRetryDue = self.questRetryDue or now + delay
      return false
    end
    statuses[quest] = status
    if finished then snapshot.finished[#snapshot.finished + 1] = name
    elseif started then snapshot.started[#snapshot.started + 1] = name end
  end
  if #self.questConfigs == 0 then return false end
  self.questStatus = statuses
  table.sort(snapshot.finished)
  table.sort(snapshot.started)
  if not equal(snapshot, self.quests) then
    self.quests = snapshot
    self.questDirty = true
    self.questDue = now + delay
  end
  if not matching then self.questRetryAt, self.questRetryDue = nil, nil end
  self.lastQuestCheck = now
  return true
end
-- Full read after login. Returns true once skills and quests are both complete; until then
-- loginPending stays set and tick() calls this again.
function Progress:login(now)
  self.loginPending = true
  if not available() then return false end
  local skills, count = {}, 0
  for n = 0, #names - 1 do
    local skill = skillType(n)
    local value = skill ~= nil and skillValue(skill) or nil
    if value then skills[names[n + 1]], count = value, count + 1 end
  end
  self.skillCount = count
  -- All skills or nothing, so a half-loaded client never sends a partial set.
  if count ~= #names then return false end
  for name, value in pairs(skills) do
    if not equal(value, self.skills[name]) then
      self.skills[name] = value
      self.skillDirty[name] = true
      self.skillDue = now
    end
  end
  if self.questRetryAt and now < self.questRetryAt then return false end
  if self.nextQuestRetry and now < self.nextQuestRetry then return false end
  if #self.questConfigs == 0 then
    self.questConfigs, self.questMethod = enumerate()
    if #self.questConfigs == 0 then
      self.questLookups = (self.questLookups or 0) + 1
      self.nextQuestRetry = now + M.questBackoff(self.questLookups)
      return false
    end
  end
  self.questLookups, self.nextQuestRetry = 0, nil
  self.questCount, self.varQuests = #self.questConfigs, {}
  -- Map each quest's progress vars back to the quest, so a VarTransmit re-reads just those.
  local mapped = 0
  for _, quest in ipairs(self.questConfigs) do
    local hasMapping = false
    pcall(function()
      for _, descriptor in pairs(get(quest, "masterQuestVars")) do
        local variable = get(descriptor, "varPlayer")
        if variable ~= nil then
          local key = varKey(variable)
          self.varQuests[key] = self.varQuests[key] or {}
          self.varQuests[key][quest] = true
          hasMapping = true
        end
      end
    end)
    if hasMapping then mapped = mapped + 1 end
  end
  self.varMapped = self.questCount > 0 and mapped == self.questCount
  local questsReady = self:readQuests(now, 0)
  self.loginPending = not questsReady
  return questsReady
end
-- A SkillTransmit event: re-read that one skill and send it SKILL_DELAY seconds later.
function Progress:skill(event, now)
  if self.skillCount ~= #names or not available() then return end
  local skill = get(event, "skill")
  for n = 0, #names - 1 do
    if skill ~= nil and skill == skillType(n) then
      local value = skillValue(skill)
      local name = names[n + 1]
      if value and not equal(value, self.skills[name]) then
        self.skills[name] = value
        self.skillDirty[name] = true
        self.skillDue = now + M.SKILL_DELAY
      end
      return
    end
  end
end
-- A VarTransmit event: re-read the quests that var belongs to, if any.
function Progress:var(event, now)
  if self.loginPending or not available() then return end
  local variable = get(event, "var")
  if variable ~= nil and self.varQuests[varKey(variable)] then
    self:readQuests(now, M.QUEST_DELAY, self.varQuests[varKey(variable)])
  end
end
-- Each game tick: finish a pending login, retry an incomplete quest read, and poll quests
-- every QUEST_POLL seconds when some quest has no var to watch.
function Progress:tick(now)
  if self.loginPending then self:login(now); return end
  if not available() then return end
  if self.questRetryAt and now >= self.questRetryAt then
    self:readQuests(now, math.max(0, self.questRetryDue - now))
    return
  end
  if not self.varMapped and self.lastQuestCheck and now - self.lastQuestCheck >= M.QUEST_POLL then
    self:readQuests(now, 0)
  end
end
-- The skills and quests for the next report, if due and allowed by the send switches.
-- Only changed skills go; quests always go as the whole snapshot.
function Progress:pending(now, sendSkills, sendQuests)
  local skills, quests
  if sendSkills and next(self.skillDirty) and now >= self.skillDue then
    skills = {}
    for name in pairs(self.skillDirty) do skills[name] = copy(self.skills[name]) end
  end
  if sendQuests and self.questDirty and now >= self.questDue then quests = copy(self.quests) end
  return skills, quests
end
-- The picker accepted a report. Only values that haven't changed since count as sent.
function Progress:ack(skills, quests)
  if skills ~= nil then
    for name, value in pairs(skills) do
      if equal(value, self.skills[name]) then self.skillDirty[name] = nil end
    end
  end
  if quests ~= nil and equal(quests, self.quests) then self.questDirty = false end
end
return M
