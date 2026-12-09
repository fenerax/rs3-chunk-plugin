-- The small movable HUD panel. Three lines and one button row:
--   1. "Lumbridge · Unlocked", drawn in the same colour as the world shading for that state;
--   2. "7 unlocked · 3 rollable";
--   3. one context line: a waiting roll first, then a connection problem (silent when
--      healthy), then partners;
-- then Tasks and Settings side by side. It can collapse to just its title bar, which then
-- reads "Lumbridge · Locked" (plus " · Roll" or " · !" when something waits for the player).
-- What the lines say comes from access.summary; this module only lays them out.
-- PrettyUI owns native chrome, dragging, flow and bounds. Only the title toggle is placed explicitly.
-- root/closeButton are undocumented PrettyUI fields, confirmed on beta; every use is guarded.
local layout = require("layout")
local M = {}
-- Expanded size: the default, and the smallest that still shows every line and the buttons.
-- Estimated from the beta layout of the old panel (title bar 37, text rows as given below,
-- one button row 30); confirm on beta before release.
M.WIDTH, M.HEIGHT, M.MIN_W, M.MIN_H = 300, 168, 220, 160
-- Saved sizes from before this layout (330 x 270, mostly empty) are replaced once.
M.LAYOUT = 2
-- Collapsed, just the title bar: on beta 40 left a sliver under it and 34 clipped the bottom border.
M.COLLAPSED_H, M.COLLAPSED_MIN_H = 37, 30
-- Where a panel that was never moved opens: the top-left corner, clear of the middle of the screen.
M.LEFT, M.TOP = 16, 40
-- The collapse toggle in the title bar: square, this far in from the right edge.
M.TOGGLE, M.TOGGLE_INSET = 24, 32
-- actions.openTasks and actions.openSettings back the panel's two buttons.
function M.new(store, actions)
  actions = actions or {}
  local self = {store = store, positionSaved = "not moved", collapsed = store:get("collapsed", "Bool", false)}
  -- Remembers where the panel is when it moved, so it opens there next time.
  local function remember(x, y, note)
    if x == self.x and y == self.y then return end
    self.x, self.y = x, y
    local savedX = store:set("panelX", "Int", x)
    local savedY = store:set("panelY", "Int", y)
    self.positionSaved = savedX and savedY and note or "write failed"
  end
  function self:savePosition()
    if not self.window then return end
    local x, y = layout.geometry(self.window)
    if not x then
      self.positionSaved = "PrettyUI root unavailable"
      return
    end
    remember(x, y, "yes")
  end
  -- x, y and width of the expanded or collapsed panel, or nil when it isn't shown; the Tasks
  -- window opens beside it. Read live from the root, so a drag or resize in the last second
  -- counts; the values saved at the last build or move are the fallback.
  function self:geometry()
    if not self.window then return nil end
    local x, y, width = layout.geometry(self.window)
    if x then return x, y, width end
    return self.x, self.y, self.width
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
    local _, _, width, height = layout.geometry(self.window)
    if not width then
      self:build()
      return
    end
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
  -- After the client window changes size: move the panel back on screen in place. Only a root
  -- that can't be read (or a panel larger than the new screen) is rebuilt.
  function self:clamp()
    if not self.window then return end
    local x, y = layout.clamp(self.window)
    if not x then
      self:build()
      return
    end
    remember(x, y, "yes (clamped)")
  end
  function self:build()
    self:destroy()
    if not store:get("showPanel", "Bool", true) then return end
    local ok = pcall(function()
      local parent = layout.parent()
      if not parent then
        self.error = "Waiting for UI"
        return
      end
      if store:get("panelLayout", "Int", 1) < M.LAYOUT then
        store:set("panelW", "Int", M.WIDTH)
        store:set("panelH", "Int", M.HEIGHT)
        store:set("panelLayout", "Int", M.LAYOUT)
      end
      local width = math.max(M.MIN_W, math.min(store:get("panelW", "Int", M.WIDTH), parent.width))
      local savedX = store:get("panelX", "Int", M.LEFT)
      local savedY = store:get("panelY", "Int", M.TOP)
      local height = self.collapsed and M.COLLAPSED_H
        or math.max(M.MIN_H, math.min(store:get("panelH", "Int", M.HEIGHT), parent.height))
      -- Keep the panel on screen after the client window shrinks.
      local x, y = layout.fit(savedX, savedY, width, height, parent.width, parent.height)
      local window = prettyui.Window.new(parent, {title = "Chunk Picker",
        x = x, y = y, width = width, height = height,
        resizable = not self.collapsed, minWidth = M.MIN_W, minHeight = self.collapsed and M.COLLAPSED_MIN_H or M.MIN_H,
        scrollable = false,
        -- Closing turns the panel off; Settings or the Home page turns it back on.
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
        self.place = window:AddText({text = "Waiting for location", height = 22, maxLines = 1})
        self.counts = window:AddText({text = "", height = 18, maxLines = 1})
        self.context = window:AddText({text = "", height = 36, maxLines = 2})
        -- In the body, not the title bar: PrettyUI's drag layer covers the title bar up to the
        -- last 34 px and sits in front, so a title button there only ever started a drag.
        window:AddSimpleButton("Tasks", function() if actions.openTasks then actions.openTasks() end end,
          {tooltip = "Your active tasks: here, all and completed"})
        window:AddSimpleButton("Settings", function() if actions.openSettings then actions.openSettings() end end,
          {inline = true, tooltip = "Connection, chunk borders and colours"})
      end
      self.error = nil
    end)
    if not ok then
      self.error = "Panel rebuild failed"
      log("Chunk Picker: panel rebuild failed (PrettyUI compatibility)")
    end
  end
  -- view: access.summary's reading of the current chunk and connection.
  function self:render(view)
    if self.rebuild then
      self.rebuild = nil
      self:build()
    end
    if not self.window then return end
    if self.collapsed then
      self.window:SetTitle(view.collapsed)
    else
      self.window:SetTitle("Chunk Picker")
      self.place.content = view.headline
      self.place.rgba = view.colour
      self.counts.content = view.counts
      self.context.content = view.context
    end
  end
  return self
end
return M
