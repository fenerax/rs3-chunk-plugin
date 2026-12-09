-- Short banners: stepping into a locked chunk (once per entry: walking around inside the same
-- locked chunk, or standing in it, stays quiet until you leave it) and a roll waiting for a choice.
local M = {}
-- How long a banner stays, and its size.
M.SECONDS, M.WIDTH, M.HEIGHT = 5, 380, 84
-- Distance from the top of the screen, how many banners may wait their turn, and how many
-- waiting rolls one banner names.
M.TOP, M.MAX_QUEUE, M.MAX_ROLLS = 90, 3, 2
-- Text colours, 0xRRGGBBAA: the same red and amber as the panel's locked and pickable lines.
M.RED, M.AMBER = 0xFF7878FF, 0xE5C66BFF
function M.new(store)
  local self = {warned = nil, shownAt = nil, count = 0, queue = {}}
  function self:destroy()
    if self.window then pcall(function() self.window:Destroy() end) end
    self.window = nil
    self.shownAt = nil
    -- A close click belongs to the banner it closed, never to the next one.
    self.dismissed = nil
  end
  function self:show(chunk, name, now, rollable)
    local message = "You walked into "
      .. (name and (name .. " (chunk " .. chunk .. ")") or ("chunk " .. chunk))
      .. (rollable and ", which is locked. It can be picked next." or ", which is locked.")
    self:notice("Locked chunk", message, M.RED, now)
  end
  -- One banner at a time; a second waits its turn instead of replacing the first.
  function self:notice(title, message, colour, now)
    if self.window then
      if #self.queue < M.MAX_QUEUE then self.queue[#self.queue + 1] = {title, message, colour} end
      return
    end
    self:destroy()
    local ok = pcall(function()
      local parent = ui.Interfaces:GetComponent(id.Component.TOPLEVEL_V2__PLUGIN_BUILD_LAYER_TOP)
      if not parent then return end
      local window = prettyui.Window.new(parent, {title = title,
        x = math.floor((parent.width - M.WIDTH) / 2), y = M.TOP, width = M.WIDTH, height = M.HEIGHT,
        scrollable = false, onClose = function() self.dismissed = true end})
      local text = window:AddText({text = message, height = 40, maxLines = 2})
      text.rgba = colour
      self.window = window
      self.shownAt = now
      self.count = self.count + 1
    end)
    if not ok then self.error = "banner failed" end
  end
  -- status: the picker's answer for this chunk (already matched to the current position), or nil.
  -- Also closes a banner after M.SECONDS (or when dismissed) and shows the next one queued.
  function self:update(position, status, now)
    if self.shownAt and (now - self.shownAt >= M.SECONDS or self.dismissed) then
      self:destroy()
      local queued = table.remove(self.queue, 1)
      if queued then self:notice(queued[1], queued[2], queued[3], now) end
    end
    if not position then return end
    local chunk = tostring(position.chunk)
    if not status then return end
    -- "available" chunks can be picked next but are still locked.
    if status.state ~= "locked" and status.state ~= "available" then
      self.warned = nil
      return
    end
    if self.warned == chunk then return end
    self.warned = chunk
    if store:get("warnLocked", "Bool", true) then
      local name = type(status.chunkName) == "string" and status.chunkName:gsub("[<>%c]", "") or nil
      self:show(chunk, name, now, status.state == "available")
    end
  end
  -- Once per distinct waiting roll; pendingRoll rows come from the picker's status.
  function self:roll(status, now)
    local rows = type(status) == "table" and type(status.pendingRoll) == "table" and status.pendingRoll or nil
    if not rows then return end
    local ids, names = {}, {}
    for i = 1, math.min(#rows, M.MAX_ROLLS) do
      local row = rows[i]
      if type(row) == "table" and type(row.chunkId) == "string" then
        ids[#ids + 1] = row.chunkId:sub(1, 12)
        names[#names + 1] = type(row.chunkName) == "string" and row.chunkName:gsub("[<>%c]", ""):sub(1, 40)
          or ("chunk " .. row.chunkId:sub(1, 12))
      end
    end
    local key = table.concat(ids, ",")
    if key == "" then
      self.rollKey = nil
      return
    end
    if key == self.rollKey then return end
    self.rollKey = key
    if store:get("warnRoll", "Bool", true) then
      local message = "Roll waiting: choose " .. table.concat(names, " or ") .. " in the picker."
      self:notice("Roll waiting", message, M.AMBER, now)
    end
  end
  function self:reset()
    self.warned = nil
    self.rollKey = nil
    self.queue = {}
    self:destroy()
  end
  function self:describe()
    return (self.error or "ready") .. "; shown=" .. self.count .. (self.window and "; on screen" or "")
  end
  return self
end
return M
