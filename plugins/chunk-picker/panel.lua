-- The small movable panel: the chunk you're in, its state on the picker, counts, partner and
-- roll lines, and the Tasks and Sync now buttons. It can collapse to just its title bar.
-- PrettyUI owns native chrome, dragging, flow and bounds. Only the title toggle is placed explicitly.
-- root/closeButton are undocumented PrettyUI fields, confirmed on beta; every use is guarded.
local M = {}
-- Most partners and waiting rolls the panel lists (a five-player group has four partners).
M.MAX_PARTNERS, M.MAX_ROLLS = 4, 2
-- State line colours, 0xRRGGBBAA.
M.GREY = 0xA0A0A0FF   -- not connected, checking, or not on the picker's map
M.GREEN = 0x75D87AFF  -- unlocked
M.RED = 0xFF7878FF    -- locked
M.AMBER = 0xE5C66BFF  -- can be picked next
-- Status text from the picker, minus markup brackets and control characters, cut to `limit`.
local function clean(text, limit)
  return type(text) == "string" and (text:gsub("[<>%c]", "")):sub(1, limit) or nil
end
-- "Floor 1, 7 unlocked, 3 can be picked next", joined with middle dots.
function M.counts(position, status)
  local parts = {}
  if position and position.floor ~= 0 then parts[#parts + 1] = "Floor " .. position.floor end
  if type(status) == "table" then
    if math.type(status.unlockedChunkCount) == "integer" then
      parts[#parts + 1] = status.unlockedChunkCount .. " unlocked"
    end
    if math.type(status.pickableCount) == "integer" then
      parts[#parts + 1] = status.pickableCount .. " can be picked next"
    end
  end
  return table.concat(parts, " · ")
end
local function rollSummaryText(summary)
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
  if type(summary.highlights) == "table" and #summary.highlights > 0 then
    local top = clean(summary.highlights[1], 40)
    if top and top ~= "" then parts[#parts + 1] = top end
  end
  return #parts > 0 and table.concat(parts, ": ") or nil
end
-- Partner chunks and a waiting roll, from the picker's status.
function M.extra(status, showPartner)
  if type(status) ~= "table" then return "" end
  local lines = {}
  if showPartner and type(status.partners) == "table" then
    for i = 1, math.min(#status.partners, M.MAX_PARTNERS) do
      local partner = status.partners[i]
      local name = type(partner) == "table" and clean(partner.name, 24)
      if name then
        local chunk = clean(partner.chunkId, 12)
        lines[#lines + 1] = name .. ": "
          .. (chunk and ((clean(partner.chunkName, 32) or "Chunk") .. " (" .. chunk .. ")") or "not in game")
      end
    end
  end
  if type(status.pendingRoll) == "table" and #status.pendingRoll > 0 then
    local names = {}
    for i = 1, math.min(#status.pendingRoll, M.MAX_ROLLS) do
      local row = status.pendingRoll[i]
      local label = type(row) == "table" and (clean(row.chunkName, 24) or clean(row.chunkId, 12)) or "?"
      local note = type(row) == "table" and rollSummaryText(row.summary)
      names[#names + 1] = note and (label .. " (" .. note .. ")") or label
    end
    lines[#lines + 1] = "Roll waiting: " .. table.concat(names, " or ")
  end
  return table.concat(lines, "; ")
end
-- Expanded size: the default, and the smallest that still shows every line and the Tasks button.
M.WIDTH, M.HEIGHT, M.MIN_W, M.MIN_H = 330, 270, 220, 254
-- Collapsed, just the title bar: on beta 40 left a sliver under it and 34 clipped the bottom border.
M.COLLAPSED_H, M.COLLAPSED_MIN_H = 37, 30
-- Where a panel that was never moved opens, from the top of the screen.
M.TOP = 40
-- The collapse toggle in the title bar: square, this far in from the right edge.
M.TOGGLE, M.TOGGLE_INSET = 24, 32
-- openTasks and syncNow back the panel's buttons.
function M.new(store, openTasks, syncNow)
  local self = {store = store, positionSaved = "not moved", collapsed = store:get("collapsed", "Bool", false)}
  function self:savePosition()
    if not self.window then return end
    local ok, x, y = pcall(function() return self.window.root.x, self.window.root.y end)
    if not ok or type(x) ~= "number" or type(y) ~= "number" then
      self.positionSaved = "PrettyUI root unavailable"
      return
    end
    x = math.floor(x)
    y = math.floor(y)
    if x ~= self.x or y ~= self.y then
      self.x = x
      self.y = y
      local savedX = store:set("panelX", "Int", x)
      local savedY = store:set("panelY", "Int", y)
      self.positionSaved = savedX and savedY and "yes" or "write failed"
    end
  end
  function self:destroy()
    self:savePosition()
    -- This title control was created directly, so also release its tooltip bindings explicitly.
    if self.toggle then
      pcall(function() self.toggle:Destroy() end)
      self.toggle = nil
    end
    if self.window then pcall(function() self.window:Destroy() end) end
    self.window = nil
  end
  function self:ensure()
    if not self.window then return end
    -- Rebuild only when our window has stopped working (for example after the UI layer is recreated).
    -- Don't compare component handles: the client may return a fresh wrapper on every lookup, which
    -- would rebuild the window every second and interrupt dragging.
    local ok, width, height = pcall(function() return self.window.root.width, self.window.root.height end)
    if not ok or type(width) ~= "number" then
      self:build()
      return
    end
    if type(height) ~= "number" then return end
    width, height = math.floor(width), math.floor(height)
    -- A new size rebuilds the lines to fill it once it has held for a second, so a drag in
    -- progress isn't interrupted. Collapsed keeps its title-bar height; only the width counts.
    if self.collapsed then height = self.height end
    if width == self.width and height == self.height then
      self.pending = nil
    elseif self.pending and self.pending.w == width and self.pending.h == height then
      store:set("panelW", "Int", width)
      if not self.collapsed then store:set("panelH", "Int", height) end
      self:build()
    else
      self.pending = {w = width, h = height}
    end
  end
  function self:build()
    self:destroy()
    if not store:get("showPanel", "Bool", true) then return end
    local ok = pcall(function()
      local parent = ui.Interfaces:GetComponent(id.Component.TOPLEVEL_V2__PLUGIN_BUILD_LAYER_TOP)
      if not parent then
        self.error = "Waiting for UI"
        return
      end
      local width = math.max(M.MIN_W, math.min(store:get("panelW", "Int", M.WIDTH), parent.width))
      local savedX = store:get("panelX", "Int", math.floor((parent.width - width) / 2))
      local savedY = store:get("panelY", "Int", M.TOP)
      local height = self.collapsed and M.COLLAPSED_H
        or math.max(M.MIN_H, math.min(store:get("panelH", "Int", M.HEIGHT), parent.height))
      -- Keep the panel on screen after the client window shrinks.
      local x = math.max(0, math.min(savedX, math.max(0, parent.width - width)))
      local y = math.max(0, math.min(savedY, math.max(0, parent.height - height)))
      local window = prettyui.Window.new(parent, {title = "Chunk Picker",
        x = x, y = y, width = width, height = height,
        resizable = not self.collapsed, minWidth = M.MIN_W, minHeight = self.collapsed and M.COLLAPSED_MIN_H or M.MIN_H,
        scrollable = false,
        -- Closing turns the panel off; Settings turns it back on.
        onClose = function() store:set("showPanel", "Bool", false) end})
      self.window = window
      self.x = x
      self.y = y
      self.width = width
      self.height = height
      self.pending = nil
      self.resizable = not self.collapsed
      if x ~= savedX or y ~= savedY then
        local savedNewX = store:set("panelX", "Int", x)
        local savedNewY = store:set("panelY", "Int", y)
        self.positionSaved = savedNewX and savedNewY and "yes (clamped)" or "write failed"
      end
      -- Reuse native title area, leaving the rest to AddText flow layout.
      if window.closeButton then window.closeButton.hidden = true end
      -- The rebuild happens on the next render, outside the button's own click handler.
      self.toggle = prettyui.SimpleButton.new(window.root, self.collapsed and "+" or "-", function()
        self.collapsed = not self.collapsed
        store:set("collapsed", "Bool", self.collapsed)
        self.rebuild = true
      end, {x = -M.TOGGLE_INSET, y = 4, xAnchor = 1, width = M.TOGGLE, height = M.TOGGLE,
        tooltip = self.collapsed and "Expand Chunk Picker" or "Collapse Chunk Picker"})
      if not self.collapsed then
        self.chunk = window:AddText({text = "Waiting for location", height = 22, maxLines = 1})
        self.state = window:AddText({text = "Not connected", height = 36, maxLines = 2})
        self.floor = window:AddText({text = "", height = 18, maxLines = 1})
        self.extra = window:AddText({text = "", height = 36, maxLines = 2})
        self.sync = window:AddText({text = "Open plugin Settings to connect", height = 36, maxLines = 2})
        -- In the body, not the title bar: PrettyUI's drag layer covers the title bar up to the
        -- last 34 px and sits in front, so a title button there only ever started a drag.
        if openTasks then
          window:AddSimpleButton("Tasks", function() openTasks() end,
            {tooltip = "Your active tasks: here and all"})
        end
        if syncNow then
          window:AddSimpleButton("Sync now", function() syncNow() end,
            {tooltip = "Send your location, progress and items to the picker now"})
        end
      end
      self.error = nil
    end)
    if not ok then
      self.error = "Panel rebuild failed"
      log("Chunk Picker: panel rebuild failed (PrettyUI compatibility)")
    end
  end
  -- reason is shown when there is no position; syncText is the connection line from main.lua.
  function self:render(position, reason, status, syncText)
    if self.rebuild then
      self.rebuild = nil
      self:build()
    end
    if not self.window then return end
    local chunk = position and tostring(position.chunk) or (reason or "Waiting")
    -- Ignore stale responses for another chunk, even during the location debounce.
    local matching = position and status and tostring(status.chunkId) == chunk
    local state = matching and status.state or "unknown"
    -- A status for the previous chunk means the picker is reachable and this chunk's answer is on its way.
    local label = status and "Checking..." or "Not connected"
    local colour = M.GREY
    if state == "unlocked" then
      label = "Unlocked"
      colour = M.GREEN
    elseif state == "locked" then
      label = "Locked — You're in a locked chunk"
      colour = M.RED
    elseif state == "available" then
      label = "Can be picked next"
      colour = M.AMBER
    elseif matching then
      label = "Not on the picker's map"
    end
    if self.collapsed then
      self.window:SetTitle(chunk .. " · " .. (state == "locked" and "Locked" or label))
    else
      self.window:SetTitle("Chunk Picker")
      local name = matching and status.chunkName
      self.chunk.content = (position and "Chunk " or "") .. chunk
        .. (type(name) == "string" and (" · " .. name:gsub("[<>%c]", "")) or "")
      self.state.content = label
      self.state.rgba = colour
      self.floor.content = M.counts(position, status)
      self.extra.content = M.extra(status, store:get("showPartner", "Bool", true))
      self.sync.content = syncText
    end
  end
  return self
end
return M
