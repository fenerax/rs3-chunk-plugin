-- Window placement shared by the panel and the Tasks window: the plugin layer they live on,
-- keeping a window on screen, and moving one back after the client window shrinks without
-- tearing it down. Every client call is guarded; nil means "couldn't tell", and callers
-- rebuild in that case.
local M = {}

-- The top plugin build layer every window is created on, or nil before the UI is ready.
function M.parent()
  local ok, parent = pcall(function()
    return ui.Interfaces:GetComponent(id.Component.TOPLEVEL_V2__PLUGIN_BUILD_LAYER_TOP)
  end)
  return ok and parent or nil
end

-- The nearest x, y that keeps a w x h window inside a pw x ph layer (top-left wins when the
-- window is larger than the layer).
function M.fit(x, y, w, h, pw, ph)
  return math.max(0, math.min(x, math.max(0, pw - w))), math.max(0, math.min(y, math.max(0, ph - h)))
end

-- A PrettyUI window's root position and size, floored, or nil when they can't be read.
-- `root` is an undocumented PrettyUI field confirmed on beta.
function M.geometry(window)
  local ok, x, y, w, h = pcall(function()
    local root = window.root
    return root.x, root.y, root.width, root.height
  end)
  if ok and type(x) == "number" and type(y) == "number" and type(w) == "number" and type(h) == "number" then
    return math.floor(x), math.floor(y), math.floor(w), math.floor(h)
  end
end

-- Moves `window` back inside the layer with root:SetPos, keeping it (and whatever a drag left
-- it showing) alive. Returns the new x, y, or nil when the window must be rebuilt instead: its
-- root can't be read or moved, there is no layer, or it no longer fits the layer at all.
function M.clamp(window)
  local x, y, w, h = M.geometry(window)
  local parent = M.parent()
  if not x or not parent then return nil end
  local ok, pw, ph = pcall(function() return parent.width, parent.height end)
  if not ok or type(pw) ~= "number" or type(ph) ~= "number" or w > pw or h > ph then return nil end
  local nx, ny = M.fit(x, y, w, h, pw, ph)
  if nx == x and ny == y then return x, y end
  local moved = pcall(function() window.root:SetPos(nx, ny) end)
  if not moved then return nil end
  return nx, ny
end
return M
