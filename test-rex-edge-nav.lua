-- Unit test for rex-edge-nav.lua's decide(): run with `lua test-rex-edge-nav.lua`.
-- The decision must follow the pane the key was pressed in (ctx.block_id), not
-- the server's active_window_id / focused_block_id, which can be stale.
local M = dofile((arg[0]:match("^(.*)/") or ".") .. "/rex-edge-nav.lua")
local fails = 0
local function check(name, got, want)
  local ok = got == want
  if not ok then fails = fails + 1 end
  print((ok and "ok   " or "FAIL ") .. name .. (ok and "" or (": got " .. tostring(got) .. ", want " .. tostring(want))))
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
-- The user's tab: a left column of three panes whose shared edge differs by one
-- ulp (B ends at 0.46308955627175863, C starts at 0.4630895562717586), a full-
-- height middle pane, and a right column of two. Rex's own pane.focus can't get
-- from B down to C; neighbor() must tolerate the rounding.
local function r(id, x, y, w, h) return { block_id = id, rect = { x, y, w, h } } end
local split = function(a, b) return { split = { before = a, after = b } } end
local tab = { windows = { { window_id = "t", layers = { { kind = "tiled", layout = split(
  split(split(r("A", 0, 0, 0.28979203584537727, 0.2500683603867496),
              r("B", 0, 0.2500683603867496, 0.28979203584537727, 0.21302119588500898)),
        r("C", 0, 0.4630895562717586, 0.28979203584537727, 0.5369104437282415)),
  split(r("M", 0.28979203584537727, 0, 0.35510398207731136, 1),
        split(r("RT", 0.6448960179226886, 0, 0.35510398207731136, 0.5),
              r("RB", 0.6448960179226886, 0.5, 0.35510398207731136, 0.5)))) } } } } }
check("B down -> C across a one-ulp edge", M.neighbor(tab, "down", "B"), "C")
check("C up -> B", M.neighbor(tab, "up", "C"), "B")
check("A down -> B", M.neighbor(tab, "down", "A"), "B")
check("C right -> M", M.neighbor(tab, "right", "C"), "M")
check("M left -> C (overlaps the left column most)", M.neighbor(tab, "left", "M"), "C")
check("RB left -> M", M.neighbor(tab, "left", "RB"), "M")
check("M right -> RT (tie goes to the first)", M.neighbor(tab, "right", "M"), "RT")
check("RT down -> RB", M.neighbor(tab, "down", "RT"), "RB")
check("A up -> none", M.neighbor(tab, "up", "A"), nil)
check("RT right -> none", M.neighbor(tab, "right", "RT"), nil)
print(fails == 0 and "PASS" or "FAIL")
os.exit(fails == 0 and 0 or 1)
