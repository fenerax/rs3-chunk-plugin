-- The plugin's content page (the ribbon): a small companion Home page with the chunk you're
-- in, its state and counts, the waiting roll or what the connection needs, and buttons for the
-- panel, Tasks, Settings, Sync now and Diagnostics. Diagnostics replaces Home in the same page
-- until Back is pressed.
--
-- Home costs a few label writes per render. The diagnostic lines (dozens of storage checks)
-- are read only while the Diagnostics view is the one mounted and on screen, and at most every
-- M.DIAGNOSTICS_EVERY seconds. Once the ribbon closes (its layer hidden, gone or unreadable)
-- the page is torn down and nothing is read until the next ContentLayerReady mounts it again.
local M = {}
M.DIAGNOSTICS_EVERY = 2
-- actions: panelShown() -> bool, togglePanel(), openTasks(), openSettings(), syncNow().
-- diagnostics: a diagnostics.new() view filler.
-- Whether the content layer `parent` is still there and showing. Every read is guarded: a
-- layer the client has torn down may throw on any field.
function M.visible(parent)
  if not parent then return false end
  local ok, hidden, width, valid = pcall(function() return parent.hidden, parent.width, parent.isValid end)
  return ok and hidden ~= true and valid ~= false and type(width) == "number"
end
function M.new(actions, diagnostics)
  local self = {mode = "home"}
  function self:destroy()
    diagnostics:unmount()
    if self.view then pcall(function() self.view:Destroy() end) end
    self.view = nil
    self.place = nil
  end
  -- Writes the latest reading into the Home labels.
  local function fillHome(view)
    if not self.place or not view then return end
    pcall(function()
      self.place.content = view.headline
      self.place.rgba = view.colour
      self.counts.content = view.counts
      -- Nothing to say and a status in hand (it brings the counts) means all is well.
      self.context.content = view.context ~= "" and view.context
        or (view.counts ~= "" and "Connected to the picker" or "")
    end)
  end
  function self:build()
    self:destroy()
    self.rebuild = nil
    local parent = self.parent
    if not parent then return end
    local ok, err = pcall(function()
      local view = prettyui.SimpleView.new(parent, {width = parent.width, height = parent.height})
      self.view = view
      if self.mode == "diagnostics" then
        self.diagnosticsAt = self.now
        diagnostics:fill(view, function() self:show("home") end)
        return
      end
      view:AddTitle("Chunk Picker")
      -- The Show/Hide label below is fixed when built; refresh() rebuilds when this changes.
      self.panelShown = actions.panelShown()
      self.place = view:AddText({text = "Waiting for location", height = 22, maxLines = 1})
      self.counts = view:AddText({text = "", height = 18, maxLines = 1})
      self.context = view:AddText({text = "", height = 36, maxLines = 2})
      -- Show/Hide rebuilds the page on the next render.
      view:AddSimpleButton(self.panelShown and "Hide panel" or "Show panel", function()
        actions.togglePanel()
        self.rebuild = true
      end, {tooltip = "The small panel on the game screen"})
      view:AddSimpleButton("Tasks", function() actions.openTasks() end,
        {inline = true, tooltip = "Your active tasks: here, all and completed"})
      view:AddSimpleButton("Settings", function() actions.openSettings() end,
        {inline = true, tooltip = "Connection, chunk borders and colours"})
      view:AddSimpleButton("Sync now", function() actions.syncNow() end,
        {tooltip = "Send your location, progress and items to the picker now"})
      view:AddSimpleButton("Diagnostics", function() self:show("diagnostics") end,
        {inline = true, tooltip = "What the plugin can read, for bug reports"})
      fillHome(self.summary)
    end)
    if not ok then
      self.error = tostring(err):gsub("[%c]", " "):sub(1, 100)
      self:destroy()
    end
  end
  -- The content layer is ready (it is recreated each time the ribbon page opens): always
  -- start on Home.
  function self:mount(parent)
    self.parent = parent
    self.mode = "home"
    self.error = nil
    self:build()
  end
  -- Switches between "home" and "diagnostics" on the next render, outside the click handler.
  function self:show(mode)
    self.mode = mode
    self.rebuild = true
  end
  -- The ribbon closed: drop the page and forget the layer, so nothing more is read or drawn.
  function self:unmount()
    self:destroy()
    self.parent = nil
    self.rebuild = nil
  end
  -- summary: access.summary's reading; now: the plugin clock.
  function self:refresh(summary, now)
    self.summary = summary
    self.now = now
    if not self.parent then return end
    if not M.visible(self.parent) then
      self:unmount()
      return
    end
    -- The panel was shown or hidden elsewhere (Settings, its close button): relabel the button.
    if self.view and self.mode == "home" and actions.panelShown() ~= self.panelShown then self.rebuild = true end
    if self.rebuild then self:build() end
    if not self.view then return end
    if self.mode == "diagnostics" then
      if not self.diagnosticsAt or now - self.diagnosticsAt >= M.DIAGNOSTICS_EVERY then
        self.diagnosticsAt = now
        diagnostics:refresh()
      end
      return
    end
    fillHome(summary)
  end
  function self:describe()
    return (self.error and ("failed: " .. self.error)) or (self.view and ("showing " .. self.mode)) or "not open"
  end
  return self
end
return M
