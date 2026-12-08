-- Rex configuration. Reload with: rex config reload

-- "Agents…" popup: coding agents on every host and their status (agents.lua).
require("agents")
rex.bind("shift+cmd+a", "agents")
