-- Rex config. Migrated from Ghostty (~/.vim/ghostty.conf, ghostty.mac.conf) and
-- herdr (~/.vim/herdr.toml). Ghostty used to sit outside herdr and turn cmd keys
-- into alt keys that herdr then acted on; each binding below goes straight to the
-- action at the end of that chain.

-- One file for both servers: rootplex's Lua has no os and can't load other
-- files. Checks look for the feature, not the server. H holds the helpers, which
-- are at the end of this file; actions only use them once it has loaded.
local H = {}

-- Bind `chord` to send `key` to the program. The later binding is tried first:
-- the app's own pane.send_key, else (rootshell, which skips an action it lacks
-- and would send its own bytes, such as ctrl+e for cmd+right) the server's.
-- A held key doesn't repeat there, so not for cursor movement.
rex.action{
  name = "pane_send_key",
  title = "Send Key (Server)",
  category = "Pane",
  args = { key = "string" },
  run = function(ctx, args) H.send_key(ctx, args.key); return true end,
}
local function bind_key(chord, key)
  rex.bind(chord, "pane_send_key", { key = key })
  rex.bind(chord, "pane.send_key", { key = key })
end

------------------------------------------------------------------------------
-- Ghostty: shared keybinds (ghostty.conf)
------------------------------------------------------------------------------
rex.bind("shift+insert", "pane.paste")                              -- :10
bind_key("ctrl+backspace", "ctrl+w")     -- :19 text:\x17
-- :13-16 ctrl++ / ctrl+0 unbind: Rex binds neither, so they already reach the
-- terminal. ctrl+- and ctrl+= split below.

-- :22-25 goto_split, and herdr's pane-navigator ctrl+h/j/k/l
rex.bind("ctrl+h", "pane_focus_left")
rex.bind("ctrl+j", "pane_focus_down_or_tab")
-- ctrl+k / ctrl+j past the top / bottom pane go on to the previous / next tab.
for dir, tab in pairs{ up = "Previous", down = "Next" } do
  rex.action{
    name = "pane_focus_" .. dir .. "_or_tab",
    title = "Focus Pane " .. (dir == "up" and "Above" or "Below") .. " or " .. tab .. " Tab",
    category = "Pane",
    keywords = "navigate tab " .. dir,
    run = function(ctx) return H.edge_nav.run(ctx, dir) end,
  }
end
rex.bind("ctrl+k", "pane_focus_up_or_tab")
-- pane_focus_left / right find the neighbour themselves in Rex's app, whose own
-- pane.focus misses a pane whose shared edge is off by a rounding error and then
-- wraps to the far side. In rootshell they queue the app's pane.focus, since it
-- doesn't follow the server's focus yet (kitknox/rootshell#895).
for _, dir in ipairs{ "left", "right" } do
  rex.action{
    name = "pane_focus_" .. dir,
    title = "Focus Pane " .. (dir == "left" and "Left" or "Right"),
    category = "Pane",
    keywords = "navigate " .. dir,
    run = function(ctx) return H.edge_nav.run(ctx, dir) end,
  }
end
rex.bind("ctrl+l", "pane_focus_right")

-- ctrl+shift+h/j/k/l yank the pane the way ctrl+h/j/k/l move focus: swap with
-- the neighbour; past the top/bottom pane into the previous/next tab, or a new
-- tab at that end of the list (H.pane_yank).
for key, dir in pairs{ h = "left", j = "down", k = "up", l = "right" } do
  rex.action{
    name = "pane_yank_" .. dir,
    title = "Yank Pane " .. dir:sub(1, 1):upper() .. dir:sub(2),
    description = "Swap the pane with its neighbour; up/down past the edge, into the next tab or a new one.",
    category = "Pane",
    keywords = "move swap pane tab " .. dir,
    run = function(ctx) H.pane_yank.yank(ctx.session_id, ctx.block_id, dir); return true end,
  }
  rex.bind("ctrl+shift+" .. key, "pane_yank_" .. dir)
end

-- :32-33
rex.bind("ctrl+pageup", "client.tab.previous")
rex.bind("ctrl+pagedown", "client.tab.next")

------------------------------------------------------------------------------
-- Ghostty: macOS keybinds (ghostty.mac.conf)
------------------------------------------------------------------------------
-- cmd+. sends alt+. (shell last-argument); replaces Rex's Toggle Activity
bind_key("cmd+.", "alt+.")

-- cmd+f10 / shift+cmd+f10 send alt+F10 / alt+shift+F10 (tmux next/prev window)
bind_key("cmd+f10", "alt+f10")
bind_key("shift+cmd+f10", "alt+shift+f10")

-- cmd+shift+[ / ] sent alt+{ / alt+}, which herdr used for previous/next tab
rex.bind("shift+cmd+[", "client.tab.previous")
rex.bind("shift+cmd+]", "client.tab.next")

-- Real alt+arrows, not esc+b/f. Not bind_key: rootshell must keep these keys,
-- for its own repeat. It sends esc+b/f, which zshrc binds in insert mode.
rex.bind("alt+left", "pane.send_key", { key = "alt+left" })
rex.bind("alt+right", "pane.send_key", { key = "alt+right" })

-- cmd+left/right as Home/End
bind_key("cmd+left", "home")
bind_key("cmd+right", "end")

-- Font size on alt
rex.bind("alt+=", "client.font.increase")
rex.bind("alt+shift+=", "client.font.increase")
rex.bind("alt+-", "client.font.decrease")
rex.bind("alt+0", "client.font.reset")

-- Cmd and Alt+h/j/k/l resize (cmd+k replaces the session picker). Each key has
-- two bindings; the later one is tried first. The app's own pane.resize moves 2%
-- of the split, not Rex's default 5%. An app without it (rootshell)
-- falls through to pane_resize, which runs on the server;
-- a held key doesn't repeat there, so it moves 5%.
rex.action{
  name = "pane_resize",
  title = "Resize Pane (Server)",
  description = "Move the pane's nearest border in a direction by a percentage of its split.",
  category = "Pane",
  keywords = "resize border divider",
  args = { direction = "string?", amount = "number?" },
  run = function(ctx, args)
    H.pane_resize(ctx.session_id, ctx.block_id, args.direction or "right", args.amount or 5)
    return true
  end,
}
for key, dir in pairs{ h = "left", j = "down", k = "up", l = "right" } do
  for _, mod in ipairs{ "cmd+", "alt+" } do
    rex.bind(mod .. key, "pane_resize", { direction = dir, amount = 5 })
    rex.bind(mod .. key, "pane.resize", { direction = dir, amount = 2 })
  end
end
-- Modifier + wheel over any pane, focused or not: ctrl grows / shrinks it,
-- ctrl+shift its height only, ctrl+alt its width only, cmd its text. Needs
-- rootplex and rootshell with wheel bindings; Rex 1.0.1 rejects the key names,
-- and an unknown key is a config error even inside pcall.
rex.action{
  name = "pane_grow",
  title = "Grow Pane",
  description = "Grow the pane by a percentage of its splits, or shrink it when negative.",
  category = "Pane",
  keywords = "resize shrink bigger smaller wheel",
  args = { amount = "number?", axis = "string?" }, -- axis: horizontal, vertical, or both
  run = function(ctx, args)
    H.pane_grow(ctx.session_id, ctx.block_id, args.amount or 2, args.axis)
    return true
  end,
}
if rootplex then
  for key, sign in pairs{ wheelup = 1, wheeldown = -1 } do
    rex.bind("ctrl+" .. key, "pane_grow", { amount = 2 * sign })
    rex.bind("ctrl+shift+" .. key, "pane_grow", { amount = 2 * sign, axis = "vertical" })
    rex.bind("ctrl+alt+" .. key, "pane_grow", { amount = 2 * sign, axis = "horizontal" })
    rex.bind("cmd+" .. key, "client.font." .. (sign > 0 and "increase" or "decrease"))
  end
end

-- ~/util/claude starts Claude with --append-system-prompt-file; without this
-- rule rootplex won't resume a session that has it. The file argument is kept.
if rootplex then
  rootplex.set("resume.trust.claude.flags.--append-system-prompt-file", { "keep", values = 1 })
  rootplex.set("resume.trust.agy.detect", true) -- agy does not report its session
end

-- cmd+m is the native full zoom; cmd+shift+m pops out instead: the pane floats
-- over 90% of the window with the other panes visible around it; again puts it
-- back exactly (H.popout).
rex.action{
  name = "pane_popout",
  title = "Pop Out Pane",
  description = "Float the pane over most of the window, or put it back.",
  category = "Pane",
  keywords = "zoom maximize float",
  run = function(ctx) return H.popout.toggle(ctx.session_id, ctx.block_id) end,
}
rex.bind("cmd+m", "pane.zoom")
rex.bind("cmd+shift+m", "pane_popout")

-- Screenshot the focused pane to the clipboard; each shot is kept and logged
-- (sha256, pane, cwd, screen text) in ~/.local/state/rex-shots/shots.jsonl.
rex.action{
  name = "pane_screenshot",
  title = "Screenshot Pane to Clipboard",
  category = "Pane",
  keywords = "capture image png copy",
  run = function(ctx)
    return H.spawn{ H.home() .. "/util/rex-pane-shot", ctx.block_id }
  end,
}
rex.bind("cmd+shift+s", "pane_screenshot")

-- shift+alt+l passes alt+l through to the program (alt+l itself resizes)
bind_key("alt+shift+l", "alt+l")

-- Create splits. In rootshell the server splits, to keep the directory (H.split).
rex.action{
  name = "pane_split",
  title = "Split Pane Here",
  description = "Split the pane right, left, down, up or along its longer side (auto), in the same directory.",
  category = "Pane",
  keywords = "split cwd directory",
  args = { direction = "string?" },
  run = function(ctx, args) return H.split(ctx, args.direction or "auto") end,
}
rex.bind("ctrl+alt+shift+h", "pane_split", { direction = "left" })
rex.bind("ctrl+alt+shift+j", "pane_split", { direction = "down" })
rex.bind("ctrl+alt+shift+k", "pane_split", { direction = "up" })
rex.bind("ctrl+alt+shift+l", "pane_split", { direction = "right" })
-- Rex for Mac ships cmd+enter itself; bound here so rootshell gets it too.
rex.bind("cmd+enter", "pane_split", { direction = "auto" })
rex.bind("ctrl+alt+enter", "pane.zoom")  -- plain full zoom

-- global:cmd+shift+b toggle_quick_terminal
rex.bind("shift+cmd+b", "client.quick_terminal.toggle")

------------------------------------------------------------------------------
-- herdr (herdr.toml) carry-overs. Its ctrl+s prefix chords were dropped
-- 2026-12-13: ctrl+s goes to programs again (e.g. Claude Code's stash).
------------------------------------------------------------------------------

rex.bind("alt+m", "pane.zoom")
rex.bind("alt+shift+m", "pane_popout")
-- ctrl+m zoom (herdr, for iPad keyboards) dropped: cmd+m covers it on the Mac.

rex.bind("ctrl+-", "pane_split", { direction = "down" })
rex.bind("ctrl+=", "pane_split", { direction = "right" })  -- not ctrl+\: that is SIGQUIT

-- pane-navigator previous/next tab
rex.bind("alt+shift+[", "client.tab.previous")
rex.bind("alt+shift+]", "client.tab.next")

-- move-pane-new-tab and copy-pane-id plugins: no keys since the ctrl+s
-- prefix went; Move Pane to New Tab and Copy Pane ID are in the palette.

------------------------------------------------------------------------------
-- Decisions (2026-12-10)
------------------------------------------------------------------------------
-- cmd+k resizes up (above), so the session picker moves to shift+cmd+k.
rex.bind("shift+cmd+k", "session.switch")
-- Go to Anything. In Rex 1.0.0 it only works with Developer Mode and the
-- experimental New Quick Switcher on (Settings > Developer).
rex.bind("cmd+p", "pane.go_to")
-- herdr's ctrl+tab toggled to the last workspace/tab dwelt on. Navigate Back
-- goes to the previously focused pane in any tab or session; repeating goes
-- further back; ctrl+shift+tab (or alt+cmd+]) goes forward again.
-- rootshell and Rex for iOS have no navigate.back, so on those the keys use the
-- server's own focus history instead (H.nav_history).
-- cmd+[ / cmd+] are the macOS convention for the same thing. In a rootshell
-- browser pane they still turn pages: the server's keys only act in terminals.
for dir, keys in pairs{ back = { "ctrl+tab", "cmd+[" }, forward = { "ctrl+shift+tab", "cmd+]" } } do
  rex.action{ name = "nav_" .. dir .. "_any", title = "Navigate " .. (dir == "back" and "Back" or "Forward") .. " (Any Client)",
    description = "The app's own Navigate " .. dir .. " where it has one, else the server's focus history.",
    category = "Pane", keywords = "navigate history recent " .. dir,
    run = function(ctx) H.nav_history.go(ctx, dir); return true end }
  for _, key in ipairs(keys) do rex.bind(key, "nav_" .. dir .. "_any") end
end
rex.action{ name = "nav_back", title = "Back to Previous Pane (Server History)",
  description = "Focus the pane you were in before, in any tab or session. Repeat to keep going back.",
  category = "Pane", keywords = "navigate back history recent",
  args = { session_id = "string?" },
  run = function(ctx, args) H.nav_history.back(ctx, args.session_id); return true end }
rex.action{ name = "nav_forward", title = "Forward Again (Server History)",
  description = "Return to the pane the last Back to Previous Pane left.",
  category = "Pane", keywords = "navigate forward history recent",
  run = function(ctx) H.nav_history.forward(ctx); return true end }

------------------------------------------------------------------------------
-- herdr local.agent-history "open": agent history beside the focused pane
------------------------------------------------------------------------------
local TERMINAL = "com.superlogical.terminal"

-- rex.block(...) handles are not callable in Rex 1.0.1; use rex.block.call.
local function term_call(block_id, method, args)
  local a = args or {}
  a.block_id = block_id
  return rex.block.call(TERMINAL, method, a)
end

-- OSC 7 reports file://host/path with percent-encoding.
local function path_from_pwd(url)
  if type(url) ~= "string" or url == "" then return nil end
  local path = url:match("^file://[^/]*(/.*)$") or url
  return (path:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end))
end

--- Press `key` ("alt+left") in the pane; the server encodes it for the program.
function H.send_key(ctx, key)
  local mods, name = key:match("^(.*)%+([^+]+)$")
  name = name or key
  local char = #name == 1 and name or nil
  if mods == "alt" and char then -- rootplex's encoder drops this alt
    return term_call(ctx.block_id, "write", { data = "\27" .. char })
  end
  local physical = ({ left = "arrow_left", right = "arrow_right" })[name]
    or (char and char:match("%a") and "key_" .. char) or name
  local event = { action = "press", key = physical, mods = mods, unshifted_codepoint = char and char:byte() }
  assert(rex.call("block.event", { session_id = ctx.session_id, block_id = ctx.block_id,
    event = { type = "key", payload = event } }))
end

--- Where the pane is working: what its shell reported, else its process's.
function H.cwd(id)
  local cwd = path_from_pwd((term_call(id, "pwd") or {}).pwd)
  if cwd then return cwd end
  local p = term_call(id, "process") or {}
  return (p.foreground or {}).cwd or (p.child or {}).cwd
end

--- Whether the pane is wider than tall, measured in pixels.
function H.wide(id)
  local s = term_call(id, "size") or {}
  return (s.columns or 0) * (s.cell_width_px or 1) >= (s.rows or 0) * (s.cell_height_px or 2)
end

--- Split the pane in its own directory. rootshell 1.0.22 loses the directory:
--- it asks for the process's, which macOS hides for `login`, and its terminal
--- ignores a shell's report (OSC 7) that names another Mac. The server has it.
function H.split(ctx, direction)
  local id = ctx.block_id
  local cwd = id and H.cwd(id)
  local app = ctx.client_id and ((rex.call("client.inspect", { client_id = ctx.client_id }) or {}).client or {}).info
  if not cwd or (app and app.name == "Rex") then
    return rex.client.queue("pane.split", { direction = direction })
  end
  if direction == "auto" then direction = H.wide(id) and "right" or "down" end
  return rex.session.new_split{
    session_id = ctx.session_id,
    anchor_id = id,
    direction = (direction == "right" or direction == "left") and "horizontal" or "vertical",
    side = (direction == "right" or direction == "down") and "after" or "before",
    focus = true,
    layout = rex.layout.block{ flavor = TERMINAL .. ".shell", options = { cwd = cwd } },
  }
end

-- AGENT:KIND:VALUE for agent-history, from the record Rex would resume.
local function session_selector(block_id)
  local res = term_call(block_id, "program_resume_records")
  for _, r in ipairs(res and res.records or {}) do
    if r.chosen and r.command then
      local c = r.command
      for i = 1, #c - 1 do
        local v = c[i + 1]
        if type(v) == "string" and v ~= "" then
          if r.program == "claude" and c[i] == "--resume" then return "claude:id:" .. v end
          if r.program == "codex" and c[i] == "resume" then return "codex:id:" .. v end
          if r.program == "opencode" and c[i] == "--session" then return "opencode:id:" .. v end
          if r.program == "agy" and c[i] == "--conversation" then return "agy:id:" .. v end
          if r.program == "pi" and c[i] == "--session" then
            if v:sub(1, 1) == "/" then return "pi:path:" .. v end
            if not v:find("/", 1, true) and not v:match("%.jsonl$") then return "pi:id:" .. v end
          end
        end
      end
    end
  end
  return nil
end

rex.action{
  name = "agent_history_beside",
  title = "Open Agent History Beside",
  category = "Agents",
  keywords = "agent history aghist sessions claude codex pi herdr",
  run = function(ctx)
    local id = ctx.block_id
    local cwd, wide = H.cwd(id), H.wide(id)
    local cmd = { H.home() .. "/util/agent-history" }
    local selector = session_selector(id)
    if selector then
      table.insert(cmd, "--select-session"); table.insert(cmd, selector)
      table.insert(cmd, "--only-session")
    end
    return rex.session.new_split{
      anchor_id = id,
      direction = wide and "horizontal" or "vertical",
      side = "after",
      focus = true,
      layout = rex.layout.block{
        flavor = TERMINAL .. ".shell",
        options = { command = cmd, cwd = cwd },
      },
    }
  end,
}
rex.bind("ctrl+shift+a", "agent_history_beside")

------------------------------------------------------------------------------
-- Helpers: what Rex and rootplex do differently
------------------------------------------------------------------------------
function H.home()
  if os and os.getenv then return os.getenv("HOME") end
  return assert(rex.exec({ "/bin/sh", "-c", 'printf %s "$HOME"' })).stdout
end

--- Start a program without waiting for it; true if it started.
function H.spawn(argv)
  if type(rex.exec) == "table" then return rex.exec.start(argv, { detach = true }) ~= nil end
  local cmd = { "/bin/sh", "-c", '"$@" </dev/null >/dev/null 2>&1 &', "sh" }
  for _, a in ipairs(argv) do cmd[#cmd + 1] = a end
  return rex.exec(cmd) ~= nil
end

------------------------------------------------------------------------------
-- H.edge_nav: ctrl+h/j/k/l
------------------------------------------------------------------------------
H.edge_nav = (function()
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
end)()

------------------------------------------------------------------------------
-- H.pane_resize: cmd/alt+h/j/k/l in apps without pane.resize
-- H.pane_grow: modifier + wheel
------------------------------------------------------------------------------
do
local function first_leaf(n) return n.block_id or first_leaf(n.split.before) end

--- The innermost split along `axis` that holds `block_id`, and whether the
--- block is on its before (left / top) side. nil without one.
local function find_border(sid, block_id, axis)
  local border, before
  local function find(n) -- whether block_id is under n
    if n.block_id then return n.block_id == block_id end
    local s = n.split
    local in_before = find(s.before)
    if not (in_before or find(s.after)) then return false end
    if not border and s.direction == axis then border, before = s, in_before end
    return true
  end
  for _, w in ipairs(rex.session.view{ session_id = sid }.windows or {}) do
    for _, layer in ipairs(w.layers or {}) do
      if layer.layout and find(layer.layout) then return border, before end
    end
  end
end

--- Move `border` by `step`, a fraction, no closer than a tenth to either end.
local function move_border(sid, border, step)
  local ratio = math.max(.1, math.min(.9, border.ratio + step))
  if (ratio - border.ratio) * step <= 0 then return end -- already at the limit
  local ok, err = rex.session.resize_pane{ session_id = sid, direction = border.direction, ratio = ratio,
    before_block_id = first_leaf(border.before), after_block_id = first_leaf(border.after) }
  if not ok then error("resize: " .. tostring(err)) end
end

--- Move the border nearest `block_id` toward `dir` by `amount` percent of its
--- split. Does nothing without one.
function H.pane_resize(sid, block_id, dir, amount)
  local border = find_border(sid, block_id, (dir == "left" or dir == "right") and "horizontal" or "vertical")
  if border then move_border(sid, border, ((dir == "left" or dir == "up") and -amount or amount) / 100) end
end

--- Grow `block_id` by `amount` percent of its split along `axis`, or both ways.
function H.pane_grow(sid, block_id, amount, axis)
  for _, a in ipairs(axis and { axis } or { "horizontal", "vertical" }) do
    local border, before = find_border(sid, block_id, a)
    if border then move_border(sid, border, (before and amount or -amount) / 100) end
  end
end
end

------------------------------------------------------------------------------
-- H.pane_yank: ctrl+shift+h/j/k/l
------------------------------------------------------------------------------
H.pane_yank = (function()
-- Yank the focused pane up/down (and left/right) through its tab, and across
-- tabs at the edges, so panes can be moved nearly anywhere with four keys.
--
--   inside a tab       swap with the neighbour on that side (layout kept)
--   top/bottom edge    join the previous/next tab, entering at its bottom/top
--   no tab there       break out into a new first/last tab
--   alone, only tab    nothing
--
-- left/right only swap; at a side edge nothing happens. The vertical tab list
-- reads top to bottom, as in H.edge_nav. A pane in a floating layer (a
-- popped-out pane) stays put. All of it runs on the server, so it works from
-- any client that sends the pane it was typed in.

local M = {}
local EPS = 1e-6

local function leaves(node, out)
  out = out or {}
  if not node then return out end
  if node.block_id then out[#out + 1] = { id = node.block_id, r = node.rect } end
  if node.split then leaves(node.split.before, out); leaves(node.split.after, out) end
  return out
end

local function tiled(w)
  for _, l in ipairs(w.layers or {}) do
    if l.kind == "tiled" then return l end
  end
end

local function overlap(a0, a1, b0, b1) return math.min(a1, b1) - math.max(a0, b0) end

-- The pane sharing `me`'s edge on side `dir`, the one overlapping it most.
local function neighbour(ls, me, dir)
  local r, best, most = me.r, nil, EPS
  for _, o in ipairs(ls) do
    local q, touch, span = o.r, false, 0
    if dir == "up" or dir == "down" then
      touch = dir == "up" and math.abs(q[2] + q[4] - r[2]) < EPS or dir == "down" and math.abs(q[2] - (r[2] + r[4])) < EPS
      span = overlap(q[1], q[1] + q[3], r[1], r[1] + r[3])
    else
      touch = dir == "left" and math.abs(q[1] + q[3] - r[1]) < EPS or dir == "right" and math.abs(q[1] - (r[1] + r[3])) < EPS
      span = overlap(q[2], q[2] + q[4], r[2], r[2] + r[4])
    end
    if o.id ~= me.id and touch and span > most then best, most = o.id, span end
  end
  return best
end

-- The widest pane along a tab's top (side "top") or bottom edge, leftmost first.
local function edge_pane(w, side)
  local best
  for _, o in ipairs(leaves((tiled(w) or {}).layout)) do
    local q = o.r
    local on = side == "top" and q[2] < EPS or side == "bottom" and q[2] + q[4] > 1 - EPS
    if on and (not best or q[3] > best.r[3] + EPS or math.abs(q[3] - best.r[3]) < EPS and q[1] < best.r[1]) then best = o end
  end
  return best and best.id
end

--- What yanking block_id toward dir does, without doing it:
--- { op = "swap", other } | { op = "move", anchor, side } | { op = "new_tab", first } | { op = "none" }
function M.plan(view, block_id, dir)
  local wins = view.windows or {}
  for i, w in ipairs(wins) do
    local layer = tiled(w)
    local ls = leaves(layer and layer.layout)
    for _, me in ipairs(ls) do
      if me.id == block_id then
        local other = neighbour(ls, me, dir)
        if other then return { op = "swap", other = other } end
        if dir ~= "up" and dir ~= "down" then return { op = "none" } end
        local adj = wins[dir == "up" and i - 1 or i + 1]
        if adj and tiled(adj) then
          local anchor = edge_pane(adj, dir == "up" and "bottom" or "top")
          if anchor then return { op = "move", anchor = anchor, side = dir == "up" and "after" or "before" } end
        end
        if #ls > 1 then return { op = "new_tab", first = dir == "up" and wins[1].window_id or nil } end
        return { op = "none" }
      end
    end
  end
  return { op = "none" } -- floating, or not found
end

local function ok(res, err, what)
  if res == nil then error(what .. ": " .. tostring(err)) end
  return res
end

--- Yank block_id toward dir ("up", "down", "left", "right"); returns the op done.
function M.yank(sid, block_id, dir)
  local S = rex.session
  local p = M.plan(ok(S.view{ session_id = sid }, nil, "view"), block_id, dir)
  if p.op == "swap" then
    ok(S.swap_blocks{ session_id = sid, block_id = block_id, other_block_id = p.other }, nil, "swap")
  elseif p.op == "move" then
    ok(S.move_block{ session_id = sid, block_id = block_id, anchor_block_id = p.anchor,
      direction = "vertical", side = p.side }, nil, "move")
  elseif p.op == "new_tab" then
    -- A window needs a block to exist: open one with a placeholder, move the
    -- pane in beside it, close the placeholder, then put the tab at its end.
    local made = ok(S.new_window{ session_id = sid, focus = false, layout = rex.layout.block{
      flavor = "com.superlogical.terminal.shell",
      options = { command = { "/bin/sh", "-c", "exec sleep 60" }, shell = "none" } } }, nil, "new_window")
    local hole = made.block_ids[1]
    ok(S.move_block{ session_id = sid, block_id = block_id, anchor_block_id = hole }, nil, "move")
    rex.call("block.close", { session_id = sid, block_id = hole })
    ok(S.move_window{ session_id = sid, window_id = made.window_id, before_window_id = p.first }, nil, "move_window")
  end
  if p.op ~= "none" then S.focus_block{ session_id = sid, block_id = block_id } end
  return p.op
end

return M
end)()

------------------------------------------------------------------------------
-- H.popout: cmd+shift+m
------------------------------------------------------------------------------
H.popout = (function()
-- Pop a pane out into a floating layer covering most of its window, so the
-- other panes stay visible around it; toggle again to put it back.
--
-- A placeholder block holds the pane's slot in the layout while it floats.
-- Moving in and out is a swap with that placeholder (session.swap_blocks),
-- which leaves every split, ratio and ID as it was, so the restore is exact.
-- The placeholder's label ends with the pane's block ID, so no state lives
-- in Lua and a config reload doesn't lose track of popped-out panes.
--
-- The placeholder runs `rex wait` on the pane: if the pane ends while popped
-- out, the placeholder exits too and its slot closes like any finished pane.

local M = {}

M.bounds = { 0.05, 0.05, 0.9, 0.9 }

local tag = "popped out "

local function short(block_id) return block_id:sub(-12) end

local function hole_cmd(block_id)
  return {
    "/bin/sh", "-c", [[
printf '\033[2J\033[H\033[?25l\033[2m  popped out\033[0m'
R="$REX_BIN_DIR/rex"
[ -x "$R" ] || exec sh -c 'while :; do sleep 86400; done'
while :; do
  "$R" wait "$1" >/dev/null 2>&1
  sleep 0.3
  "$R" block inspect "$1" >/dev/null 2>&1 || exit 0
done]], "popout-hole", block_id,
  }
end

local function where(view, block_id)
  for _, w in ipairs(view.windows or {}) do
    for _, l in ipairs(w.layers or {}) do
      for _, b in ipairs(l.blocks or {}) do
        if b.block_id == block_id then return w, l end
      end
    end
  end
end

local function find_hole(view, block_id)
  local want = tag .. short(block_id)
  for _, w in ipairs(view.windows or {}) do
    for _, l in ipairs(w.layers or {}) do
      for _, b in ipairs(l.blocks or {}) do
        if b.label == want then return b.block_id end
      end
    end
  end
end

local function check(res, err, what)
  if res == nil then error(what .. ": " .. tostring(err)) end
  return res
end

-- Returns "out" or "in". sid may be nil inside an action (filled in by Rex).
function M.toggle(sid, block_id)
  assert(block_id, "no pane")
  local S = rex.session
  local view = check(S.view{ session_id = sid }, nil, "view")
  local win, layer = where(view, block_id)
  if not win then error("pane not in a window") end
  local hole = find_hole(view, block_id)

  if hole then
    -- Back in: swap into the slot and close the layer, which now holds the
    -- placeholder. Swap and close go back to back so the placeholder barely
    -- gets a frame.
    check(S.swap_blocks{ session_id = sid, block_id = block_id, other_block_id = hole }, nil, "swap")
    if layer.kind ~= "tiled" then
      check(S.close_layer{ session_id = sid, layer_id = layer.layer_id }, nil, "close_layer")
    end
    S.focus_block{ session_id = sid, block_id = block_id }
    return "in"
  end

  if layer.kind ~= "tiled" then error("pane already floats") end
  -- Out: open the layer and swap the pane into it.
  local made = check(S.new_layer{
    session_id = sid,
    window_id = win.window_id,
    bounds = M.bounds,
    layout = rex.layout.block{
      flavor = "com.superlogical.terminal.shell",
      options = { command = hole_cmd(block_id), shell = "none" },
    },
  }, nil, "new_layer")
  local new_hole = made.block_ids[1]
  check(S.swap_blocks{ session_id = sid, block_id = block_id, other_block_id = new_hole }, nil, "swap")
  check(S.set_block_label{ session_id = sid, block_id = new_hole, label = tag .. short(block_id) }, nil, "label")
  S.focus_block{ session_id = sid, block_id = block_id }
  return "out"
end

return M
end)()

------------------------------------------------------------------------------
-- H.nav_history: ctrl+tab / ctrl+shift+tab
------------------------------------------------------------------------------
H.nav_history = (function()
-- Back / forward through recently focused panes, from any client (rootshell on
-- the phone has no client.navigate.back). The server keeps the history:
-- focus_history.reverse steps back through the focus changes the calling
-- principal made, most recent place first, and returns a cursor to go further.
--
-- Pressing back again from where the last back landed continues with that
-- cursor; each back remembers where it left, so forward returns there. Moving
-- anywhere else starts over.

local M = { state = {} }

-- A client's state is kept across presses by its client ID; each rex do run is
-- a new client, so scripts and the CLI share one.
local function state_of(ctx)
  local key = (ctx.origin == "key" or ctx.origin == "palette") and ctx.client_id or "script"
  M.state[key] = M.state[key] or { fwd = {} }
  return M.state[key]
end

local function still_there(s, ctx) return s.landed ~= nil and s.landed == ctx.block_id end

--- Focus the previous place. Returns the block it moved to, or nil.
--- `scope` (optional) limits it to one session's history.
function M.back(ctx, scope)
  local s = state_of(ctx)
  if not still_there(s, ctx) then s.cursor, s.fwd = nil, {} end
  local r = rex.call("focus_history.reverse", { cursor = s.cursor, session_id = scope })
  if not r or not r.reversed then return nil end
  table.insert(s.fwd, { session_id = ctx.session_id, block_id = ctx.block_id })
  s.cursor, s.landed, s.session = r.cursor, r.block_id, r.session_id
  return r.block_id
end

--- Return to where the last back left. Returns the block it moved to, or nil.
function M.forward(ctx)
  local s = state_of(ctx)
  if not still_there(s, ctx) or #s.fwd == 0 then return nil end
  local to = table.remove(s.fwd)
  local ok = rex.session.focus_block{ session_id = to.session_id, block_id = to.block_id }
  if not ok then return nil end
  -- Forward's own focus change is now the latest history, so back starts afresh.
  s.landed, s.cursor = to.block_id, nil
  return to.block_id
end

--- Whether the client that pressed the key offers `action` itself.
function M.client_has(ctx, action)
  local info = ctx.client_id and rex.call("client.inspect", { client_id = ctx.client_id })
  for _, a in ipairs(info and info.actions or {}) do
    if a.name == action then return true end
  end
  return false
end

--- Back or forward with the client's own history where it has one (Rex for
--- Mac), else the server's (rootshell, Rex for iOS).
function M.go(ctx, dir)
  local own = "client.navigate." .. dir
  if M.client_has(ctx, own) then return rex.client.queue(own) end
  local s = state_of(ctx)
  local to = dir == "forward" and s.fwd[#s.fwd]
  local block = M[dir](ctx)
  if not block then return end
  -- rootshell follows the server's focus only within the tab it shows
  -- (kitknox/rootshell#895), so tell it which tab that is.
  local sid = to and to.session_id or s.session
  for _, w in ipairs((rex.session.view{ session_id = sid } or {}).windows or {}) do
    for _, l in ipairs(w.layers or {}) do
      for _, b in ipairs(l.blocks or {}) do
        if b.block_id == block then
          return rex.client.queue("session.select", { session_id = sid, window_id = w.window_id })
        end
      end
    end
  end
end

return M
end)()

return H -- for the tests
