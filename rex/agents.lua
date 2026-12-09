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

-- The servers to visit: the one this action's API calls go to, then every
-- other connected host.
local function servers(ctx)
  local list = { { label = ctx.server or "local", call = rex.call, remote = ctx.server ~= nil } }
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

local function gather(ctx, all)
  local agents, problems, seen = {}, {}, {}
  local list = servers(ctx)
  for i, srv in ipairs(list) do
    srv.index = i
    local ok, err = pcall(collect, srv, agents, seen, problems, all)
    if not ok then table.insert(problems, { server = srv.label, error = tostring(err) }) end
  end
  table.sort(agents, function(a, b)
    local ra, rb = RANK[a.state] or 0, RANK[b.state] or 0
    if ra ~= rb then return ra > rb end
    return (epoch(a.updated_at) or 0) > (epoch(b.updated_at) or 0)
  end)
  return agents, problems, list
end

rex.action{
  name        = "agents",
  title       = "Agents…",
  description = "List running coding agents on every host and jump to one.",
  category    = "Agents",
  keywords    = "agent agents claude codex status activity waiting blocked done working",
  args        = { list = "boolean?", all = "boolean?" },
  run = function(ctx, args)
    local agents, problems, list = gather(ctx, args.all)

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

    local srv = by_server[a.server]
    local _, err = srv.call("session.focus_block",
                            { session_id = a.session_id, block_id = a.block_id })
    if err then rex.log("warn", "agents: focus_block: " .. tostring(err)) end
    rex.client.queue("session.select", { session_id = a.session_id, window_id = a.window_id })
  end,
}
