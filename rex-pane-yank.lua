-- Yank the focused pane up/down (and left/right) through its tab, and across
-- tabs at the edges, so panes can be moved nearly anywhere with four keys.
--
--   inside a tab       swap with the neighbour on that side (layout kept)
--   top/bottom edge    join the previous/next tab, entering at its bottom/top
--   no tab there       break out into a new first/last tab
--   alone, only tab    nothing
--
-- left/right only swap; at a side edge nothing happens. The vertical tab list
-- reads top to bottom, as in rex-edge-nav.lua. A pane in a floating layer (a
-- popped-out pane) stays put. All of it runs on the server, so it works from
-- any client that sends the pane it was typed in.

local M = {}
local EPS = 1e-6

local function leaves(node, out)
  out = out or {}
  if not node then return out end
  if node.block_id then out[#out + 1] = { id = node.block_id, r = node.rect } end
  if node.split then leaves(node.split.before, out); leaves(node.split.after, out) end
  return out
end

local function tiled(w)
  for _, l in ipairs(w.layers or {}) do
    if l.kind == "tiled" then return l end
  end
end

local function overlap(a0, a1, b0, b1) return math.min(a1, b1) - math.max(a0, b0) end

-- The pane sharing `me`'s edge on side `dir`, the one overlapping it most.
local function neighbour(ls, me, dir)
  local r, best, most = me.r, nil, EPS
  for _, o in ipairs(ls) do
    local q, touch, span = o.r, false, 0
    if dir == "up" or dir == "down" then
      touch = dir == "up" and math.abs(q[2] + q[4] - r[2]) < EPS or dir == "down" and math.abs(q[2] - (r[2] + r[4])) < EPS
      span = overlap(q[1], q[1] + q[3], r[1], r[1] + r[3])
    else
      touch = dir == "left" and math.abs(q[1] + q[3] - r[1]) < EPS or dir == "right" and math.abs(q[1] - (r[1] + r[3])) < EPS
      span = overlap(q[2], q[2] + q[4], r[2], r[2] + r[4])
    end
    if o.id ~= me.id and touch and span > most then best, most = o.id, span end
  end
  return best
end

-- The widest pane along a tab's top (side "top") or bottom edge, leftmost first.
local function edge_pane(w, side)
  local best
  for _, o in ipairs(leaves((tiled(w) or {}).layout)) do
    local q = o.r
    local on = side == "top" and q[2] < EPS or side == "bottom" and q[2] + q[4] > 1 - EPS
    if on and (not best or q[3] > best.r[3] + EPS or math.abs(q[3] - best.r[3]) < EPS and q[1] < best.r[1]) then best = o end
  end
  return best and best.id
end

--- What yanking block_id toward dir does, without doing it:
--- { op = "swap", other } | { op = "move", anchor, side } | { op = "new_tab", first } | { op = "none" }
function M.plan(view, block_id, dir)
  local wins = view.windows or {}
  for i, w in ipairs(wins) do
    local layer = tiled(w)
    local ls = leaves(layer and layer.layout)
    for _, me in ipairs(ls) do
      if me.id == block_id then
        local other = neighbour(ls, me, dir)
        if other then return { op = "swap", other = other } end
        if dir ~= "up" and dir ~= "down" then return { op = "none" } end
        local adj = wins[dir == "up" and i - 1 or i + 1]
        if adj and tiled(adj) then
          local anchor = edge_pane(adj, dir == "up" and "bottom" or "top")
          if anchor then return { op = "move", anchor = anchor, side = dir == "up" and "after" or "before" } end
        end
        if #ls > 1 then return { op = "new_tab", first = dir == "up" and wins[1].window_id or nil } end
        return { op = "none" }
      end
    end
  end
  return { op = "none" } -- floating, or not found
end

local function ok(res, err, what)
  if res == nil then error(what .. ": " .. tostring(err)) end
  return res
end

--- Yank block_id toward dir ("up", "down", "left", "right"); returns the op done.
function M.yank(sid, block_id, dir)
  local S = rex.session
  local p = M.plan(ok(S.view{ session_id = sid }, nil, "view"), block_id, dir)
  if p.op == "swap" then
    ok(S.swap_blocks{ session_id = sid, block_id = block_id, other_block_id = p.other }, nil, "swap")
  elseif p.op == "move" then
    ok(S.move_block{ session_id = sid, block_id = block_id, anchor_block_id = p.anchor,
      direction = "vertical", side = p.side }, nil, "move")
  elseif p.op == "new_tab" then
    -- A window needs a block to exist: open one with a placeholder, move the
    -- pane in beside it, close the placeholder, then put the tab at its end.
    local made = ok(S.new_window{ session_id = sid, focus = false, layout = rex.layout.block{
      flavor = "com.superlogical.terminal.shell",
      options = { command = { "/bin/sh", "-c", "exec sleep 60" }, shell = "none" } } }, nil, "new_window")
    local hole = made.block_ids[1]
    ok(S.move_block{ session_id = sid, block_id = block_id, anchor_block_id = hole }, nil, "move")
    rex.call("block.close", { session_id = sid, block_id = hole })
    ok(S.move_window{ session_id = sid, window_id = made.window_id, before_window_id = p.first }, nil, "move_window")
  end
  if p.op ~= "none" then S.focus_block{ session_id = sid, block_id = block_id } end
  return p.op
end

return M
