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

function M.run(ctx, dir)
  local view = rex.session.view{ session_id = ctx.session_id }
  if M.decide(view, dir, ctx.block_id) == "tab" then
    rex.client.queue(dir == "up" and "client.tab.previous" or "client.tab.next")
  else
    rex.client.queue("pane.focus", { direction = dir, wrap = false })
  end
  return true
end

return M
