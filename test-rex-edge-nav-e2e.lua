-- e2e for rex-edge-nav.lua's pane moves against a real server: run by
-- test-rex-edge-nav-e2e.sh in a throwaway session. Builds a left column of
-- three panes beside a right pane and walks it with M.run.
local sid = rex.args.sid
local M = H.edge_nav -- H: rex-init.lua's helpers, from rex-do-with-init.sh
local S = rex.session
local function shell()
  return rex.layout.block{ flavor = "com.superlogical.terminal.shell", options = { command = { "sleep", "120" }, shell = "none" } }
end
local made = S.new_window{ session_id = sid, layout = shell() }
for _, w in ipairs(S.view{ session_id = sid }.windows) do
  if w.window_id ~= made.window_id then S.close_window{ session_id = sid, window_id = w.window_id } end
end
local function split(anchor, direction)
  return S.new_split{ session_id = sid, anchor_id = anchor, direction = direction, side = "after", layout = shell() }.block_ids[1]
end
local A = made.block_ids[1]
local R = split(A, "horizontal")
local B = split(A, "vertical")
local C = split(B, "vertical")
local name = { [A] = "A", [B] = "B", [C] = "C", [R] = "R" }
local function focused()
  for _, w in ipairs(S.view{ session_id = sid }.windows) do
    if w.window_id == made.window_id then return name[w.focused_block_id] or tostring(w.focused_block_id) end
  end
end
local fails, out = 0, {}
local function step(from, dir, want)
  local id = ({ A = A, B = B, C = C, R = R })[from]
  S.focus_block{ session_id = sid, block_id = id }
  M.run({ session_id = sid, block_id = id }, dir)
  local got = focused()
  local ok = got == want
  if not ok then fails = fails + 1 end
  out[#out + 1] = (ok and "ok   " or "FAIL ") .. from .. " " .. dir .. " -> " .. got .. (ok and "" or (" want " .. want))
end
step("A", "down", "B")
step("B", "down", "C")
step("C", "up", "B")
step("B", "up", "A")
step("C", "right", "R")
step("B", "right", "R")
step("R", "left", "A")   -- A overlaps R the most: B was split from it, then C from B
out[#out + 1] = fails == 0 and "PASS" or "FAIL"
return table.concat(out, "\n")
