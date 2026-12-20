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
  s.cursor, s.landed = r.cursor, r.block_id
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
  if M.client_has(ctx, own) then
    rex.client.queue(own)
  elseif dir == "back" then
    M.back(ctx)
  else
    M.forward(ctx)
  end
end

return M
