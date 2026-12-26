-- e2e for H.send_key, run by test-rex-send-key.sh inside a throwaway session,
-- with rex-init.lua's helpers in H (rex-do-with-init.sh). Prints the pane.
local S, sid = rex.session, rex.args.sid
local T = "com.superlogical.terminal"
local made = S.new_window{ session_id = sid, layout = rex.layout.block{ flavor = T .. ".shell",
  options = { command = { "/bin/sh", "-c", "stty raw -echo; printf ready; exec cat -v" }, shell = "none" } } }
local ctx = { session_id = sid, block_id = made.block_ids[1] }
rex.exec({ "/bin/sleep", "1" })
for _, key in ipairs{ "alt+left", "alt+right", "home", "end", "ctrl+w", "alt+.", "alt+l", "alt+f10", "alt+shift+f10" } do
  H.send_key(ctx, key)
  rex.block.call(T, "write", { block_id = ctx.block_id, data = "|" })
end
rex.exec({ "/bin/sleep", "0.5" })
print("block " .. ctx.block_id)
