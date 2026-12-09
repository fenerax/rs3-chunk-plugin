-- In-game active tasks: "Here" (the chunk you're in), "All" active and recently "Completed",
-- read from the list the picker last saved. The picker never calculates tasks for this window.
--
-- Layout, top to bottom: a view row (Here, All, Completed; the active one marked "• "), a
-- pager row (Prev, Next; only when there is more than one page), a count line with the page
-- ("All active: 124 · 2 / 7"), a status line (loading, stale or errors) and the rows.
-- PrettyUI button labels are set when built, so changing view or showing the pager rebuilds
-- the window on the next client tick; paging only rewrites the text lines.
-- CHUNK is the most "All active" rows one reply carries; pickers that send `allFrom` give the rest
-- through `?from=`.
local layout = require("layout")
local location = require("location")
local M = {ROWS = 12, REFRESH = 15, MIN_GAP = 3, WIDTH = 360, CHUNK = 100}
-- Resizable: a taller window shows more rows per page. CHROME is the title bar, both button
-- rows and the two header lines.
M.CHROME, M.ROW, M.MIN_W, M.MIN_ROWS, M.MAX_ROWS = 150, 18, 300, 3, 40
-- Where the window opens when there is no panel to open beside (left, top), the gap it keeps
-- from the panel, and the most "Here" and "Completed" rows kept.
M.LEFT, M.TOP, M.GAP, M.HERE_ROWS, M.DONE_ROWS = 324, 40, 8, 50, 20
-- The views, their button labels and window titles.
M.VIEWS = {
  {"here", "Here", "Chunk tasks: here", "Active tasks in the chunk you're in"},
  {"all", "All", "Chunk tasks: all active", "Your whole active list"},
  {"done", "Completed", "Chunk tasks: completed", "Tasks finished in the last 7 days"},
}
M.CHECKING = "Checking tasks for this chunk…"
-- "Here" with no chunk to show it for: an unmapped instance, or no location read yet.
M.INSTANCE = "In an instance: Here tasks wait until you leave it."
M.NO_LOCATION = "Waiting for your location."
-- Rows that fit a window `height` tall.
function M.rowsFor(height)
  return math.max(M.MIN_ROWS, math.min(M.MAX_ROWS, math.floor((height - M.CHROME) / M.ROW)))
end
-- Picker text minus markup brackets and control characters, cut to `limit`.
local function clean(text, limit)
  return type(text) == "string" and (text:gsub("[<>%c]", "")):sub(1, limit) or nil
end
local function count(n) return math.type(n) == "integer" and n >= 0 and n or 0 end
-- Up to `max` checked rows; a row without a label is dropped.
local function rows(list, max)
  local out = {}
  if type(list) ~= "table" then return out end
  for i = 1, math.min(#list, max) do
    local row = list[i]
    local label = type(row) == "table" and clean(row.label, 120)
    if label and label ~= "" then
      out[#out + 1] = {label = label, category = clean(row.category, 40) or "",
        level = math.type(row.level) == "integer" and row.level > 0 and row.level or nil}
    end
  end
  return out
end
-- Response body -> plain table, or nil when it isn't a v1 task list. Bad rows are dropped.
-- `allFrom` (nil from older pickers) is where `all` starts; `allHeld` counts the rows as sent, so a
-- dropped row can't make the window ask for the same rows again. `chunkName`, when a picker
-- sends one, feeds the session's chunk-name cache.
function M.list(data)
  if type(data) ~= "table" or data.v ~= 1 or type(data.ready) ~= "boolean" then return nil end
  local done = type(data.done) == "table" and data.done or nil
  return {ready = data.ready, stale = data.stale == true, hereKnown = data.hereKnown == true,
    chunkId = clean(data.chunkId, 12), chunkName = clean(data.chunkName, 40),
    here = rows(data.here, M.HERE_ROWS), all = rows(data.all, M.CHUNK),
    allFrom = math.type(data.allFrom) == "integer" and data.allFrom >= 0 and data.allFrom or nil,
    allHeld = type(data.all) == "table" and math.min(#data.all, M.CHUNK) or 0,
    hereCount = count(data.hereCount), allCount = count(data.allCount),
    done = done and {
      here = rows(done.here, M.DONE_ROWS), all = rows(done.all, M.DONE_ROWS),
      hereCount = count(done.hereCount), allCount = count(done.allCount),
      hereKnown = done.hereKnown == true,
    } or nil}
end
-- One display line, level first so a narrow window cuts the end of the label, never the level:
-- "[45] Mining · Mine coal".
function M.row(row)
  return (row.level and ("[" .. row.level .. "] ") or "")
    .. (row.category ~= "" and (row.category .. " · ") or "") .. row.label
end
-- " · 2 / 5" when there is more than one page.
local function pageText(page, pages) return pages > 1 and (" · " .. page .. " / " .. pages) or "" end
-- Notes for the status line, joined with middle dots; nil entries are skipped.
local function notes(...)
  local out = {}
  for i = 1, select("#", ...) do
    local note = select(i, ...)
    if note and note ~= "" then out[#out + 1] = note end
  end
  return table.concat(out, " · ")
end
-- One page of a view ("here", "all" or "done"), `size` rows a page. Returns the count line, the
-- rows, the page and page count, the `from` to ask for when the page is outside the rows held
-- (pickers that page "all" with `allFrom`), and the status line.
-- `chunk` is the chunk the player is in now (a string), or nil when not known: "Here" shows
-- rows only for that very chunk, nothing while this one's list is on its way, and nothing at all
-- without a chunk. `reason` is location.read's reason, so an unmapped instance says so.
function M.page(list, view, page, message, size, chunk, reason)
  size = size or M.ROWS
  if not list then return message or "Loading tasks…", {}, 1, 1, nil, "" end
  if view == "done" then
    if not list.done then
      return "Recent completed tasks are not provided by this picker.", {}, 1, 1, nil, message or ""
    end
    local shown, total = list.done.all, list.done.allCount
    local pages = math.max(1, math.ceil(#shown / size))
    page = math.max(1, math.min(page, pages))
    local out = {}
    local first, last = (page - 1) * size + 1, math.min(#shown, page * size)
    for i = first, last do out[#out + 1] = M.row(shown[i]) end
    local head = total == 0 and "No tasks completed in the last 7 days."
      or ("Completed (7 days): " .. total .. pageText(page, pages))
    return head, out, page, pages, nil, message or ""
  end
  if not list.ready then
    return "No saved task list yet. Open your tasks in the picker once.", {}, 1, 1, nil, message or ""
  end
  local here = view == "here"
  -- No chunk of our own (an unmapped instance, or not read yet): the last chunk's rows would
  -- be wrong here, so show none.
  if here and not chunk then
    return reason == location.HIDDEN and M.INSTANCE or M.NO_LOCATION, {}, 1, 1, nil, message or ""
  end
  if here and not list.hereKnown then
    return "Waiting for your location in the picker.", {}, 1, 1, nil, message or ""
  end
  -- The picker's "Here" is for the chunk it last accepted; after a border crossing that is the
  -- previous chunk until the next report and task reply land. A reply that names no chunk
  -- can't be matched, so it waits too.
  if here and list.chunkId ~= chunk then
    return M.CHECKING, {}, 1, 1, nil, message or ""
  end
  local shown, total = here and list.here or list.all, here and list.hereCount or list.allCount
  local paged = not here and list.allFrom ~= nil
  local pages = math.max(1, math.ceil((paged and total or #shown) / size))
  page = math.max(1, math.min(page, pages))
  local out, want = {}, nil
  local first, last = (page - 1) * size + 1, math.min(paged and total or #shown, page * size)
  -- shown[1] is row from + 1 of the whole list.
  local from = paged and list.allFrom or 0
  if paged and first <= last and (first <= from or last > from + list.allHeld) then
    -- Going back asks for the rows that end at this page, so Prev doesn't refetch on every press.
    want = first <= from and math.max(0, last - M.CHUNK) or first - 1
  else
    for i = first, last do
      if shown[i - from] then out[#out + 1] = M.row(shown[i - from]) end
    end
  end
  local head
  if total == 0 then
    head = here and "No active tasks in this chunk." or "No active tasks."
  else
    head = (here and ("Here: " .. total .. (total == 1 and " task" or " tasks")) or ("All active: " .. total))
      .. pageText(page, pages)
  end
  local status = notes(want and "loading…",
    not paged and #shown < total and ("showing the first " .. #shown) or nil,
    list.stale and "saved before your last change" or nil, message)
  return head, out, page, pages, want, status
end
-- options.anchor() returns the panel's x, y and width (or nil), so a window that was never
-- moved opens beside it.
function M.new(store, options)
  options = options or {}
  local self = {page = 1, pages = 1, pager = false, view = store:get("tasksView", "String", "here")}
  if self.view ~= "here" and self.view ~= "all" and self.view ~= "done" then self.view = "here" end
  function self:isOpen() return store:get("tasksWindow", "Bool", false) end
  function self:open()
    store:set("tasksWindow", "Bool", true)
    self.error = nil
    self.wanted = true
    self:build()
  end
  function self:destroy()
    if self.window then pcall(function() self.window:Destroy() end) end
    self.window = nil
    self.lines = nil
    self.pending = nil
  end
  -- Remembers a moved window's place for the next time it opens.
  local function remember(x, y)
    if x ~= self.x or y ~= self.y then
      self.x, self.y = x, y
      store:set("tasksX", "Int", x)
      store:set("tasksY", "Int", y)
    end
  end
  -- Once a second: follow moves and resizes, and rebuild a window whose root stopped working.
  -- `rebuilding`: the caller is about to rebuild anyway (a view or pager change), so a drag or
  -- resize that just ended is kept at once instead of after the usual second.
  function self:savePosition(rebuilding)
    if not self.window then return end
    local x, y, w, h = layout.geometry(self.window)
    if not x then
      self:build()
      return
    end
    remember(x, y)
    -- A new size rebuilds the rows to fill it once it has held for a second, so a drag in
    -- progress isn't interrupted.
    if w == self.w and h == self.h then
      self.pending = nil
    elseif rebuilding then
      store:set("tasksW", "Int", w)
      store:set("tasksH", "Int", h)
    elseif self.pending and self.pending.w == w and self.pending.h == h then
      store:set("tasksW", "Int", w)
      store:set("tasksH", "Int", h)
      self:build()
    else
      self.pending = {w = w, h = h}
    end
  end
  -- After the client window changes size: move back on screen in place, rebuilding only when
  -- the root can't be read or no longer fits.
  function self:clamp()
    if not self.window then return end
    local x, y = layout.clamp(self.window)
    if not x then
      self:build()
      return
    end
    remember(x, y)
  end
  -- Clicks only mark what changed; flush() applies it on the next client tick, outside the
  -- button's own click handler.
  local function choose(view)
    if view == self.view then return end
    self.view = view
    self.page = 1
    store:set("tasksView", "String", view)
    self.rebuild = true
    self.dirty = true
  end
  local function turn(step)
    local page = math.max(1, math.min(self.pages, self.page + step))
    if page == self.page then return end
    self.page = page
    self.dirty = true
  end
  -- Where a window `width` wide that was never moved opens on a layer `parentWidth` wide:
  -- right of the panel when it fits there, else left of it when that fits, else right and
  -- clamped onto the screen by layout.fit. Without a panel, the fixed default.
  local function defaultPosition(width, parentWidth)
    local x, y, panelWidth = nil, nil, nil
    if options.anchor then x, y, panelWidth = options.anchor() end
    if type(x) ~= "number" or type(y) ~= "number" or type(panelWidth) ~= "number" then
      return M.LEFT, M.TOP
    end
    local right = x + panelWidth + M.GAP
    if right + width > parentWidth then
      local left = x - width - M.GAP
      if left >= 0 then return left, y end
    end
    return right, y
  end
  function self:build()
    self:destroy()
    self.rebuild = nil
    if not self:isOpen() or self.error then return end
    local ok, err = pcall(function()
      local parent = layout.parent()
      if not parent then return end
      local width = math.max(M.MIN_W, math.min(store:get("tasksW", "Int", M.WIDTH), parent.width))
      local height = math.max(M.CHROME + M.MIN_ROWS * M.ROW,
        math.min(store:get("tasksH", "Int", M.CHROME + M.ROWS * M.ROW), parent.height))
      self.rows = M.rowsFor(height)
      local defaultX, defaultY = defaultPosition(width, parent.width)
      local x, y = layout.fit(store:get("tasksX", "Int", defaultX), store:get("tasksY", "Int", defaultY),
        width, height, parent.width, parent.height)
      local window = prettyui.Window.new(parent, {title = "Chunk tasks",
        x = x, y = y, width = width, height = height,
        resizable = true, minWidth = M.MIN_W, minHeight = M.CHROME + M.MIN_ROWS * M.ROW,
        scrollable = false,
        -- Closing only marks it; tick() tears it down outside PrettyUI's own close handling.
        onClose = function() store:set("tasksWindow", "Bool", false) end})
      self.window = window
      self.x = x
      self.y = y
      self.w = width
      self.h = height
      for i, entry in ipairs(M.VIEWS) do
        local view = entry[1]
        window:AddSimpleButton((view == self.view and "• " or "") .. entry[2], function() choose(view) end,
          {inline = i > 1, tooltip = entry[4]})
      end
      self.pagerShown = self.pager
      if self.pager then
        window:AddSimpleButton("Prev", function() turn(-1) end, {tooltip = "Previous page"})
        window:AddSimpleButton("Next", function() turn(1) end, {inline = true, tooltip = "Next page"})
      end
      self.head = window:AddText({text = "Loading tasks…", height = 18, maxLines = 1})
      self.status = window:AddText({text = "", height = 18, maxLines = 1})
      self.lines = {}
      for i = 1, self.rows do
        self.lines[i] = window:AddText({text = "", height = M.ROW, maxLines = 1})
      end
    end)
    -- Don't retry a window that failed to build every second; the Tasks button tries again.
    if not ok then
      self.error = tostring(err):gsub("[%c]", " "):sub(1, 100)
      self:destroy()
    end
  end
  -- Every second from the main loop.
  function self:tick()
    if not self:isOpen() then
      if self.window then self:destroy() end
      return
    end
    if not self.window and not self.error then self:build() end
    self:savePosition()
  end
  -- list: the picker's task list (or nil), message: a connection or task-list note, chunk: the
  -- chunk the player is in now (a string, or nil), reason: location.read's reason without one.
  function self:render(list, message, chunk, reason)
    self.dirty = nil
    if self.rebuild and self.window then
      -- Keep where the player just dragged it before tearing it down (savePosition may
      -- itself rebuild a window whose root stopped working).
      self:savePosition(true)
      if self.rebuild then self:build() end
    end
    if not self.window or not self.lines then return end
    local head, lines, page, pages, want, status = M.page(list, self.view, self.page, message, #self.lines, chunk, reason)
    self.page, self.pages = page, pages
    self.wantFrom = want
    -- Show or hide the pager on the next tick; its buttons exist only while there are pages.
    self.pager = pages > 1
    if self.pager ~= self.pagerShown then
      self.rebuild = true
      self.dirty = true
    end
    pcall(function()
      for _, entry in ipairs(M.VIEWS) do
        if entry[1] == self.view then self.window:SetTitle(entry[3]) end
      end
      self.head.content = head
      self.status.content = status
      for i = 1, #self.lines do self.lines[i].content = lines[i] or "" end
    end)
  end
  function self:describe()
    return (self.error and ("failed: " .. self.error))
      or (self.window and ("open, " .. self.view .. "; " .. #self.lines .. " rows; page "
        .. self.page .. "/" .. self.pages)) or "closed"
  end
  return self
end
return M
