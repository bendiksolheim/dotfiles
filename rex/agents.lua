-- agents.lua: an "Agents…" popup in the command palette that lists the coding
-- agents running in every Rex session, on this machine and on every connected
-- host, with what each is doing. Pick one to jump to its pane.
--
-- Status comes from the Program Status Protocol (OSC 7501), which Claude Code
-- reports. Agents that don't report status are still listed, by process name,
-- with an unknown state.
--
-- From the CLI:  rex do agents list=true      (print the list as JSON)
--                rex do agents all=true       (include non-agent programs)

-- Foreground process names that count as agents.
local AGENT_PROCS = {
  claude = true, codex = true, gemini = true, opencode = true, aider = true,
  amp = true, goose = true, ["cursor-agent"] = true, crush = true, qwen = true,
  copilot = true, pi = true, vibe = true,
}

-- An OSC 7501 `app` counts as an agent if it is one of these names, or one of
-- them followed by "-something" (claude-code, gemini-cli, ...).
local AGENT_APPS = {
  "claude", "codex", "gemini", "opencode", "aider", "amp", "goose", "cursor",
  "crush", "qwen", "copilot", "pi",
}

local RANK = { blocked = 5, error = 4, done = 3, working = 2, idle = 1 }

local KIND_TEXT = {
  permission = "Needs permission",
  question   = "Has a question",
  auth       = "Needs login",
}

local function is_agent_app(app)
  if not app or app == "" then return false end
  app = app:lower()
  for _, name in ipairs(AGENT_APPS) do
    if app == name or app:sub(1, #name + 1) == name .. "-" then return true end
  end
  return false
end

-- RFC 3339 timestamp -> epoch seconds, honouring its UTC offset.
local function epoch(ts)
  if type(ts) ~= "string" then return nil end
  local y, mo, d, h, mi, s, rest =
    ts:match("^(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)(.*)$")
  if not y then return nil end
  local off = 0
  local sign, oh, om = rest:match("([+-])(%d%d):?(%d%d)$")
  if sign then
    off = (tonumber(oh) * 3600 + tonumber(om) * 60) * (sign == "-" and -1 or 1)
  end
  local fields = { year = tonumber(y), month = tonumber(mo), day = tonumber(d),
                   hour = tonumber(h), min = tonumber(mi), sec = tonumber(s),
                   isdst = false }
  local now = os.time()
  local local_off = os.difftime(now, os.time(os.date("!*t", now)))
  return os.time(fields) + local_off - off
end

local function ago(ts)
  local t = epoch(ts)
  if not t then return nil end
  local d = math.max(0, os.time() - t)
  if d < 60 then return d .. "s" end
  if d < 3600 then return math.floor(d / 60) .. "m" end
  if d < 86400 then return math.floor(d / 3600) .. "h" end
  return math.floor(d / 86400) .. "d"
end

local function state_text(r)
  if not r then return "● Running" end
  if r.state == "blocked" then
    return "⏳ " .. (KIND_TEXT[r.kind or ""] or "Waiting")
  elseif r.state == "error" then return "❌ Error"
  elseif r.state == "done" then return "✅ Done"
  elseif r.state == "working" then
    return "⚙️ Working" .. (r.progress and (" " .. r.progress .. "%") or "")
  elseif r.state == "idle" then return "💤 Idle"
  end
  return "● " .. tostring(r.state)
end

local function basename(path)
  if not path or path == "" then return nil end
  return path:match("([^/]+)/*$") or path
end

local function short_path(path)
  if not path then return nil end
  local home = os.getenv("HOME")
  if home and path:sub(1, #home) == home then return "~" .. path:sub(#home + 1) end
  return path
end

-- The rex CLI on this Mac. The bundled server's PATH may not include it.
local REX_CANDIDATES = {
  "rex",
  (os.getenv("HOME") or "") ..
    "/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex",
}
local rex_bin

local function run_rex(argv, timeout)
  local candidates = rex_bin and { rex_bin } or REX_CANDIDATES
  local last_err = "rex CLI not found"
  for _, bin in ipairs(candidates) do
    local full = { bin }
    for _, a in ipairs(argv) do table.insert(full, a) end
    local r, err = rex.exec(full, { timeout = timeout or 10 })
    if r then
      rex_bin = bin
      if not r.ok then
        return nil, (r.stderr ~= "" and r.stderr or ("exit " .. tostring(r.code)))
      end
      return r.stdout
    end
    last_err = err
  end
  return nil, last_err
end

-- When the focused session is on a remote host, rex.call goes to that host and
-- rex.servers() doesn't list the Mac's own server. Reach it through the CLI.
local function local_call(method, args)
  local out, err = run_rex({ "api", "call", method, rex.json.encode(args or {}) })
  if not out then return nil, err end
  if out:match("^%s*$") then return {} end
  return rex.json.decode(out)
end

-- The servers to visit: the one this action's API calls go to, the Mac's own
-- server when that isn't it, then every other connected host.
local function servers(ctx, local_only)
  local list = { { label = ctx.server or "local", call = rex.call,
                   remote = ctx.server ~= nil, own = true, attach = ctx.attach } }
  if local_only then return list end
  if ctx.server then
    table.insert(list, { label = "local", call = local_call, remote = false,
                         via_cli = true })
  end
  local ok, labels = pcall(rex.servers)
  if ok and type(labels) == "table" then
    for _, label in ipairs(labels) do
      if label ~= ctx.server then
        local ok2, srv = pcall(rex.server, label)
        if ok2 and srv then
          table.insert(list, { label = label, call = srv.call, remote = true })
        end
      end
    end
  end
  return list
end

-- This file's path, so the CLI can run it as a script (see the end of the file).
local THIS_FILE = (function()
  local src = debug and debug.getinfo and debug.getinfo(1, "S").source or ""
  if src:sub(1, 1) == "@" and src:sub(2, 2) == "/" then return src:sub(2) end
  return (os.getenv("HOME") or "") .. "/.config/rex/agents.lua"
end)()

-- The local server's agents, gathered in one CLI process by running this file
-- as a script. (Running the "agents" action again doesn't work: the server
-- refuses to start it while this run of it is still going.)
local function collect_local_via_cli(out, problems)
  local text, err = run_rex({ "do", THIS_FILE, "local_only=true" }, 15)
  local res = text and rex.json.decode(text)
  if not res then
    table.insert(problems, { server = "local", error = tostring(err or "bad JSON from rex do") })
    return
  end
  for _, a in ipairs(res.agents or {}) do
    a.server, a.remote = "local", false
    if a.state ~= "unknown" then
      a.record = { state = a.state, kind = a.kind, progress = a.progress }
    end
    table.insert(out, a)
  end
  for _, p in ipairs(res.problems or {}) do table.insert(problems, p) end
end

-- Append one entry per agent pane on `srv` to `out`.
local function collect(srv, out, seen, problems, all)
  local list, err = srv.call("session.list", {})
  if not list then
    table.insert(problems, { server = srv.label, error = tostring(err) })
    return
  end
  for _, s in ipairs(list.sessions or {}) do
    if not seen[s.session_id] then
      seen[s.session_id] = true
      if srv.attach then
        -- A script started outside a Rex pane must attach to a session to read it.
        pcall(rex.session.attach, { session_id = s.session_id })
      end
      local view = srv.call("session.view", { session_id = s.session_id })
      for tab, w in ipairs(view and view.windows or {}) do
        for _, layer in ipairs(w.layers or {}) do
          for _, b in ipairs(layer.blocks or {}) do
            if (b.flavor or ""):find("terminal", 1, true) then
              local function method(name)
                return srv.call("block.method", {
                  session_id = s.session_id, block_id = b.block_id,
                  method = name, args = {},
                })
              end
              local status = method("program_status")
              local proc = method("process")
              local best
              for _, r in ipairs(status and status.records or {}) do
                if not best or (RANK[r.state] or 0) > (RANK[best.state] or 0) then
                  best = r
                end
              end
              local fg = proc and proc.foreground or {}
              local app = best and (best.effective_app or best.app) or nil
              local agent = AGENT_PROCS[fg.name or ""] or is_agent_app(app)
              if agent or (all and best) then
                table.insert(out, {
                  server     = srv.label,
                  remote     = srv.remote,
                  session    = s.label,
                  session_id = s.session_id,
                  window_id  = w.window_id,
                  block_id   = b.block_id,
                  tab        = tab,
                  app        = app or fg.name or "?",
                  state      = best and best.state or "unknown",
                  kind       = best and best.kind or nil,
                  progress   = best and best.progress or nil,
                  msg        = best and best.msg or nil,
                  updated_at = best and best.updated_at or nil,
                  cwd        = fg.cwd,
                  record     = best,
                })
              end
            end
          end
        end
      end
    end
  end
end

local function gather(ctx, all, local_only)
  local agents, problems, seen = {}, {}, {}
  local list = servers(ctx, local_only)
  for i, srv in ipairs(list) do
    srv.index = i
    local ok, err
    if srv.via_cli and not all then
      ok, err = pcall(collect_local_via_cli, agents, problems)
    else
      ok, err = pcall(collect, srv, agents, seen, problems, all)
    end
    if not ok then table.insert(problems, { server = srv.label, error = tostring(err) }) end
  end
  table.sort(agents, function(a, b)
    local ra, rb = RANK[a.state] or 0, RANK[b.state] or 0
    if ra ~= rb then return ra > rb end
    return (epoch(a.updated_at) or 0) > (epoch(b.updated_at) or 0)
  end)
  return agents, problems, list
end

-- This app's client ID on `srv`. Clients connect to each host separately, with
-- a different ID on each, and get a new one when they reconnect (e.g. after
-- the Mac sleeps), so look it up by the app's label each time.
local function client_on(ctx, srv)
  if not srv.remote then return ctx.client_id end
  -- ctx.client_id is this app's ID on the Mac's own server.
  local own_call = ctx.server and local_call or rex.call
  local me
  if ctx.client_id then
    local ok, res = pcall(own_call, "client.inspect", { client_id = ctx.client_id })
    if ok then me = res end
  end
  local info = me and me.client and me.client.info or {}
  local list, err = srv.call("client.list", { kinds = { "app" } })
  if not list then return nil, err end
  local best, fallback
  for _, c in ipairs(list.clients or {}) do
    local ci = c.info or {}
    if c.connection_state == nil or c.connection_state == "connected" then
      if info.label and ci.label == info.label then
        best = c.client_id
      elseif ci.name == info.name and ci.platform == info.platform then
        fallback = c.client_id
      end
    end
  end
  return best or fallback, "no matching app connected to " .. srv.label
end

-- Show the agent's pane. Rex for Mac looks a session_id up on the server that
-- sends it the request, so ask through the server that owns the session.
local function go_to(ctx, srv, a)
  local _, err = srv.call("session.focus_block",
                          { session_id = a.session_id, block_id = a.block_id })
  if err then rex.log("warn", "agents: focus_block: " .. tostring(err)) end

  local select_args = { session_id = a.session_id, window_id = a.window_id }
  -- rex.client.queue's session.select is looked up on the Mac's own server,
  -- even when the action's session is remote, so use it only for local targets.
  if srv.own and not srv.remote then
    rex.client.queue("session.select", select_args)
    return
  end

  local cid, cerr = client_on(ctx, srv)
  if cid then
    local _, perr = srv.call("client.perform", {
      client_id = cid, action = "session.select", args = select_args,
      origin = "palette", timeout_ms = 5000,
    })
    if not perr then return end
    rex.log("warn", "agents: session.select via " .. srv.label .. ": " .. tostring(perr))
  else
    rex.log("warn", "agents: " .. tostring(cerr))
  end
  rex.client.queue("session.select", select_args)
end

rex.action{
  name        = "agents",
  title       = "Agents…",
  description = "List running coding agents on every host and jump to one.",
  category    = "Agents",
  keywords    = "agent agents claude codex status activity waiting blocked done working",
  args        = { list = "boolean?", all = "boolean?", local_only = "boolean?" },
  run = function(ctx, args)
    local agents, problems, list = gather(ctx, args.all, args.local_only)

    if args.list then
      for _, a in ipairs(agents) do a.record = nil; a.age = ago(a.updated_at) end
      local labels = {}
      for _, srv in ipairs(list) do table.insert(labels, srv.label) end
      return { agents = agents, problems = problems, servers = labels }
    end

    local by_server = {}
    for _, srv in ipairs(list) do by_server[srv.label] = srv end

    local items, targets = {}, {}
    for i, a in ipairs(agents) do
      local id = "agent:" .. i
      targets[id] = a
      local where = (a.remote and (a.server .. " › ") or "") .. a.session .. " #" .. a.tab
      local project = basename(a.cwd) or a.session
      local age = ago(a.updated_at)
      table.insert(items, {
        id       = id,
        title    = project .. "  ·  " .. a.app,
        subtitle = where .. "  ·  " .. (a.msg or short_path(a.cwd) or ""),
        detail   = state_text(a.record) .. (age and ("  " .. age) or ""),
        icon     = a.remote and "server" or "terminal",
      })
    end
    for i, p in ipairs(problems) do
      table.insert(items, {
        id = "problem:" .. i, title = "Couldn't read " .. p.server,
        subtitle = p.error, icon = "server",
      })
    end

    local waiting = 0
    for _, a in ipairs(agents) do
      if a.state == "blocked" or a.state == "error" or a.state == "done" then
        waiting = waiting + 1
      end
    end

    local choice = rex.ui.pick{
      title       = #agents == 0 and "Agents: none running"
                    or string.format("Agents: %d running, %d need you", #agents, waiting),
      placeholder = "Filter agents",
      confirm     = "Go to agent",
      items       = items,
    }
    local a = choice and targets[choice]
    if not a then return end

    go_to(ctx, by_server[a.server], a)
  end,
}

-- Run as a script (`rex do agents.lua local_only=true`): print this server's
-- agents as JSON. The "agents" action uses this to read the Mac's own server
-- when the focused session is on a remote host.
if rex.args and rex.args.local_only then
  local agents, problems = gather({ attach = true }, rex.args.all, true)
  for _, a in ipairs(agents) do a.record = nil end
  print(rex.json.encode({ agents = agents, problems = problems }))
end
