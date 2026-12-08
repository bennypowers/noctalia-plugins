--!nonstrict
-- Pure helpers for the llama-swap plugin: parses llama-swap HTTP API
-- payloads into plain display data and formats numbers for the bar.
-- Kept free of noctalia.* calls so the test suite can load it directly.

local M = {}

-- Trims surrounding whitespace and trailing slashes from a base URL so
-- endpoint paths can be concatenated safely.
function M.normalizeBase(url)
  if type(url) ~= "string" then
    return ""
  end
  local trimmed = url:gsub("^%s+", ""):gsub("%s+$", "")
  return (trimmed:gsub("/+$", ""))
end

-- Sort order for process states: ready first, then the transient states.
local RANKS = { ready = 0, starting = 1, stopping = 2 }

function M.stateRank(state)
  return RANKS[state] or 3
end

-- Parses a GET /running payload ({"running": [...]}) into rows sorted by
-- state (ready first) and then by id: { id, name, state, cmd, ttl,
-- description }. Older llama-swap builds only report model and state; the
-- newer ones add cmd/ttl/name/description. Missing fields are tolerated,
-- entries without a usable id are dropped. Returns nil when the payload
-- shape is not recognizable.
function M.parseRunning(decoded)
  if type(decoded) ~= "table" or type(decoded.running) ~= "table" then
    return nil
  end
  local rows = {}
  for _, item in ipairs(decoded.running) do
    if type(item) == "table" and type(item.model) == "string" and item.model ~= "" then
      rows[#rows + 1] = {
        id = item.model,
        name = type(item.name) == "string" and item.name or "",
        state = type(item.state) == "string" and item.state or "unknown",
        cmd = type(item.cmd) == "string" and item.cmd or "",
        ttl = tonumber(item.ttl) or 0,
        description = type(item.description) == "string" and item.description or "",
      }
    end
  end
  table.sort(rows, function(a, b)
    local rankA = M.stateRank(a.state)
    local rankB = M.stateRank(b.state)
    if rankA ~= rankB then
      return rankA < rankB
    end
    return a.id < b.id
  end)
  return rows
end

-- Parses a GET /api/version payload ({"version": "v2.7.1", ...}). Only
-- newer llama-swap builds serve this endpoint. Returns nil otherwise.
function M.parseVersion(decoded)
  if type(decoded) ~= "table" then
    return nil
  end
  if type(decoded.version) == "string" and decoded.version ~= "" then
    return decoded.version
  end
  return nil
end

-- Parses a GET /api/metrics/stats payload into aggregate token totals:
-- { requests, inputTokens, outputTokens, cacheTokens }. Only newer
-- llama-swap builds serve this endpoint; returns nil otherwise.
function M.parseStats(decoded)
  if type(decoded) ~= "table" then
    return nil
  end
  local requests = tonumber(decoded.total_requests)
  local inputTokens = tonumber(decoded.total_input_tokens)
  local outputTokens = tonumber(decoded.total_output_tokens)
  if requests == nil or inputTokens == nil or outputTokens == nil then
    return nil
  end
  return {
    requests = math.floor(requests),
    inputTokens = math.floor(inputTokens),
    outputTokens = math.floor(outputTokens),
    cacheTokens = math.floor(tonumber(decoded.total_cache_tokens) or 0),
  }
end

-- Parses a GET /api/profiles payload into { active, profiles } where
-- `active` is the active profile name (or nil) and `profiles` is a list of
-- { id, description } sorted by id. Only newer llama-swap builds serve this
-- endpoint; returns nil for foreign payloads.
function M.parseProfiles(decoded)
  if type(decoded) ~= "table" or type(decoded.profiles) ~= "table" then
    return nil
  end
  local rows = {}
  for _, item in ipairs(decoded.profiles) do
    if type(item) == "table" and type(item.id) == "string" and item.id ~= "" then
      rows[#rows + 1] = {
        id = item.id,
        description = type(item.description) == "string" and item.description or "",
      }
    end
  end
  table.sort(rows, function(a, b)
    return a.id < b.id
  end)
  local active = nil
  if type(decoded.active) == "string" and decoded.active ~= "" then
    active = decoded.active
  end
  return { active = active, profiles = rows }
end

-- Parses a GET /v1/models (OpenAI-style) listing into a sorted list of model
-- ids. Returns nil for foreign or empty payloads.
function M.parseModelIds(decoded)
  if type(decoded) ~= "table" or type(decoded.data) ~= "table" then
    return nil
  end
  local ids = {}
  for _, item in ipairs(decoded.data) do
    if type(item) == "table" and type(item.id) == "string" and item.id ~= "" then
      ids[#ids + 1] = item.id
    end
  end
  if #ids == 0 then
    return nil
  end
  table.sort(ids)
  return ids
end

-- Joins the configured model ids (GET /v1/models) with the live states from
-- GET /running into rows { id, name, state, cmd, ttl, description } sorted
-- by state then id; models that are not running get state "stopped". When
-- the configured list is unavailable, falls back to the running rows.
function M.joinModels(configuredIds, running)
  if type(configuredIds) ~= "table" then
    return running or {}
  end
  local byId = {}
  for _, model in ipairs(running or {}) do
    byId[model.id] = model
  end
  local rows = {}
  for _, id in ipairs(configuredIds) do
    local model = byId[id]
    if model ~= nil then
      rows[#rows + 1] = model
      byId[id] = nil
    else
      rows[#rows + 1] = {
        id = id,
        name = "",
        state = "stopped",
        cmd = "",
        ttl = 0,
        description = "",
      }
    end
  end
  -- Running models missing from the configured list (peers, aliases resolved
  -- to real ids); collect deterministically via a sorted pass.
  local extra = {}
  for _, model in pairs(byId) do
    extra[#extra + 1] = model
  end
  table.sort(extra, function(a, b)
    return a.id < b.id
  end)
  for _, model in ipairs(extra) do
    rows[#rows + 1] = model
  end
  table.sort(rows, function(a, b)
    local rankA = M.stateRank(a.state)
    local rankB = M.stateRank(b.state)
    if rankA ~= rankB then
      return rankA < rankB
    end
    return a.id < b.id
  end)
  return rows
end

-- Counts of loaded models by state: { ready, starting, stopping, total }.
function M.counts(models)
  local result = { ready = 0, starting = 0, stopping = 0, total = 0 }
  if type(models) ~= "table" then
    return result
  end
  for _, model in ipairs(models) do
    result.total = result.total + 1
    if model.state == "ready" then
      result.ready = result.ready + 1
    elseif model.state == "starting" then
      result.starting = result.starting + 1
    elseif model.state == "stopping" then
      result.stopping = result.stopping + 1
    end
  end
  return result
end

-- The model to headline in the bar: the first ready one, otherwise the
-- first model that is not stopping. Returns nil when nothing is loaded.
function M.primaryModel(models)
  if type(models) ~= "table" then
    return nil
  end
  for _, model in ipairs(models) do
    if model.state == "ready" then
      return model
    end
  end
  for _, model in ipairs(models) do
    if model.state ~= "stopping" then
      return model
    end
  end
  return nil
end

-- Compact human-readable count: 942, 1.2k, 3.4M, 5.6B.
function M.formatCount(value)
  local n = tonumber(value) or 0
  -- Round before comparing so 999.6 renders as "1k", not "1000".
  local rounded = math.floor(math.abs(n) + 0.5)
  if rounded < 1000 then
    return tostring(math.floor(n + 0.5))
  end
  local units = { { 1e9, "B" }, { 1e6, "M" }, { 1e3, "k" } }
  for _, unit in ipairs(units) do
    if rounded >= unit[1] then
      local text = string.format("%.1f", n / unit[1])
      text = text:gsub("%.0$", "")
      return text .. unit[2]
    end
  end
  return tostring(math.floor(n + 0.5))
end

-- Human-readable TTL in seconds: "45s", "5m", "1h 5m". Zero or missing
-- TTLs (no automatic unloading) render as an empty string.
function M.formatTtl(seconds)
  local n = tonumber(seconds)
  if n == nil or n <= 0 then
    return ""
  end
  n = math.floor(n)
  if n < 60 then
    return n .. "s"
  end
  if n < 3600 then
    return math.floor(n / 60) .. "m"
  end
  local hours = math.floor(n / 3600)
  local minutes = math.floor((n % 3600) / 60)
  if minutes == 0 then
    return hours .. "h"
  end
  return hours .. "h " .. minutes .. "m"
end

return M