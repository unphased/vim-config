-- Unit test for rex-edge-nav.lua's decide(): run with `lua test-rex-edge-nav.lua`.
-- The decision must follow the pane the key was pressed in (ctx.block_id), not
-- the server's active_window_id / focused_block_id, which can be stale.
local M = dofile((arg[0]:match("^(.*)/") or ".") .. "/rex-edge-nav.lua")
local fails = 0
local function check(name, got, want)
  local ok = got == want
  if not ok then fails = fails + 1 end
  print((ok and "ok   " or "FAIL ") .. name .. (ok and "" or (": got " .. tostring(got) .. ", want " .. want)))
end
local function leaf(id, y, h) return { block_id = id, rect = { 0, y, 1, h } } end
-- Tab 1: top/bottom split; tabs 2, 3: one pane each.
local view = {
  active_window_id = "w1",
  windows = {
    { window_id = "w1", focused_block_id = "bot", layers = { { kind = "tiled",
      layout = { split = { before = leaf("top", 0, 0.5), after = leaf("bot", 0.5, 0.5) } } } } },
    { window_id = "w2", focused_block_id = "solo2", layers = { { kind = "tiled", layout = leaf("solo2", 0, 1) } } },
    { window_id = "w3", focused_block_id = "solo3", layers = { { kind = "tiled", layout = leaf("solo3", 0, 1) } } },
  },
}
check("bottom pane up -> pane", M.decide(view, "up", "bot"), "pane")
check("top pane up -> tab", M.decide(view, "up", "top"), "tab")
check("top pane down -> pane", M.decide(view, "down", "top"), "pane")
check("lone pane in tab 2 up, stale active tab 1 -> tab", M.decide(view, "up", "solo2"), "tab")
check("lone pane in tab 3 up, stale active tab 1 -> tab", M.decide(view, "up", "solo3"), "tab")
check("lone pane in tab 2 down -> tab", M.decide(view, "down", "solo2"), "tab")
check("no block id falls back to active window", M.decide(view, "up"), "pane")
print(fails == 0 and "PASS" or "FAIL")
os.exit(fails == 0 and 0 or 1)
