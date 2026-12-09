-- What the player's current chunk is, in one place, so the panel, the Home page, the warning
-- toast and the Tasks window all say the same thing at the same moment.
--
-- The picker's status names one chunk (the one last reported) and carries `nearby`, the states
-- of the 5x5 block around it. Crossing a border, the new chunk is almost always in that block,
-- so its state is known on the same game tick instead of after the next report's round trip.
-- Names come from a session cache filled by every status and task reply that names a chunk.
local shading = require("shading")
local settings = require("settings")
local location = require("location")
local M = {}

-- Player-facing access words, used everywhere a state is shown.
M.LABELS = {
  unlocked = "Unlocked",
  locked = "Locked",
  available = "Locked · rollable next",
  unknown = "Not on map",
}
-- Shown while the state of a chunk outside `nearby` is on its way (a long teleport).
M.CHECKING = "Checking…"
-- Colours with no palette setting of their own, 0xRRGGBB.
M.UNLOCKED_RGB = 0x75D87A
M.GREY_RGB = 0xA0A0A0
-- Longest chunk name kept, and the most names cached in one session.
M.NAME_LIMIT, M.MAX_NAMES = 40, 500
-- Most partners and waiting rolls named in one line (a five-player group has four partners).
M.MAX_PARTNERS, M.MAX_ROLLS = 4, 2

-- Picker text minus markup brackets and control characters, cut to `limit`; nil when empty.
local function clean(text, limit)
  if type(text) ~= "string" then return nil end
  local out = text:gsub("[<>%c]", ""):sub(1, limit)
  return out ~= "" and out or nil
end
M.clean = clean

-- Session cache of chunk id -> name. `remember` takes any status or task reply; the same table
-- twice in a row is skipped, so calling it on every render costs nothing.
function M.names()
  local self = {map = {}, count = 0}
  local function put(chunkId, name)
    local key = type(chunkId) == "string" and chunkId:match("^%d+$") and chunkId:sub(1, 12)
    name = clean(name, M.NAME_LIMIT)
    if not key or not name or self.map[key] == name then return end
    if not self.map[key] then
      -- A long session can't grow the cache without bound; start over when it is full.
      if self.count >= M.MAX_NAMES then
        self.map, self.count = {}, 0
      end
      self.count = self.count + 1
    end
    self.map[key] = name
  end
  function self:remember(reply)
    if type(reply) ~= "table" or reply == self.last then return end
    self.last = reply
    put(reply.chunkId, reply.chunkName)
    for _, list in ipairs({reply.partners, reply.pendingRoll}) do
      if type(list) == "table" then
        for _, row in ipairs(list) do
          if type(row) == "table" then put(row.chunkId, row.chunkName) end
        end
      end
    end
  end
  function self:get(chunk) return chunk ~= nil and self.map[tostring(chunk)] or nil end
  -- Another picker or character: names learned from the last one are dropped.
  function self:clear()
    self.map, self.count, self.last = {}, 0, nil
  end
  return self
end

-- The state of the chunk at `position`: {chunk, name, state, source}. `state` is nil while it
-- isn't known yet. A status for this very chunk wins; otherwise its `nearby` row is used, with
-- a partner's chunk counting as unlocked. nil without a position.
function M.resolve(position, status, names)
  if not position then return nil end
  local chunk = tostring(position.chunk)
  local out = {chunk = chunk, name = names and names:get(chunk) or nil}
  if type(status) ~= "table" then return out end
  if tostring(status.chunkId) == chunk then
    out.state = M.LABELS[status.state] and status.state or nil
    out.source = "status"
    out.name = clean(status.chunkName, M.NAME_LIMIT) or out.name
  elseif type(status.nearby) == "table" then
    local state = status.nearby[position.chunk]
    if state == "partner" then state = "unlocked" end
    if M.LABELS[state] then
      out.state = state
      out.source = "nearby"
    end
  end
  return out
end

-- The access word for a state, or nil for none.
function M.label(state) return M.LABELS[state] end

-- 0xRRGGBB for a state in the player's chosen border palette, the colours the world shading
-- uses: locked and rollable follow the palette, unlocked is green, anything else grey.
-- `get(key, kind, default)` reads one setting, as store:get does.
function M.rgb(state, get)
  if state == "locked" or state == "available" then
    local style = shading.style(get)
    return state == "locked" and style.rgb[2] or style.rgb[1]
  end
  return state == "unlocked" and M.UNLOCKED_RGB or M.GREY_RGB
end

-- The same, lifted so it reads on a dark background, as fully opaque 0xRRGGBBAA text colour.
function M.rgba(state, get)
  return settings.readable(M.rgb(state, get)) * 256 + 0xFF
end

-- "7 unlocked · 3 rollable", or "" before the picker has said.
function M.counts(status)
  if type(status) ~= "table" then return "" end
  local parts = {}
  if math.type(status.unlockedChunkCount) == "integer" then
    parts[#parts + 1] = status.unlockedChunkCount .. " unlocked"
  end
  if math.type(status.pickableCount) == "integer" then
    parts[#parts + 1] = status.pickableCount .. " rollable"
  end
  return table.concat(parts, " · ")
end

-- "+3 tasks: Bank" from a roll choice's summary, or nil.
local function rollNote(summary)
  if type(summary) ~= "table" then return nil end
  local parts = {}
  if type(summary.newTasks) == "table" then
    local total = 0
    for _, key in ipairs({"skills", "quests", "diaries", "other"}) do
      local n = math.tointeger(summary.newTasks[key])
      if n and n > 0 then total = total + n end
    end
    if total > 0 then parts[#parts + 1] = "+" .. total .. (total == 1 and " task" or " tasks") end
  end
  if type(summary.highlights) == "table" then
    local top = clean(summary.highlights[1], 40)
    if top then parts[#parts + 1] = top end
  end
  return #parts > 0 and table.concat(parts, ": ") or nil
end

-- "Roll waiting: Draynor (+3 tasks: Bank) or Chunk 12594", or nil with no roll waiting.
function M.roll(status)
  local rows = type(status) == "table" and type(status.pendingRoll) == "table" and status.pendingRoll
  if not rows or #rows == 0 then return nil end
  local names = {}
  for i = 1, math.min(#rows, M.MAX_ROLLS) do
    local row = rows[i]
    local label = type(row) == "table"
      and (clean(row.chunkName, 24) or (clean(row.chunkId, 12) and ("Chunk " .. clean(row.chunkId, 12))))
      or "?"
    local note = type(row) == "table" and rollNote(row.summary)
    names[#names + 1] = note and (label .. " (" .. note .. ")") or label
  end
  return "Roll waiting: " .. table.concat(names, " or ")
end

-- "Pat: Lumbridge; Sam: no recent report", or nil with no partners.
function M.partners(status)
  local rows = type(status) == "table" and type(status.partners) == "table" and status.partners
  if not rows then return nil end
  local lines = {}
  for i = 1, math.min(#rows, M.MAX_PARTNERS) do
    local partner = rows[i]
    local name = type(partner) == "table" and clean(partner.name, 24)
    if name then
      local chunk = clean(partner.chunkId, 12)
      lines[#lines + 1] = name .. ": "
        .. (chunk and (clean(partner.chunkName, 32) or ("Chunk " .. chunk)) or "no recent report")
    end
  end
  return #lines > 0 and table.concat(lines, "; ") or nil
end

-- Everything the panel, Home page and collapsed title show, from one reading.
-- info: position, reason (shown without a position), status (nil while not connected),
-- names (M.names()), problem (a connection line that needs the player, nil when healthy),
-- activity (a passing line such as "Connecting…", never flagged), showPartner, get.
-- Returns {resolved, state, place, headline, colour, counts, roll, problem, activity, instance,
-- partners, context, collapsed}.
function M.summary(info)
  local position, status = info.position, info.status
  local resolved = M.resolve(position, status, info.names)
  local view = {resolved = resolved, state = resolved and resolved.state or nil}
  local label = view.state and M.LABELS[view.state]
  if not resolved then
    view.headline = info.reason or "Waiting for location"
  else
    view.place = (resolved.name or ("Chunk " .. resolved.chunk))
      .. (position.floor ~= 0 and (" (floor " .. position.floor .. ")") or "")
    -- With a status that doesn't cover this chunk yet, its answer is on the way.
    label = label or (type(status) == "table" and M.CHECKING or nil)
    view.headline = label and (view.place .. " · " .. label) or view.place
  end
  view.colour = M.rgba(view.state, info.get)
  view.counts = M.counts(status)
  view.roll = M.roll(status)
  view.problem = info.problem
  view.activity = info.activity
  if position and position.instance then
    view.instance = "In an instance: chunk shading is hidden here"
  elseif not position and info.reason == location.HIDDEN then
    view.instance = "Shading and Here tasks wait until you leave the instance"
  end
  view.partners = info.showPartner and M.partners(status) or nil
  -- Priority order: a roll waiting is never pushed out by partner lines; a healthy connection
  -- says nothing at all.
  local context = {}
  -- Any of these may be nil, so walk them by name rather than with ipairs.
  for _, key in ipairs({"roll", "problem", "activity", "instance", "partners"}) do
    if view[key] then context[#context + 1] = view[key] end
  end
  view.context = table.concat(context, "; ")
  view.collapsed = (view.place and label and (view.place .. " · " .. label) or view.headline)
    .. (view.roll and " · Roll" or "") .. (view.problem and " · !" or "")
  return view
end
return M
