-- Pop a pane out into a floating layer covering most of its window, so the
-- other panes stay visible around it; toggle again to put it back.
--
-- A placeholder block holds the pane's slot in the layout while it floats.
-- Moving in and out is a swap with that placeholder (session.swap_blocks),
-- which leaves every split, ratio and ID as it was, so the restore is exact.
-- The placeholder's label ends with the pane's block ID, so no state lives
-- in Lua and a config reload doesn't lose track of popped-out panes.
--
-- Rex animates zoom but not floating-layer bounds, so the layer is grown out
-- of the pane's slot (and shrunk back onto it) in eased steps.
--
-- The placeholder runs `rex wait` on the pane: if the pane ends while popped
-- out, the placeholder exits too and its slot closes like any finished pane.

local M = {}

M.bounds = { 0.05, 0.05, 0.9, 0.9 }
M.frames, M.duration = 12, 0.2 -- frames = 0 jumps straight there

local tag = "popped out "

local function short(block_id) return block_id:sub(-12) end

local function hole_cmd(block_id)
  return {
    "/bin/sh", "-c", [[
printf '\033[2J\033[H\033[?25l\033[2m  popped out\033[0m'
R="$REX_BIN_DIR/rex"
[ -x "$R" ] || exec sh -c 'while :; do sleep 86400; done'
while :; do
  "$R" wait "$1" >/dev/null 2>&1
  sleep 0.3
  "$R" block inspect "$1" >/dev/null 2>&1 || exit 0
done]], "popout-hole", block_id,
  }
end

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
  local want = tag .. short(block_id)
  for _, w in ipairs(view.windows or {}) do
    for _, l in ipairs(w.layers or {}) do
      for _, b in ipairs(l.blocks or {}) do
        if b.label == want then return b.block_id end
      end
    end
  end
end

-- The block's rect in its window's tiled layout, as [x, y, w, h] fractions.
local function slot_rect(node, block_id)
  if not node then return end
  if node.block_id == block_id then return node.rect end
  if node.split then
    return slot_rect(node.split.before, block_id) or slot_rect(node.split.after, block_id)
  end
end

local function tiled_rect(win, block_id)
  for _, l in ipairs(win.layers or {}) do
    if l.kind == "tiled" then return slot_rect(l.layout, block_id) end
  end
end

-- rex.exec in a config action doesn't block the client.
local function pause(s)
  if s > 0 and rex.exec then rex.exec({ "sleep", string.format("%.3f", s) }) end
end

local function lerp(a, b, t) return a + (b - a) * t end

local function animate(sid, layer_id, from, to)
  local n = M.frames
  for i = 1, math.max(n, 1) do
    local t = n < 1 and 1 or 1 - (1 - i / n) ^ 3 -- ease-out cubic
    local r = t >= 1 and to or { lerp(from[1], to[1], t), lerp(from[2], to[2], t),
                                 lerp(from[3], to[3], t), lerp(from[4], to[4], t) }
    rex.session.resize_layer{ session_id = sid, layer_id = layer_id, bounds = r }
    if i < n then pause(M.duration / n) end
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
    -- Back in: shrink onto the slot, swap into it, and close the layer, which
    -- now holds the placeholder. Swap and close go back to back so the
    -- placeholder barely gets a frame.
    local hw = where(view, hole)
    local r = hw and tiled_rect(hw, hole)
    if r and layer.kind ~= "tiled" then animate(sid, layer.layer_id, layer.bounds, r) end
    check(S.swap_blocks{ session_id = sid, block_id = block_id, other_block_id = hole }, nil, "swap")
    if layer.kind ~= "tiled" then
      check(S.close_layer{ session_id = sid, layer_id = layer.layer_id }, nil, "close_layer")
    end
    S.focus_block{ session_id = sid, block_id = block_id }
    return "in"
  end

  if layer.kind ~= "tiled" then error("pane already floats") end
  -- Out: open the layer over the pane's own slot, swap the pane into it,
  -- then grow the layer out from there.
  local r = tiled_rect(win, block_id) or M.bounds
  local made = check(S.new_layer{
    session_id = sid,
    window_id = win.window_id,
    bounds = r,
    layout = rex.layout.block{
      flavor = "com.superlogical.terminal.shell",
      options = { command = hole_cmd(block_id), shell = "none" },
    },
  }, nil, "new_layer")
  local new_hole = made.block_ids[1]
  check(S.swap_blocks{ session_id = sid, block_id = block_id, other_block_id = new_hole }, nil, "swap")
  check(S.set_block_label{ session_id = sid, block_id = new_hole, label = tag .. short(block_id) }, nil, "label")
  S.focus_block{ session_id = sid, block_id = block_id }
  pause(0.03)
  animate(sid, made.layer_id, r, M.bounds)
  return "out"
end

return M
