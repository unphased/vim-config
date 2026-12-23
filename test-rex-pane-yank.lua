-- e2e for H.pane_yank, run by test-rex-pane-yank.sh inside a throwaway
-- session, with rex-init.lua's helpers in H (rex-do-with-init.sh).
local yank = H.pane_yank -- H: rex-init.lua's helpers, from rex-do-with-init.sh
local S, sid = rex.session, rex.args.sid
local fails = 0

local function check(ok, what)
  print((ok and "ok   " or "FAIL ") .. what)
  if not ok then fails = fails + 1 end
end

local function shell()
  return rex.layout.block{ flavor = "com.superlogical.terminal.shell",
    options = { command = { "/bin/sh", "-c", "exec sleep 600" }, shell = "none" } }
end

local function view() return S.view{ session_id = sid } end

local function rect_of(node, id)
  if not node then return end
  if node.block_id == id then return node.rect end
  local s = node.split
  return s and (rect_of(s.before, id) or rect_of(s.after, id))
end

-- index of the window holding block id, and its rect there
local function locate(id)
  for i, w in ipairs(view().windows) do
    for _, l in ipairs(w.layers) do
      local r = l.kind == "tiled" and rect_of(l.layout, id)
      if r then return i, r end
    end
  end
end

-- Start over: one tab holding the first block of a fresh window, every other closed.
local function reset()
  local made = S.new_window{ session_id = sid, layout = shell() }
  for _, w in ipairs(view().windows) do
    if w.window_id ~= made.window_id then S.close_window{ session_id = sid, window_id = w.window_id } end
  end
  return made.window_id, made.block_ids[1]
end

local function split(anchor, direction)
  return S.new_split{ session_id = sid, anchor_id = anchor, direction = direction, side = "after", layout = shell() }.block_ids[1]
end

-- 1. Inside a tab: swap with the pane above, keeping the layout.
local _, top = reset()
local bottom = split(top, "vertical")
check(yank.yank(sid, bottom, "up") == "swap", "bottom pane yanked up swaps")
local _, r = locate(bottom)
check(r[2] < 1e-6, "it now holds the top slot")

-- 2. At the top of the first tab: breaks out into a new first tab.
check(yank.yank(sid, bottom, "up") == "new_tab", "top pane of first tab yanked up breaks out")
local v = view()
check(#v.windows == 2, "two tabs")
check(locate(bottom) == 1, "new tab is first")
check(locate(top) == 2, "the rest stay in the old tab")

-- 3. Alone in its tab with a tab below: joins that tab at its top, old tab closes.
check(yank.yank(sid, bottom, "down") == "move", "lone pane yanked down moves into next tab")
v = view()
check(#v.windows == 1, "emptied tab closed")
local wi, rb = locate(bottom)
local _, rt = locate(top)
check(wi == 1 and rb[2] < 1e-6 and rt[2] > 0, "it entered above the pane there")

-- 4. Down from the bottom of the last tab: new last tab.
check(yank.yank(sid, top, "down") == "new_tab", "bottom pane of last tab yanked down breaks out")
check(locate(top) == 2 and #view().windows == 2, "new tab is last")

-- 5. Up from the top of a tab with a tab above: joins it at the bottom.
check(yank.yank(sid, top, "up") == "move", "pane yanked up into previous tab")
wi, rt = locate(top)
_, rb = locate(bottom)
check(wi == 1 and #view().windows == 1 and rt[2] > 0 and rb[2] < 1e-6, "it entered below the pane there")

-- 6. Alone in the only tab: nothing to do.
local _, solo = reset()
check(yank.yank(sid, solo, "up") == "none", "lone pane in lone tab stays")
check(#view().windows == 1, "still one tab")

-- 7. Left/right swap inside a tab; at the side edge nothing happens.
local right = split(solo, "horizontal")
check(yank.yank(sid, right, "left") == "swap", "right pane yanked left swaps")
local _, rr = locate(right)
check(rr[1] < 1e-6, "it now holds the left slot")
check(yank.yank(sid, right, "left") == "none", "at the left edge nothing happens")

-- 8. The focused pane follows the yank.
check(view().windows[1].focused_block_id == right, "yanked pane keeps focus")

print(fails == 0 and "PASS" or ("FAILED " .. fails))
