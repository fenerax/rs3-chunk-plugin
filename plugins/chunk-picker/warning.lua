-- A small one-line toast, top-centre and clear of the top-left panel, for the two moments that
-- need the player: stepping from an unlocked chunk into a locked one, and a roll waiting for a
-- choice. One toast at a time; a newer one replaces it at once.
--
-- The locked toast fires only on an unlocked -> locked change. Walking on through more locked
-- chunks, logging in or hopping worlds inside a locked chunk stays quiet: after reset() the
-- first state read is only remembered.
local access = require("access")
local layout = require("layout")
local M = {}
-- How long a toast stays, its size and its distance from the top of the screen.
M.SECONDS, M.WIDTH, M.HEIGHT, M.TOP = 5, 360, 60, 28
-- Most waiting rolls one toast names.
M.MAX_ROLLS = 2
function M.new(store)
  local get = function(...) return store:get(...) end
  local self = {previous = nil, shownAt = nil, count = 0}
  function self:destroy()
    if self.window then pcall(function() self.window:Destroy() end) end
    self.window = nil
    self.shownAt = nil
    -- A close click belongs to the toast it closed, never to the next one.
    self.dismissed = nil
  end
  -- Replaces any toast on screen. Returns true once it is showing; false when the UI layer
  -- isn't there, so the caller can try again rather than count it as seen.
  function self:toast(title, message, rgba, now)
    self:destroy()
    local shown = false
    local ok = pcall(function()
      local parent = layout.parent()
      if not parent then return end
      local window = prettyui.Window.new(parent, {title = title,
        x = math.floor((parent.width - M.WIDTH) / 2), y = M.TOP, width = M.WIDTH, height = M.HEIGHT,
        scrollable = false, onClose = function() self.dismissed = true end})
      self.window = window
      local text = window:AddText({text = message, height = 20, maxLines = 1})
      text.rgba = rgba
      self.shownAt = now
      self.count = self.count + 1
      shown = true
    end)
    if not ok then
      self.error = "toast failed"
      self:destroy()
    end
    return shown
  end
  -- resolved: access.resolve for the player's chunk (nil without a position). Also closes a
  -- toast after M.SECONDS or when dismissed.
  function self:update(resolved, now)
    if self.shownAt and (now - self.shownAt >= M.SECONDS or self.dismissed) then self:destroy() end
    local state = resolved and resolved.state
    -- Unknown and not-yet-known chunks keep the last real state, so a gap in the picker's
    -- answer doesn't turn the next locked chunk into a fresh "first reading".
    if not state or state == "unknown" then return end
    local locked = state == "locked" or state == "available"
    if locked and self.previous == "unlocked" and store:get("warnLocked", "Bool", true) then
      local name = resolved.name or ("Chunk " .. resolved.chunk)
      local message = name .. " is " .. access.LABELS[state]:lower()
      -- Not shown (no UI yet): keep "unlocked" so the next tick tries again.
      if not self:toast("Locked chunk", message, access.rgba(state, get), now) then return end
    end
    self.previous = state
  end
  -- Once per distinct waiting roll; pendingRoll rows come from the picker's status. The roll
  -- survives reset(), so a world hop doesn't repeat it.
  function self:roll(status, now)
    local rows = type(status) == "table" and type(status.pendingRoll) == "table" and status.pendingRoll or nil
    if not rows then return end
    local ids, names = {}, {}
    for i = 1, math.min(#rows, M.MAX_ROLLS) do
      local row = rows[i]
      local chunkId = type(row) == "table" and access.clean(row.chunkId, 12)
      if chunkId then
        ids[#ids + 1] = chunkId
        names[#names + 1] = access.clean(row.chunkName, 40) or ("Chunk " .. chunkId)
      end
    end
    local key = table.concat(ids, ",")
    if key == "" then
      self.rollKey = nil
      return
    end
    if key == self.rollKey then return end
    if store:get("warnRoll", "Bool", true) then
      local message = "Choose " .. table.concat(names, " or ") .. " in the picker"
      if not self:toast("Roll waiting", message, access.rgba("available", get), now) then return end
    end
    self.rollKey = key
  end
  -- Logged out or switching worlds: forget the last state so the next login stays quiet.
  function self:reset()
    self.previous = nil
    self:destroy()
  end
  function self:describe()
    return (self.error or "ready") .. "; shown=" .. self.count .. "; last state="
      .. tostring(self.previous) .. (self.window and "; on screen" or "")
  end
  return self
end
return M
