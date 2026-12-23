-- Unit test for rex-init.lua's edge_nav: run with `lua test-rex-edge-nav.lua`.
-- The decision must follow the pane the key was pressed in (ctx.block_id), not
-- the server's active_window_id / focused_block_id, which can be stale.
-- rex-init.lua returns its helpers. Load it the way rootplex does: with no os,
-- io, or any way to load another file.
local here = arg[0]:match("^(.*)/") or "."
local noop = function() end
rex = { bind = noop, action = noop }
local src = assert(io.open(here .. "/rex-init.lua")):read("*a")
local env = setmetatable({}, { __index = function(_, k)
  local gone = { os = 1, io = 1, dofile = 1, loadfile = 1, load = 1, loadstring = 1, require = 1 }
  if not gone[k] then return _G[k] end
end })
local M = assert(load(src, "rex-init.lua", "t", env))().edge_nav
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
-- run() for left/right. Mac tab on 2026-12-22: M's right edge is one ulp past
-- R's left edge, so Rex's own pane.focus missed R and wrapped to TL. rootshell
-- 1.0.20 doesn't follow the server's focus, so there it stays the app's action.
local live = { windows = { { window_id = "t", layers = { { kind = "tiled", layout = split(
  split(r("TL", 0, 0, 0.3169688592810719, 0.4693152355971263),
        r("BL", 0, 0.4693152355971263, 0.3169688592810719, 0.5306847644028737)),
  split(r("M", 0.3169688592810719, 0, 0.36864972766964904, 1),
        r("R", 0.6856185869507209, 0, 0.3143814130492791, 1))) } } } } }
local function run(app, dir, from)
  local did
  rex = {
    session = { view = function() return live end,
      focus_block = function(a) did = "focus " .. a.block_id end },
    client = { queue = function(name, a) did = name .. " " .. a.direction .. " wrap=" .. tostring(a.wrap ~= false) end },
    call = function(_, a) return { client = { info = { name = a.client_id } } } end,
  }
  M.run({ session_id = "s", block_id = from, client_id = app }, dir)
  return did
end
check("Rex: M right -> R, not a wrap to TL", run("Rex", "right", "M"), "focus R")
check("Rex: M left -> BL", run("Rex", "left", "M"), "focus BL")
check("Rex: R right still wraps", run("Rex", "right", "R"), "pane.focus right wrap=true")
check("rootshell: M right is the app's move", run("rootshell", "right", "M"), "pane.focus right wrap=true")
check("rootshell: TL down unchanged", run("rootshell", "down", "TL"), "focus BL")
print(fails == 0 and "PASS" or "FAIL")
os.exit(fails == 0 and 0 or 1)
