-- e2e for H.pane_resize, run by test-rex-pane-resize.sh inside a throwaway
-- session, with rex-init.lua's helpers in H (rex-do-with-init.sh).
local S, sid = rex.session, rex.args.sid
local fails = 0

local function shell()
  return rex.layout.block{ flavor = "com.superlogical.terminal.shell",
    options = { command = { "/bin/sh", "-c", "exec sleep 600" }, shell = "none" } }
end
local function split(anchor, direction)
  return S.new_split{ session_id = sid, anchor_id = anchor, direction = direction, side = "after", layout = shell() }.block_ids[1]
end

-- a | (b over (c | d)): borders a|bcd at x, b/cd at y, c|d at x.
local made = S.new_window{ session_id = sid, layout = shell() }
local a = made.block_ids[1]
local b = split(a, "horizontal")
local c = split(b, "vertical")
local d = split(c, "horizontal")

local function ratios()
  for _, w in ipairs(S.view{ session_id = sid }.windows) do
    if w.window_id == made.window_id then
      local root = w.layers[1].layout.split
      local right = root.after.split
      return { root.ratio, right.ratio, right.after.split.ratio }
    end
  end
end

local function step(what, block, dir, amount, want)
  H.pane_resize(sid, block, dir, amount)
  local got, ok = ratios(), true
  for i = 1, 3 do ok = ok and math.abs(got[i] - want[i]) < 1e-6 end
  print((ok and "ok   " or "FAIL ") .. what .. (ok and "" or ": " .. table.concat(got, " ")))
  if not ok then fails = fails + 1 end
end

step("right from the left pane", a, "right", 5, { .55, .5, .5 })
step("left moves the same border back", a, "left", 5, { .5, .5, .5 })
step("a nested pane moves its nearest border", d, "left", 10, { .5, .5, .4 })
step("up skips the side-by-side split", d, "up", 10, { .5, .4, .4 })
step("down from the pane above", b, "down", 10, { .5, .5, .4 })
step("b's nearest side border is the outer one", b, "right", 10, { .6, .5, .4 })
step("no border that way: nothing", a, "up", 10, { .6, .5, .4 })
step("stops a tenth from the end", a, "right", 80, { .9, .5, .4 })
step("at the limit: nothing", a, "right", 5, { .9, .5, .4 })

print(fails == 0 and "PASS" or ("FAILED " .. fails))
