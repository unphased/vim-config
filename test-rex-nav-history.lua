-- e2e for H.nav_history as the server loaded it (nav_back / nav_forward actions), run by
-- test-rex-nav-history.sh against a throwaway session.
local sid = rex.args.sid
local function sh() return rex.layout.block{ flavor = "com.superlogical.terminal.shell", options = { command = { "sleep", "120" }, shell = "none" } } end
local a = rex.session.new_window{ session_id = sid, focus = false, layout = sh() }
local b = rex.session.new_window{ session_id = sid, focus = false, layout = sh() }
local A, B = a.block_ids[1], b.block_ids[1]
local C = rex.session.view{ session_id = sid }.windows[1].focused_block_id
local name = { [A] = "A", [B] = "B", [C] = "C" }
local function focused()
  local v = rex.session.view{ session_id = sid }
  for _, w in ipairs(v.windows) do
    if w.window_id == v.active_window_id then return name[w.focused_block_id] or w.focused_block_id end
  end
end
local fails, out = 0, {}
local function step(action, want)
  local _, err = rex.invoke(action, action == "nav_back" and { session_id = sid } or nil)
  local got = focused()
  local ok = got == want and not err
  if not ok then fails = fails + 1 end
  out[#out + 1] = (ok and "ok   " or "FAIL ") .. action .. " -> " .. tostring(got) .. (ok and "" or (" want " .. want .. (err and (" err " .. tostring(err)) or "")))
end
for _, id in ipairs{ A, B, C } do rex.session.focus_block{ session_id = sid, block_id = id } end
step("nav_back", "B")
step("nav_back", "A")
step("nav_forward", "B")
step("nav_forward", "C")
step("nav_forward", "C")   -- nothing left forward
step("nav_back", "B")
step("nav_back", "A")
rex.session.focus_block{ session_id = sid, block_id = C }  -- moving elsewhere starts over
step("nav_forward", "C")
step("nav_back", "A")
step("nav_forward", "C")
out[#out + 1] = fails == 0 and "PASS" or "FAIL"
return table.concat(out, "\n")
