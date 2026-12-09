-- Decides when a report is due: after the position has held still for a second, on new
-- progress, or as a once-a-minute heartbeat. Only a report the picker accepted (ack) counts
-- as sent, so a failed send never uses up the change it carried.
local location = require("location")
-- MOVE_SETTLE_S: how long a new position must hold before it is reported. HEARTBEAT_S: the
-- longest gap between reports while nothing changes.
local M = {MOVE_SETTLE_S = 1, HEARTBEAT_S = 60}
function M.new()
  local self = {}
  function self:reset()
    self.candidate = nil  -- latest position seen
    self.since = nil      -- when the candidate was first seen
    self.sent = nil       -- signature of the last position the picker accepted
    self.lastSent = nil   -- when the picker last accepted a report
    self.forced = nil     -- Sync now: report without waiting for a change
  end
  function self:observe(position, now)
    local signature = location.signature(position)
    if signature ~= location.signature(self.candidate) then
      self.candidate = position
      self.since = now
    end
  end
  -- Sync now: reports go without waiting for a move or the minute heartbeat, until main turns it off.
  function self:force(on) self.forced = on ~= false or nil end
  -- `progress` is true when the report carries anything besides the position.
  function self:due(now, progress)
    -- Wait after a move so walking across a border doesn't send every square. Sync now skips
    -- the wait: the player asked for this report, and the position is already a valid read.
    if not self.candidate or not self.since then return false end
    if not self.forced and now - self.since < M.MOVE_SETTLE_S then return false end
    return progress or self.forced or self.sent ~= location.signature(self.candidate)
      or not self.lastSent or now - self.lastSent >= M.HEARTBEAT_S
  end
  function self:ack(position, now)
    self.sent = location.signature(position)
    self.lastSent = now
  end
  self:reset()
  return self
end
return M
