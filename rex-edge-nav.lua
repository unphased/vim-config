-- ctrl+k / ctrl+j past the top or bottom pane go on to the previous or next tab
-- (the vertical tab list reads top to bottom).
--
-- The app owns focus movement, so this only decides and queues the app's own
-- action: pane.focus without wrap, or the tab step. In a tiled layout a pane
-- has a neighbour above unless its rect starts at y = 0 (below: ends at 1).
-- A pane in a floating layer (a popped-out pane) just moves focus as usual.

local M = {}
local EPS = 1e-6

local function rect_of(node, id)
  if not node then return nil end
  if node.block_id == id then return node.rect end
  local s = node.split
  return s and (rect_of(s.before, id) or rect_of(s.after, id)) or nil
end

--- "pane" or "tab": what moving `dir` (up/down) from `block_id` does: the pane
--- the key was pressed in. The server's active_window_id / focused_block_id can
--- lag behind the app, so they are only the fallback when no block is given.
function M.decide(view, dir, block_id)
  for _, w in ipairs(view.windows or {}) do
    local id = block_id or (w.window_id == view.active_window_id and w.focused_block_id)
    for _, layer in ipairs(id and w.layers or {}) do
      local r = layer.kind == "tiled" and rect_of(layer.layout, id)
      if r then
        local at_edge = dir == "up" and r[2] < EPS or dir == "down" and r[2] + r[4] > 1 - EPS
        return at_edge and "tab" or "pane"
      end
    end
  end
  return "pane"
end

local function leaves(node, out)
  if node and node.block_id then out[#out + 1] = node
  elseif node and node.split then leaves(node.split.before, out); leaves(node.split.after, out) end
  return out
end

-- Edges of adjacent panes can differ by a rounding error (one ulp), and Rex's
-- own pane.focus then finds no neighbour; this compares edges with a tolerance.
local EDGE = 1e-4
local AXES = { -- dir -> the axis crossed (1 = x, 2 = y), and the side moved to
  left = { 1, -1 }, right = { 1, 1 }, up = { 2, -1 }, down = { 2, 1 } }

--- The pane next to `block_id` in direction `dir` within its tiled layer: the
--- one sharing that edge that overlaps it most (the first on a tie), or nil.
function M.neighbor(view, dir, block_id)
  local axis, side = AXES[dir][1], AXES[dir][2]
  local other = 3 - axis
  for _, w in ipairs(view.windows or {}) do
    for _, layer in ipairs(w.layers or {}) do
      local panes = layer.kind == "tiled" and leaves(layer.layout, {}) or {}
      local me
      for _, p in ipairs(panes) do if p.block_id == block_id then me = p.rect end end
      if me then
        local edge = side > 0 and me[axis] + me[axis + 2] or me[axis]
        local best, best_overlap
        for _, p in ipairs(panes) do
          local r = p.rect
          local their = side > 0 and r[axis] or r[axis] + r[axis + 2]
          local overlap = math.min(me[other] + me[other + 2], r[other] + r[other + 2])
            - math.max(me[other], r[other])
          if p.block_id ~= block_id and math.abs(their - edge) < EDGE and overlap > EDGE
            and (not best or overlap > best_overlap + EDGE) then
            best, best_overlap = p.block_id, overlap
          end
        end
        return best
      end
    end
  end
  return nil
end

-- Rex's own app follows a focus change made on the server. rootshell does only
-- from the build after 1.0.20-200 (kitknox/rootshell#895). A script has no app.
local function follows_server(ctx)
  if not ctx.client_id then return true end
  local r = rex.call("client.inspect", { client_id = ctx.client_id })
  local info = r and r.client and r.client.info
  return info and info.name == "Rex"
end

function M.run(ctx, dir)
  local vertical = dir == "up" or dir == "down"
  local view = rex.session.view{ session_id = ctx.session_id }
  if vertical and M.decide(view, dir, ctx.block_id) == "tab" then
    rex.client.queue(dir == "up" and "client.tab.previous" or "client.tab.next")
    return true
  end
  local to = ctx.block_id and (vertical or follows_server(ctx)) and M.neighbor(view, dir, ctx.block_id)
  if to then
    rex.session.focus_block{ session_id = ctx.session_id, block_id = to }
  else -- the app's own move: a floating pane, no block, or left/right at the edge (wraps)
    rex.client.queue("pane.focus", { direction = dir, wrap = not vertical })
  end
  return true
end

return M
