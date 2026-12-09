-- The Diagnostics view on the plugin's content page: the diagnostic lines from main.lua, a Back
-- button to the Home page, and a button that prints the lines to the console so a player can
-- copy them into a bug report. home.lua owns the view and decides when it is showing; the lines
-- are only read while it is.
local M = {}
-- `lines` is a function returning the current lines; it is called on mount and every refresh.
function M.new(lines)
  -- refreshes counts how often the lines were read for the page, for tests and Diagnostics.
  local self = {refreshes = 0}
  function self:console()
    for _, line in ipairs(lines()) do log(line) end
  end
  -- Fills `view` (a PrettyUI SimpleView) with the Diagnostics controls; `back` returns to Home.
  function self:fill(view, back)
    self.labels = nil
    view:AddTitle("Diagnostics")
    view:AddSimpleButton("Back", function() back() end, {tooltip = "Back to the Chunk Picker home page"})
    view:AddSimpleButton("Print to console", function() self:console() end,
      {inline = true, tooltip = "Print these lines in the console, to copy into a bug report"})
    self.refreshes = self.refreshes + 1
    local labels = {}
    for _, line in ipairs(lines()) do
      labels[#labels + 1] = view:AddText({text = line, height = 40, maxLines = 2})
    end
    self.labels = labels
  end
  -- The view was destroyed or switched to Home: stop updating.
  function self:unmount() self.labels = nil end
  -- Updates the existing labels in place; lines beyond the ones mounted are not shown.
  function self:refresh()
    if not self.labels then return end
    self.refreshes = self.refreshes + 1
    for i, line in ipairs(lines()) do
      if self.labels[i] then self.labels[i].content = line end
    end
  end
  return self
end
return M
