-- The settings controls in three tabs: Connection (server, key, send switches), Look (chunk
-- borders and fills) and Colours. The same controls build on the hub's settings page and in
-- our own resizable window.
local shading = require("shading")
local lookcode = require("lookcode")
local identity = require("identity")
local M = {}
-- Swatches offered for every colour; the picker and the hex field cover anything else.
M.PALETTE = {{"Red", 0xFF3B30}, {"Orange", 0xFF9F1C}, {"Amber", 0xFFB020}, {"Yellow", 0xFFE14D},
  {"Green", 0x4CD964}, {"Teal", 0x2EC4B6}, {"Blue", 0x2F80FF}, {"Purple", 0x9B5DE5},
  {"Pink", 0xFF4FA3}, {"White", 0xFFFFFF}, {"Grey", 0x8A8A8A}, {"Black", 0x000000}}
-- What the Colours tab can edit. Fills switch to "custom" when given a colour of their own.
M.TARGETS = {{"lockedBorder", "Locked border"}, {"rollableBorder", "Rollable border"},
  {"lockedFill", "Locked fill"}, {"rollableFill", "Rollable fill"}, {"partner", "Partner's chunks"}}
function M.hex(rgb) return string.format("#%06X", rgb) end
-- Shown for a colour that is off (no fill), so its preview line stays readable.
M.NEUTRAL = 0x808080
-- The result line after a report switch didn't read back; a later good save replaces it.
M.UNSAVED = "Couldn't save that setting; reports pause until it saves"
-- 0xRRGGBB -> fully opaque 0xRRGGBBAA, the form PrettyUI's colours and picker take.
local function opaque(rgb) return rgb * 256 + 0xFF end
-- Only the last four characters of a saved key are ever shown.
local function keyLine(key)
  return key ~= "" and ("Personal key: saved, ends " .. key:sub(-4)) or "Personal key: not saved"
end
-- Text drawn in a dark colour vanishes on the dark settings background; lift it towards white.
function M.readable(rgb)
  local r, g, b = rgb >> 16 & 0xFF, rgb >> 8 & 0xFF, rgb & 0xFF
  -- Perceived brightness (ITU-R 601 weights, times 1000); 90000 is about 35% grey.
  if r * 299 + g * 587 + b * 114 >= 90000 then return rgb end
  local function lift(channel) return math.floor(channel + (255 - channel) * 0.45) end
  return lift(r) << 16 | lift(g) << 8 | lift(b)
end
-- The resizable window: smallest size, and the room its title bar and padding take from the tabs.
-- Edges resize it (confirmed on beta), so there are no size buttons.
M.MIN_W, M.MIN_H, M.CHROME = 360, 300, 60
-- The window's size the first time it opens, and the least height the tabs get.
M.DEFAULT_W, M.DEFAULT_H, M.MIN_TABS_H = 520, 640, 200
-- On the hub's page, the room above the tabs taken by the "Open in a bigger window" button.
M.HUB_BUTTON_H = 60
-- Where a player gets a key. ">" rather than an arrow: the game font has no arrow glyph.
M.KEY_HINT = "Get a key at chunkpicker.ca > More > Game plugin"
-- A choice row's label line, with the active choice marked "• " like the Tasks window's views.
-- PrettyUI buttons can't be relabelled in place, and rebuilding would jump back to the first tab,
-- so the mark lives in the line above the buttons, which can change in place.
function M.choiceLine(title, choices, value)
  local names, found = {}, false
  for i, choice in ipairs(choices) do
    local active = choice[1] == value
    found = found or active
    names[i] = (active and "• " or "") .. choice[2]
  end
  if not found then names[#names + 1] = "• Custom" end
  return title .. ": " .. table.concat(names, "  ")
end
-- The look every choice starts at, as {key, kind, value} entries: the defaults' look code read
-- back, so Reset look and a shared code can never disagree about what the defaults are.
function M.defaultLook()
  return lookcode.decode(lookcode.encode(function(_, _, default) return default end))
end
-- options.windowed: build into our own movable, resizable window on the plugin layer instead of the
-- hub's settings page, whose size the hub fixes.
function M.new(store, callbacks, options)
  options = options or {}
  local self = {failures = {}, labels = {}, previews = {}, windowed = options.windowed}
  -- The other instance (hub page or window) showing the same settings; main pairs them.
  self.peer = nil
  local get = function(...) return store:get(...) end
  -- The window's position and size, or nil when PrettyUI's root can't be read.
  local function geometry()
    local ok, x, y, w, h = pcall(function()
      local root = self.window.root
      return root.x, root.y, root.width, root.height
    end)
    if ok and type(x) == "number" and type(y) == "number" and type(w) == "number" and type(h) == "number" then
      return math.floor(x), math.floor(y), math.floor(w), math.floor(h)
    end
  end
  local function saveGeometry()
    local x, y, w, h = geometry()
    if not x then return end
    store:set("settingsX", "Int", x)
    store:set("settingsY", "Int", y)
    store:set("settingsW", "Int", w)
    store:set("settingsH", "Int", h)
  end
  function self:destroy()
    if self.window then saveGeometry() end
    if self.view then pcall(function() self.view:Destroy() end) end
    self.view = nil
    self.window = nil
    self.pending = nil
    self.result = nil
    self.labels = {}
    self.previews = {}
    self.picker = nil
    self.codeField = nil
    self.keyField = nil
    self.hexField = nil
    self.colourResult = nil
    self.keyStatus = nil
    self.serverLabel = nil
    self.stale = nil
  end
  -- The Connection and Colours tabs each have a result line; both show the latest message.
  -- It is kept, so a rebuild (a peer's checkbox, a key becoming bound) shows it again.
  function self:message(value)
    self.lastMessage = value
    for _, line in ipairs({self.result, self.colourResult}) do
      pcall(function() line.content = value end)
    end
  end
  -- Rebuild on the next tick: a checkbox (which can't be set in place) or the "Use key on this
  -- character" button changed.
  function self:markStale() self.stale = true end
  local function text(field)
    if not field then return nil end
    local ok, value = pcall(function() return field:GetText() end)
    return ok and type(value) == "string" and value or nil
  end
  -- The look code this instance last put in its field. Anything else there was typed or pasted
  -- by the player (a partner's code) and is theirs to keep; the generated code is not a draft,
  -- and follows the settings whenever they change.
  self.generatedCode = nil
  local function typedCode()
    local value = text(self.codeField)
    if value ~= self.generatedCode then return value end
  end
  -- Shows the look code for the settings now, unless the player's own text is in the field
  -- (`force` replaces that too).
  local function showCode(force)
    if not self.codeField or (not force and (typedCode() or "") ~= "") then return end
    local code = lookcode.encode(get)
    if pcall(function() self.codeField:SetText(code, false) end) then self.generatedCode = code end
  end
  -- What the player had typed into the key, colour code and look code fields, so a rebuild (a
  -- resize, a smaller game window, a peer's checkbox) doesn't lose a half-pasted key or code.
  local function drafts()
    return {key = text(self.keyField), hex = text(self.hexField), code = typedCode()}
  end
  local function restore(saved)
    for name, field in pairs({key = self.keyField, hex = self.hexField, code = self.codeField}) do
      local value = saved[name]
      if value and value ~= "" then pcall(function() field:SetText(value, false) end) end
    end
  end
  -- The Colours-tab target being edited; kept across rebuilds.
  self.target = M.TARGETS[1][1]
  -- Whether the saved key is unbound, as the Connection tab was built for.
  self.builtUnbound = nil
  -- Build each section on its own: on beta one failing control used to blank everything below it.
  local function section(name, fn)
    local ok, err = pcall(fn)
    if not ok then
      self.failures[#self.failures + 1] = name .. ": " .. tostring(err):gsub("[%c]", " "):sub(1, 100)
    end
  end
  -- Current colour of a Colours-tab target, or nil when that fill is off.
  local function current(target)
    local style = shading.style(get)
    if target == "lockedBorder" then
      return style.rgb[2]
    elseif target == "rollableBorder" then
      return style.rgb[1]
    elseif target == "lockedFill" then
      return style.fill.locked
    elseif target == "partner" then
      return style.rgb.partner
    else
      return style.fill.available
    end
  end
  -- Brings every choice label, the look code, the colour previews and the key and server lines
  -- up to date in place.
  local function refresh()
    for key, entry in pairs(self.labels) do
      pcall(function()
        entry.text.content = M.choiceLine(entry.title, entry.choices, store:get(key, "String", entry.default))
      end)
    end
    if self.keyStatus then
      pcall(function() self.keyStatus.content = keyLine(store:get("personalKey", "String", "")) end)
    end
    if self.serverLabel then pcall(function() self.serverLabel.content = "Server: " .. store:server() end) end
    showCode()
    -- The picker shows the colour of the target being edited, as stored now.
    if self.picker then
      pcall(function() self.picker:SetValue(opaque(current(self.target) or M.NEUTRAL), false) end)
    end
    for target, entry in pairs(self.previews) do
      pcall(function()
        local rgb = current(target)
        entry.text.content = entry.title .. ": " .. (rgb and M.hex(rgb) or "off")
        entry.text.rgba = opaque(M.readable(rgb or M.NEUTRAL))
      end)
    end
  end
  self.refresh = refresh
  -- Keeps the other instance in step: in place for choices and colours, a rebuild for checkboxes.
  local function peers(rebuild)
    local peer = self.peer
    if not peer then return end
    if rebuild then peer:markStale() elseif peer.refresh then peer.refresh() end
  end
  self.peers = peers
  local function changed(key)
    refresh()
    peers(false)
    callbacks.settingChanged(key, true, self)
  end
  local function setColour(target, rgb)
    if target == "lockedBorder" or target == "rollableBorder" then
      -- Keep the other border colour as it looks now when leaving a preset.
      local style = shading.style(get)
      store:set("shadeRgbLocked", "String", M.hex(target == "lockedBorder" and rgb or style.rgb[2]))
      store:set("shadeRgbRollable", "String", M.hex(target == "rollableBorder" and rgb or style.rgb[1]))
      store:set("shadeColours", "String", "custom")
    elseif target == "lockedFill" then
      store:set("shadeRgbFillLocked", "String", M.hex(rgb))
      store:set("shadeFillLocked", "String", "custom")
    elseif target == "partner" then
      store:set("shadeRgbPartner", "String", M.hex(rgb))
    else
      store:set("shadeRgbFillRollable", "String", M.hex(rgb))
      store:set("shadeFillRollable", "String", "custom")
    end
    if self.picker then pcall(function() self.picker:SetValue(opaque(rgb), false) end) end
    changed("shadeColours")
  end
  -- A labelled row of buttons that stores one String choice.
  -- choices are {value, label} pairs; a stored value not among them shows as "Custom".
  local function choiceRow(page, key, title, default, choices)
    self.labels[key] = {text = page:AddText(M.choiceLine(title, choices, store:get(key, "String", default))),
      title = title, default = default, choices = choices}
    for i, choice in ipairs(choices) do
      page:AddSimpleButton(choice[2], function()
        store:set(key, "String", choice[1])
        changed(key)
      end, {inline = i > 1})
    end
  end
  -- One checkbox group; entries are {storeKey, label} pairs of Bool settings.
  local function checkboxes(page, entries, default)
    local choices = {}
    for _, entry in ipairs(entries) do
      choices[#choices + 1] = {text = entry[2], value = entry[1],
        selected = store:get(entry[1], "Bool", default)}
    end
    page:AddCheckboxButton(choices, {onChange = function(_, _, name, selected)
      store:set(name, "Bool", selected)
      -- Read back: a write that didn't stick is reported, and main keeps reports paused (beta,
      -- send switches) and retries it rather than sending under the old value.
      local ok, stored = store:read(name, "Bool")
      local verified = ok and stored == selected
      if not verified then
        self:message(M.UNSAVED)
      elseif self.lastMessage == M.UNSAVED or (self.peer and self.peer.lastMessage == M.UNSAVED) then
        self:message("Setting saved")
        if self.peer then self.peer:message("Setting saved") end
      end
      -- The grid line is part of the look code; the peer's rebuild shows its new one.
      showCode()
      peers(true)
      callbacks.settingChanged(name, verified, self, selected)
    end})
  end
  -- main saved a switch on retry: rebuild so the checkbox shows what is stored, and say so.
  function self:saved()
    self:markStale()
    self:message("Setting saved; reports resume")
  end
  -- After a key, server or binding change: both instances show the new key and server, and the
  -- "Use key on this character" button follows whether the key is now unbound.
  local function connectionChanged()
    callbacks.connectionChanged(self)
    refresh()
    peers(false)
  end
  local function connection(page)
    local key
    section("intro", function()
      page:AddText(M.KEY_HINT)
      page:AddText("Sends your location, levels, quests, achievements and items (worn, backpack, pouch, tool belt and bank) to your picker, and nothing else.")
    end)
    section("server", function()
      local names = {}
      -- Manifest-only extension: no server handles or hostnames are hardcoded in settings.
      for name in pairs(Plugin.urls) do names[#names + 1] = tostring(name) end
      table.sort(names)
      if #names == 0 then
        page:AddText("No servers in the manifest; see Diagnostics")
        return
      end
      -- A Hub build has one server, so there is nothing to choose.
      if #names == 1 then return end
      self.serverLabel = page:AddText("Server: " .. store:server())
      -- Plain buttons, not a combo box: the combo box opened empty in the beta settings layer.
      for i, name in ipairs(names) do
        -- Each server has its own saved key; see identity.switch.
        page:AddSimpleButton(name, function()
          -- A server choice that can't be read is never guessed: parking under the wrong name
          -- would hand this key to another server.
          local from = store:readServer()
          if not from then
            self:message("Couldn't read the server setting; try again")
            return
          end
          local failed = identity.switch(store, from, name)
          connectionChanged()
          local saved = store:get("personalKey", "String", "")
          if failed then
            self:message(failed)
          elseif from ~= name then
            self:message(saved ~= "" and ("Using the key saved for " .. name)
              or ("No key saved for " .. name .. " yet; paste it and Save"))
          end
        end, {inline = i > 1})
      end
    end)
    section("key", function()
      -- A masked field reads back empty, so the field is visible only while pasting; a saved key is
      -- never put back into it, which keeps it out of later screenshots.
      local saved = store:get("personalKey", "String", "")
      -- Kept so Save and Forget can update it; it used to say "not saved" after a good Save.
      self.keyStatus = page:AddText(keyLine(saved))
      local fieldOptions = {text = "",
        placeholder = saved ~= "" and "Paste a new key to replace it" or "Paste your personal plugin key",
        maxLength = 256}
      local modes = ui and ui.TextContentVisibilityMode
      if modes and modes.VISIBLE ~= nil then fieldOptions.visibility = modes.VISIBLE end
      key = page:AddTextField(fieldOptions)
      self.keyField = key
    end)
    section("buttons", function()
      page:AddSimpleButton("Save & connect", function()
        if not key then
          self:message("Key field unavailable; see Diagnostics")
          return
        end
        local text = key:GetText():match("^%s*(.-)%s*$")
        if text == "" then
          self:message("Paste a key first; the saved key is unchanged")
          return
        end
        if text:find("[%c]") then
          self:message("Key must be one line")
          return
        end
        -- The key belongs to the character it was saved on; see identity.lua.
        local failed = identity.save(store, text)
        connectionChanged()
        if failed then
          self:message(failed)
          return
        end
        pcall(function() key:SetText("", false) end)
        local saved = "Key saved, ends " .. text:sub(-4)
        self:message(saved)
        -- Check it straight away, so the player sees which character the picker knows.
        callbacks.test(function(result) self:message(saved .. ". " .. result) end)
      end)
      page:AddSimpleButton("Test connection", function()
        callbacks.test(function(message) self:message(message) end)
      end, {inline = true})
      -- Moved here from the panel so the HUD stays two buttons; the Home page has it too.
      page:AddSimpleButton("Sync now", function()
        local reply = callbacks.syncNow and callbacks.syncNow(function(msg) self:message(msg) end)
        self:message(reply or "Sync unavailable")
      end, {inline = true, tooltip = "Send your location, progress and items to the picker now"})
      page:AddSimpleButton("Forget key", function()
        -- Only this server's key; a parked copy of it would come back on the next switch.
        local server = store:readServer()
        local forgotten = server and store:forget() and store:forget(identity.parked(server))
        if key then key:SetText("", false) end
        connectionChanged()
        self:message(forgotten and "Key forgotten" or "Couldn't remove the key; try again")
      end)
      -- Only for a key saved before keys had owners. A key bound to another character never
      -- moves; that character's progress would go out under this one. Moves the local binding
      -- only; a picker-side name change requires a new key.
      self.builtUnbound = identity.unbound(store)
      if self.builtUnbound then
        page:AddSimpleButton("Use key on this character", function()
          local _, reply = identity.bind(store, identity.current())
          connectionChanged()
          self:message(reply)
        end, {inline = true})
      end
      self.result = page:AddText({text = self.lastMessage or "Save your key to connect.",
        height = 48, maxLines = 2})
    end)
    section("options", function()
      checkboxes(page, {
        {"sendSkills", "Send my levels"},
        {"sendQuests", "Send my quests"},
        {"sendAchievements", "Send my achievements"},
        {"sendItems", "Send my items and bank"},
        {"showPanel", "Show panel"},
      }, true)
      checkboxes(page, {{"beta", "I'm playing on the beta world (the picker ticks nothing)"}}, false)
      page:AddText("Nothing here unlocks a chunk. A name change in the picker can revoke your key; make a new one.")
      page:AddText("Pending equipment journals stay on this PC per character and key, even after Forget key, and can enter PC and picker backups (an encrypted cloud copy in the United States). See PRIVACY.md.")
    end)
  end
  local function look(page)
    section("borders", function()
      checkboxes(page, {
        {"shadeChunks", "Show chunk borders and fills"},
        {"shadeGrid", "Lines between locked chunks"},
        {"warnLocked", "Warn when I step from an unlocked chunk into a locked one"},
        {"warnRoll", "Tell me when a roll is waiting"},
        {"showPartner", "Show partners on the panel"},
      }, true)
      choiceRow(page, "shadeWidth", "Line width", "normal",
        {{"thin", "Thin"}, {"normal", "Normal"}, {"thick", "Thick"}})
      choiceRow(page, "shadeWalls", "Glow walls", "off", {{"off", "Off"}, {"low", "Low"}, {"tall", "Tall"}})
    end)
    section("fills", function()
      choiceRow(page, "shadeFillLocked", "Fill locked chunks", "dark",
        {{"dark", "Dark"}, {"grey", "Grey"}, {"tint", "Border colour"}, {"off", "Off"}})
      choiceRow(page, "shadeFillRollable", "Fill rollable chunks", "tint",
        {{"tint", "Border colour"}, {"same", "Same as locked"}, {"off", "Off"}})
      choiceRow(page, "shadeFillStyle", "Fill style", "haze",
        {{"haze", "Haze box"}, {"ground", "Ground only"}})
      choiceRow(page, "shadeFillStrength", "Fill strength", "strong",
        {{"light", "Light"}, {"medium", "Medium"}, {"strong", "Strong"}, {"solid", "Solid"}})
      choiceRow(page, "shadePartner", "Chunks only a partner unlocked", "outline",
        {{"outline", "Outline"}, {"tint", "Light tint"}, {"off", "Off"}})
      page:AddText("Pick exact colours on the Colours tab.")
    end)
    section("reset", function()
      page:AddSimpleButton("Reset look", function()
        local grid = store:get("shadeGrid", "Bool", true)
        local failed = false
        for _, entry in ipairs(M.defaultLook()) do
          if not store:set(entry[1], entry[2], entry[3]) then failed = true end
        end
        -- changed() refreshes both views: previews, the look code and the picker's colour for the
        -- target each is editing. The grid line is a checkbox, which only a rebuild can show.
        if grid ~= store:get("shadeGrid", "Bool", true) then
          self:markStale()
          peers(true)
        end
        changed("shadeColours")
        self:message(failed and "Couldn't reset every setting; try again" or "Look reset to the defaults")
      end, {tooltip = "Borders, fills and colours back to how they started"})
    end)
  end
  local function colours(page)
    section("presets", function()
      choiceRow(page, "shadeColours", "Border colours", "classic",
        {{"classic", "Red and amber"}, {"colourblind", "Blue and orange"}, {"subtle", "Subtle"}})
    end)
    section("previews", function()
      -- Each line is drawn in its own colour, so this list doubles as the preview.
      for _, entry in ipairs(M.TARGETS) do
        self.previews[entry[1]] = {text = page:AddText(entry[2]), title = entry[2]}
      end
    end)
    section("target", function()
      local label = M.TARGETS[1][2]
      for _, entry in ipairs(M.TARGETS) do
        if entry[1] == self.target then label = entry[2] end
      end
      local editing = page:AddText("Changing: " .. label)
      for i, entry in ipairs(M.TARGETS) do
        page:AddSimpleButton(entry[2], function()
          self.target = entry[1]
          editing.content = "Changing: " .. entry[2]
          if self.picker then
            pcall(function() self.picker:SetValue(opaque(current(self.target) or M.NEUTRAL), false) end)
          end
        end, {inline = i % 2 == 0})
      end
    end)
    section("picker", function()
      if not page.AddColourPicker then error("this PrettyUI has no colour picker") end
      -- The picker works in 0xRRGGBBAA; stored colours are 0xRRGGBB.
      self.picker = page:AddColourPicker({value = opaque(current(self.target) or M.NEUTRAL),
        title = "Chunk colour", tooltip = "Open the colour picker",
        onChange = function(_, colour) setColour(self.target, colour >> 8) end})
    end)
    section("swatches", function()
      for i, swatch in ipairs(M.PALETTE) do
        page:AddSimpleButton(swatch[1], function() setColour(self.target, swatch[2]) end,
          {inline = (i - 1) % 4 ~= 0, colour = opaque(M.readable(swatch[2])),
            tooltip = M.hex(swatch[2])})
      end
    end)
    section("hex", function()
      local field = page:AddTextField({text = "", placeholder = "Colour code, e.g. #FF3B30", maxLength = 7})
      self.hexField = field
      page:AddSimpleButton("Use code", function()
        local rgb = shading.hex(field:GetText())
        if rgb then
          setColour(self.target, rgb)
          pcall(function() field:SetText("", false) end)
        else
          self:message("Colour codes look like #FF3B30")
        end
      end)
    end)
    section("share", function()
      page:AddText("Share your look: copy this code, or paste a partner's code and use it.")
      local code = lookcode.encode(get)
      self.codeField = page:AddTextField({text = code, placeholder = "Look code, starts CP1", maxLength = 80})
      self.generatedCode = code
      page:AddSimpleButton("Use look code", function()
        local ok, text = pcall(function() return self.codeField:GetText() end)
        local entries = ok and lookcode.decode(text) or nil
        if not entries then
          self:message("That isn't a whole look code (it starts CP1.)")
          return
        end
        local grid = store:get("shadeGrid", "Bool", true)
        for _, entry in ipairs(entries) do store:set(entry[1], entry[2], entry[3]) end
        -- The pasted code is used: the field shows the settings' own code again.
        showCode(true)
        if grid ~= store:get("shadeGrid", "Bool", true) then
          self:markStale()
          peers(true)
        end
        changed("shadeColours")
        self:message("Look code used")
      end)
      self.colourResult = page:AddText({text = "", height = 24, maxLines = 1})
    end)
  end
  -- Tabs fill the given height; each page scrolls when its controls don't fit.
  local function fill(view, height)
    local pages
    section("tabs", function()
      if not view.AddTabs then return end
      local tabs = view:AddTabs({{text = "Connection"}, {text = "Look"}, {text = "Colours"}},
        {scrollable = true, height = math.max(M.MIN_TABS_H, height)})
      pages = {tabs:GetPage(1), tabs:GetPage(2), tabs:GetPage(3)}
    end)
    -- No tabs in this PrettyUI: one long page with headings instead.
    pages = pages or {view, view, view}
    connection(pages[1])
    if pages[2] == view then section("heading", function() view:AddTitle("Chunk borders") end) end
    look(pages[2])
    if pages[3] == view then section("heading", function() view:AddTitle("Colours") end) end
    colours(pages[3])
    refresh()
  end
  -- The hub's own page: its size is fixed by the hub, so offer the window instead of a title.
  function self:mount(parent)
    local typed = drafts()
    self:destroy()
    self.parent = parent
    self.failures = {}
    local view = prettyui.SimpleView.new(parent, {width = parent.width, height = parent.height})
    self.view = view
    section("window button", function()
      view:AddSimpleButton("Open in a bigger window", function() callbacks.openWindow() end,
        {tooltip = "Movable and resizable; remembers its size"})
    end)
    fill(view, parent.height - M.HUB_BUTTON_H)
    restore(typed)
  end
  function self:open()
    store:set("settingsWindow", "Bool", true)
    self.error = nil
    self:build()
  end
  -- Builds the window when it is marked open, at its saved size and position kept on screen.
  function self:build()
    local typed = drafts()
    self:destroy()
    self.failures = {}
    if not store:get("settingsWindow", "Bool", false) or self.error then return end
    local ok, err = pcall(function()
      local parent = ui.Interfaces:GetComponent(id.Component.TOPLEVEL_V2__PLUGIN_BUILD_LAYER_TOP)
      if not parent then return end
      local w = math.max(M.MIN_W, math.min(store:get("settingsW", "Int", M.DEFAULT_W), parent.width))
      local h = math.max(M.MIN_H, math.min(store:get("settingsH", "Int", M.DEFAULT_H), parent.height))
      local x = math.max(0, math.min(store:get("settingsX", "Int", math.floor((parent.width - w) / 2)),
        parent.width - w))
      local y = math.max(0, math.min(store:get("settingsY", "Int", math.floor((parent.height - h) / 2)),
        parent.height - h))
      local window = prettyui.Window.new(parent, {title = "Chunk Picker settings",
        x = x, y = y, width = w, height = h,
        resizable = true, minWidth = M.MIN_W, minHeight = M.MIN_H, scrollable = false,
        -- Closing only marks it; tick() tears it down outside PrettyUI's own close handling.
        onClose = function() store:set("settingsWindow", "Bool", false) end})
      self.window = window
      self.view = window
      self.built = {x = x, y = y, w = w, h = h}
      fill(window, h - M.CHROME)
      restore(typed)
    end)
    -- Don't retry a window that failed to build every second; Open tries again.
    if not ok then
      self.error = tostring(err):gsub("[%c]", " "):sub(1, 100)
      self.failures[#self.failures + 1] = "window: " .. self.error
    end
  end
  -- Keeps the window on screen after the game window shrinks, in place where it can be moved.
  -- A window now larger than the layer (or one that can't be moved) is rebuilt at a size that
  -- fits; whatever the player had typed into its fields comes back.
  function self:clamp()
    if not self.window then return end
    local x, y = require("layout").clamp(self.window)
    if not x then
      self:build()
      return
    end
    if self.built then
      self.built.x, self.built.y = x, y
      store:set("settingsX", "Int", x)
      store:set("settingsY", "Int", y)
    end
  end
  -- Whether this instance must rebuild: a peer changed a checkbox, or the key became bound or
  -- unbound since the Connection tab was built.
  local function outdated()
    return self.stale or (self.view ~= nil and self.builtUnbound ~= nil
      and self.builtUnbound ~= identity.unbound(store))
  end
  -- The hub's page has no tick of its own; main calls this once a second. A hidden page waits:
  -- the hub mounts it afresh when it opens again.
  function self:hubTick()
    if self.windowed or not self.view or not outdated() then return end
    local parent = self.parent
    if not require("home").visible(parent) then return end
    local ok = pcall(function() self:mount(parent) end)
    if not ok then self.stale = nil end
  end
  -- Once a second: follow close, moves and resizes. A new size rebuilds the tabs to fill it, but only
  -- after it has held for a second so a resize in progress isn't interrupted.
  function self:tick()
    if not self.windowed then return self:hubTick() end
    if self.window and outdated() then
      self:build()
      return
    end
    if not store:get("settingsWindow", "Bool", false) then
      if self.window then self:destroy() end
      return
    end
    if not self.window then
      if not self.error then self:build() end
      return
    end
    local x, y, w, h = geometry()
    if not x then
      self:build()
      return
    end
    if x ~= self.built.x or y ~= self.built.y then
      self.built.x = x
      self.built.y = y
      store:set("settingsX", "Int", x)
      store:set("settingsY", "Int", y)
    end
    if w == self.built.w and h == self.built.h then
      self.pending = nil
    elseif self.pending and self.pending.w == w and self.pending.h == h then
      self:build()
    else
      self.pending = {w = w, h = h}
    end
  end
  return self
end
return M
