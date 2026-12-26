-- e2e for H.split, run by test-rex-split-cwd.sh inside a throwaway session,
-- with rex-init.lua's helpers in H (rex-do-with-init.sh). The source pane's
-- process sits in / while it reports another directory (OSC 7) from another
-- host name, like a shell under `login` seen from another Mac.
local S, sid = rex.session, rex.args.sid
local T = "com.superlogical.terminal"
local fails = 0
local function check(what, got, want)
  local ok = got == want
  print((ok and "ok   " or "FAIL ") .. what .. (ok and "" or (": got " .. tostring(got) .. ", want " .. tostring(want))))
  if not ok then fails = fails + 1 end
end
local function pause() rex.exec({ "/bin/sleep", "0.2" }) end
local function pwd(id) return (rex.block.call(T, "pwd", { block_id = id }) or {}).pwd or "" end

local script = [[printf '\033]7;file://elsewhere/private/tmp/%s\007'; exec sleep 600]]
rex.exec({ "/bin/mkdir", "-p", "/private/tmp/rex split-cwd" })
local made = S.new_window{ session_id = sid, layout = rex.layout.block{ flavor = T .. ".shell",
  options = { command = { "/bin/sh", "-c", script:format("rex%%20split-cwd") }, cwd = "/", shell = "none" } } }
local src = made.block_ids[1]
for _ = 1, 25 do if pwd(src) ~= "" then break end pause() end

local function root()
  for _, w in ipairs(S.view{ session_id = sid }.windows) do
    if w.window_id == made.window_id then return w.layers[1].layout.split, w.focused_block_id end
  end
end
local function cwd(id)
  for _ = 1, 25 do -- the new pane's shell reports itself once it is up
    local p = pwd(id):gsub("^file://[^/]*", ""):gsub("%%20", " ")
    if p ~= "" then return (p:gsub("^/tmp/", "/private/tmp/")) end
    local r = rex.block.call(T, "process", { block_id = id }) or {}
    local c = (r.foreground or {}).cwd or (r.child or {}).cwd
    if c then return c end
    pause()
  end
end

for _, t in ipairs{ { "right", "horizontal", "after" }, { "left", "horizontal", "before" },
                    { "down", "vertical", "after" }, { "up", "vertical", "before" } } do
  H.split({ session_id = sid, block_id = src }, t[1])
  local s, focused = root()
  local new = s and s[t[3]].block_id
  check(t[1] .. " splits that way", s and s.direction, t[2])
  check(t[1] .. " focuses the new pane", focused, new)
  check(t[1] .. " starts where the source is", new and cwd(new), "/private/tmp/rex split-cwd")
  if new then rex.call("block.close", { session_id = sid, block_id = new }) end
end
H.split({ session_id = sid, block_id = src }, "auto")
check("auto splits", root() ~= nil, true)
rex.exec({ "/bin/rmdir", "/private/tmp/rex split-cwd" })
print(fails == 0 and "PASS" or ("FAILED " .. fails))
