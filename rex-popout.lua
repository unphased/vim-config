-- Pop a pane out into a floating layer covering most of its window, so the
-- other panes stay visible around it; toggle again to put it back.
--
-- A placeholder block holds the pane's slot in the layout while it floats.
-- Moving in and out is a swap with that placeholder (session.swap_blocks),
-- which leaves every split, ratio and ID as it was, so the restore is exact.
-- The placeholder's label ends with the pane's block ID, so no state lives
-- in Lua and a config reload doesn't lose track of popped-out panes.

local M = {}

M.bounds = { 0.05, 0.05, 0.9, 0.9 }
local tag = "popped out "

local hole_cmd = {
  "/bin/sh", "-c",
  "printf '\\033[?25l\\033[2m  popped out\\033[0m'; while :; do sleep 86400; done",
}

local function where(view, block_id)
  for _, w in ipairs(view.windows or {}) do
    for _, l in ipairs(w.layers or {}) do
      for _, b in ipairs(l.blocks or {}) do
        if b.block_id == block_id then return w, l end
      end
    end
  end
end

local function find_hole(view, block_id)
  for _, w in ipairs(view.windows or {}) do
    for _, l in ipairs(w.layers or {}) do
      for _, b in ipairs(l.blocks or {}) do
        if b.label == tag .. block_id then return b.block_id end
      end
    end
  end
end

local function check(res, err, what)
  if res == nil then error(what .. ": " .. tostring(err)) end
  return res
end

-- Returns "out" or "in". sid may be nil inside an action (filled in by Rex).
function M.toggle(sid, block_id)
  assert(block_id, "no pane")
  local S = rex.session
  local view = check(S.view{ session_id = sid }, nil, "view")
  local win, layer = where(view, block_id)
  if not win then error("pane not in a window") end
  local hole = find_hole(view, block_id)

  if hole then
    -- Back in: swap into the slot, then drop the layer (now holding the hole).
    check(S.swap_blocks{ session_id = sid, block_id = block_id, other_block_id = hole }, nil, "swap")
    local v2 = check(S.view{ session_id = sid }, nil, "view")
    local _, hl = where(v2, hole)
    if hl and hl.kind ~= "tiled" then
      check(S.close_layer{ session_id = sid, layer_id = hl.layer_id }, nil, "close_layer")
    end
    S.focus_block{ session_id = sid, block_id = block_id }
    return "in"
  end

  if layer.kind ~= "tiled" then error("pane already floats") end
  local made = check(S.new_layer{
    session_id = sid,
    window_id = win.window_id,
    bounds = M.bounds,
    layout = rex.layout.block{
      flavor = "com.superlogical.terminal.shell",
      options = { command = hole_cmd, shell = "none" },
    },
  }, nil, "new_layer")
  local new_hole = made.block_ids[1]
  check(S.set_block_label{ session_id = sid, block_id = new_hole, label = tag .. block_id }, nil, "label")
  check(S.swap_blocks{ session_id = sid, block_id = block_id, other_block_id = new_hole }, nil, "swap")
  S.focus_block{ session_id = sid, block_id = block_id }
  return "out"
end

return M
