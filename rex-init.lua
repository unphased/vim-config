-- Rex config. Migrated from Ghostty (~/.vim/ghostty.conf, ghostty.mac.conf) and
-- herdr (~/.vim/herdr.toml). Ghostty used to sit outside herdr and turn cmd keys
-- into alt keys that herdr then acted on; each binding below goes straight to the
-- action at the end of that chain.

------------------------------------------------------------------------------
-- Ghostty: shared keybinds (ghostty.conf)
------------------------------------------------------------------------------
rex.bind("shift+insert", "pane.paste")                              -- :10
rex.bind("ctrl+backspace", "pane.send_key", { key = "ctrl+w" })     -- :19 text:\x17
-- :13-16 ctrl+= / ctrl++ / ctrl+0 unbind: Rex binds none of them, so they already
-- reach the terminal. ctrl+- is herdr's split below.

-- :22-25 goto_split, and herdr's pane-navigator ctrl+h/j/k/l
rex.bind("ctrl+h", "pane.focus", { direction = "left" })
rex.bind("ctrl+j", "pane_focus_down_or_tab")
-- ctrl+k / ctrl+j past the top / bottom pane go on to the previous / next tab.
local edge_nav = dofile(os.getenv("HOME") .. "/.vim/rex-edge-nav.lua")
for dir, tab in pairs{ up = "Previous", down = "Next" } do
  rex.action{
    name = "pane_focus_" .. dir .. "_or_tab",
    title = "Focus Pane " .. (dir == "up" and "Above" or "Below") .. " or " .. tab .. " Tab",
    category = "Pane",
    keywords = "navigate tab " .. dir,
    run = function(ctx) return edge_nav.run(ctx, dir) end,
  }
end
rex.bind("ctrl+k", "pane_focus_up_or_tab")
-- pane_focus_left / right find the neighbour themselves (Rex's pane.focus misses
-- panes whose shared edge differs by a rounding error), but ctrl+h / ctrl+l stay
-- on the built-in pane.focus: rootshell (iPad) performs only built-in actions
-- from the keymap, so a Lua action there makes the key do nothing.
for _, dir in ipairs{ "left", "right" } do
  rex.action{
    name = "pane_focus_" .. dir,
    title = "Focus Pane " .. (dir == "left" and "Left" or "Right"),
    category = "Pane",
    keywords = "navigate " .. dir,
    run = function(ctx) return edge_nav.run(ctx, dir) end,
  }
end
rex.bind("ctrl+l", "pane.focus", { direction = "right" })

-- ctrl+shift+h/j/k/l yank the pane the way ctrl+h/j/k/l move focus: swap with
-- the neighbour; past the top/bottom pane into the previous/next tab, or a new
-- tab at that end of the list (rex-pane-yank.lua).
local pane_yank = dofile(os.getenv("HOME") .. "/.vim/rex-pane-yank.lua")
for key, dir in pairs{ h = "left", j = "down", k = "up", l = "right" } do
  rex.action{
    name = "pane_yank_" .. dir,
    title = "Yank Pane " .. dir:sub(1, 1):upper() .. dir:sub(2),
    description = "Swap the pane with its neighbour; up/down past the edge, into the next tab or a new one.",
    category = "Pane",
    keywords = "move swap pane tab " .. dir,
    run = function(ctx) pane_yank.yank(ctx.session_id, ctx.block_id, dir); return true end,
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
rex.bind("cmd+.", "pane.send_key", { key = "alt+." })

-- cmd+f10 / shift+cmd+f10 send alt+F10 / alt+shift+F10 (tmux next/prev window)
rex.bind("cmd+f10", "pane.send_key", { key = "alt+f10" })
rex.bind("shift+cmd+f10", "pane.send_key", { key = "alt+shift+f10" })

-- cmd+shift+[ / ] sent alt+{ / alt+}, which herdr used for previous/next tab
rex.bind("shift+cmd+[", "client.tab.previous")
rex.bind("shift+cmd+]", "client.tab.next")

-- Real alt+arrows, not esc+b/f
rex.bind("alt+left", "pane.send_key", { key = "alt+left" })
rex.bind("alt+right", "pane.send_key", { key = "alt+right" })

-- cmd+left/right as Home/End
rex.bind("cmd+left", "pane.send_key", { key = "home" })
rex.bind("cmd+right", "pane.send_key", { key = "end" })

-- Font size on alt
rex.bind("alt+=", "client.font.increase")
rex.bind("alt+shift+=", "client.font.increase")
rex.bind("alt+-", "client.font.decrease")
rex.bind("alt+0", "client.font.reset")

-- Match Cmd and Alt resize steps: 2% of the split, not Rex's default 5%.
local resize_step = 2
rex.bind("cmd+h", "pane.resize", { direction = "left", amount = resize_step })
rex.bind("cmd+j", "pane.resize", { direction = "down", amount = resize_step })
rex.bind("cmd+k", "pane.resize", { direction = "up", amount = resize_step })   -- replaces session picker
rex.bind("cmd+l", "pane.resize", { direction = "right", amount = resize_step })
-- cmd+m is the native full zoom; cmd+shift+m pops out instead: the pane floats
-- over 90% of the window with the other panes visible around it; again puts it
-- back exactly (rex-popout.lua).
local popout = dofile(os.getenv("HOME") .. "/.vim/rex-popout.lua")
rex.action{
  name = "pane_popout",
  title = "Pop Out Pane",
  description = "Float the pane over most of the window, or put it back.",
  category = "Pane",
  keywords = "zoom maximize float",
  run = function(ctx) return popout.toggle(ctx.session_id, ctx.block_id) end,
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
    return rex.exec.start({ os.getenv("HOME") .. "/util/rex-pane-shot", ctx.block_id }, { detach = true }) ~= nil
  end,
}
rex.bind("cmd+shift+s", "pane_screenshot")

-- shift+alt+l passes alt+l through to the program (alt+l itself resizes)
rex.bind("alt+shift+l", "pane.send_key", { key = "alt+l" })

-- Create splits
rex.bind("ctrl+alt+shift+h", "pane.split", { direction = "left" })
rex.bind("ctrl+alt+shift+j", "pane.split", { direction = "down" })
rex.bind("ctrl+alt+shift+k", "pane.split", { direction = "up" })
rex.bind("ctrl+alt+shift+l", "pane.split", { direction = "right" })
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

rex.bind("ctrl+-", "pane.split", { direction = "down" })

-- Alt+h/j/k/l uses the same resize step as Cmd+h/j/k/l.
rex.bind("alt+h", "pane.resize", { direction = "left", amount = resize_step })
rex.bind("alt+j", "pane.resize", { direction = "down", amount = resize_step })
rex.bind("alt+k", "pane.resize", { direction = "up", amount = resize_step })
rex.bind("alt+l", "pane.resize", { direction = "right", amount = resize_step })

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
-- server's own focus history instead (rex-nav-history.lua).
local nav_history = dofile(os.getenv("HOME") .. "/.vim/rex-nav-history.lua")
for key, dir in pairs{ ["ctrl+tab"] = "back", ["ctrl+shift+tab"] = "forward" } do
  rex.action{ name = "nav_" .. dir .. "_any", title = "Navigate " .. (dir == "back" and "Back" or "Forward") .. " (Any Client)",
    description = "The app's own Navigate " .. dir .. " where it has one, else the server's focus history.",
    category = "Pane", keywords = "navigate history recent " .. dir,
    run = function(ctx) nav_history.go(ctx, dir); return true end }
  rex.bind(key, "nav_" .. dir .. "_any")
end
rex.action{ name = "nav_back", title = "Back to Previous Pane (Server History)",
  description = "Focus the pane you were in before, in any tab or session. Repeat to keep going back.",
  category = "Pane", keywords = "navigate back history recent",
  args = { session_id = "string?" },
  run = function(ctx, args) nav_history.back(ctx, args.session_id); return true end }
rex.action{ name = "nav_forward", title = "Forward Again (Server History)",
  description = "Return to the pane the last Back to Previous Pane left.",
  category = "Pane", keywords = "navigate forward history recent",
  run = function(ctx) nav_history.forward(ctx); return true end }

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

-- AGENT:KIND:VALUE for agent-history, from the record Rex would resume.
local function session_selector(block_id)
  local res = term_call(block_id, "program_resume_records")
  for _, r in ipairs(res and res.records or {}) do
    if r.chosen and r.command then
      local c = r.command
      for i = 1, #c - 1 do
        if r.program == "claude" and c[i] == "--resume" then return "claude:id:" .. c[i + 1] end
        if r.program == "codex" and c[i] == "resume" then return "codex:id:" .. c[i + 1] end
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
    local cwd = path_from_pwd((term_call(id, "pwd") or {}).pwd)
    if not cwd then
      local p = term_call(id, "process") or {}
      cwd = (p.foreground or {}).cwd or (p.child or {}).cwd
    end
    -- Split along the pane's longer side, measured in pixels.
    local s = term_call(id, "size") or {}
    local wide = (s.columns or 0) * (s.cell_width_px or 1) >= (s.rows or 0) * (s.cell_height_px or 2)
    local cmd = { os.getenv("HOME") .. "/util/agent-history" }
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
