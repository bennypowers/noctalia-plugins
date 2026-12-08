--!nonstrict
-- Headless poller and command executor for llama-swap.
--
-- Polling: GET /running (required, every llama-swap version) plus optional
-- enrichment from /v1/models, /api/version, /api/metrics/stats and
-- /api/profiles (newer builds only; missing endpoints leave fields unset).
--
-- Actions: the panel dispatches them through the "llama-swap-action" state
-- key; this service performs the request and publishes the outcome to
-- "llama-swap-action-result":
--   { kind = "profile",   name = <id>|nil }  PUT /api/profiles/active
--   { kind = "load",      name = <id> }      GET /upstream/<id>/ (blocks
--                                            until the model is ready)
--   { kind = "unload",    name = <id> }      POST /api/models/unload/<id>
--   { kind = "unloadAll" }                   POST /api/models/unload

local swap = require("./lib/swap.luau")

local DEFAULT_URL = "http://localhost:8080"
local ACTION_STATE = "llama-swap-action"
local RESULT_STATE = "llama-swap-action-result"

local baseUrl = swap.normalizeBase(noctalia.getConfig("url"))
if baseUrl == "" then
  baseUrl = DEFAULT_URL
end
local refreshSeconds = tonumber(noctalia.getConfig("refreshInterval")) or 5

local fetching = false
local acting = false
local lastLoggedError = ""
-- Last successful round, kept so a transient failure can still show the
-- last known status with a warning.
local lastGood = nil

local function publish(value)
  noctalia.state.set("llama-swap", value)
end

local function fail(reason, detail)
  detail = detail or ""
  -- Log once per distinct failure; a fast poll would otherwise repeat the
  -- same line until the server recovers.
  local message = reason .. (detail ~= "" and (" (" .. detail .. ")") or "")
  if message ~= lastLoggedError then
    lastLoggedError = message
    noctalia.log("llama-swap: fetch failed: " .. message)
  end
  local value = { ok = false, error = reason, detail = detail, url = baseUrl }
  if lastGood then
    value.models = lastGood.models
    value.running = lastGood.running
    value.version = lastGood.version
    value.stats = lastGood.stats
    value.profiles = lastGood.profiles
    value.updatedAtMs = lastGood.updatedAtMs
  end
  publish(value)
end

local function fetch()
  if fetching then
    return
  end
  fetching = true

  local round = {
    pending = 0,
    models = nil,
    modelIds = nil,
    version = nil,
    stats = nil,
    profiles = nil,
    errorReason = nil,
    errorDetail = nil,
  }

  local function finish()
    round.pending = round.pending - 1
    if round.pending > 0 then
      return
    end
    fetching = false
    if round.errorReason ~= nil then
      fail(round.errorReason, round.errorDetail)
      return
    end
    if round.models == nil then
      fail("parse", "/running")
      return
    end
    lastLoggedError = ""
    lastGood = {
      models = swap.joinModels(round.modelIds, round.models),
      running = round.models,
      version = round.version,
      stats = round.stats,
      profiles = round.profiles,
      updatedAtMs = noctalia.nowMs(),
    }
    publish({
      ok = true,
      url = baseUrl,
      models = lastGood.models,
      running = round.models,
      version = round.version,
      stats = round.stats,
      profiles = round.profiles,
      updatedAtMs = lastGood.updatedAtMs,
    })
  end

  -- Fires one endpoint. Required endpoints mark the round failed on any
  -- problem; optional ones simply leave their field unset.
  local function get(path, required, apply)
    round.pending = round.pending + 1
    local started = noctalia.http({ url = baseUrl .. path }, function(response)
      if response.ok and response.status == 200 then
        local decoded, err = noctalia.json.decode(response.body)
        if decoded ~= nil then
          apply(decoded)
        elseif required then
          round.errorReason = "parse"
          round.errorDetail = tostring(err or "")
        end
      elseif required then
        round.errorReason = "network"
        round.errorDetail = tostring(response.status or "")
      end
      finish()
    end)
    if not started then
      if required then
        round.errorReason = "network"
        round.errorDetail = "request not started"
      end
      finish()
    end
  end

  get("/running", true, function(decoded)
    local models = swap.parseRunning(decoded)
    if models == nil then
      round.errorReason = "parse"
      round.errorDetail = "unexpected /running payload"
    else
      round.models = models
    end
  end)
  get("/v1/models", false, function(decoded)
    round.modelIds = swap.parseModelIds(decoded)
  end)
  get("/api/version", false, function(decoded)
    round.version = swap.parseVersion(decoded)
  end)
  get("/api/metrics/stats", false, function(decoded)
    round.stats = swap.parseStats(decoded)
  end)
  get("/api/profiles", false, function(decoded)
    round.profiles = swap.parseProfiles(decoded)
  end)
end

-- ── Actions ────────────────────────────────────────────────────────────────

local function publishResult(ok, error)
  noctalia.state.set(RESULT_STATE, { ok = ok, error = error, ts = noctalia.nowMs() })
end

local function jsonEscape(text)
  return (text:gsub('[\\"]', "\\%0"))
end

local function runAction(action)
  if acting or type(action) ~= "table" then
    return
  end
  local kind = action.kind
  local name = action.name
  if kind ~= "profile" and kind ~= "load" and kind ~= "unload" and kind ~= "unloadAll" then
    return
  end
  if (kind == "load" or kind == "unload") and (type(name) ~= "string" or name == "") then
    return
  end

  local request = { url = baseUrl, method = "GET" }
  if kind == "profile" then
    -- A nil name deactivates the profile ({"name": null}).
    request.url = baseUrl .. "/api/profiles/active"
    request.method = "PUT"
    request.headers = { "Content-Type: application/json" }
    if type(name) == "string" then
      request.body = '{"name":"' .. jsonEscape(name) .. '"}'
    else
      request.body = '{"name":null}'
    end
  elseif kind == "load" then
    -- The same trick the web UI uses: GET the upstream route, which triggers
    -- the swap and blocks until the model is ready.
    request.url = baseUrl .. "/upstream/" .. name .. "/?_=" .. tostring(noctalia.nowMs())
  elseif kind == "unload" then
    request.url = baseUrl .. "/api/models/unload/" .. name
    request.method = "POST"
  else
    request.url = baseUrl .. "/api/models/unload"
    request.method = "POST"
  end

  acting = true
  local started = noctalia.http(request, function(response)
    acting = false
    if response.ok and response.status >= 200 and response.status < 300 then
      publishResult(true, nil)
    else
      publishResult(false, "HTTP " .. tostring(response.status or "?"))
    end
    -- Show the effect immediately; the poll interval reconciles afterwards.
    fetch()
  end)
  if not started then
    acting = false
    publishResult(false, "request not started")
  end
end

noctalia.setUpdateInterval(math.max(refreshSeconds * 1000, 1000))
fetch()

function update()
  fetch()
end

-- The panel asks for an immediate fetch when it opens.
noctalia.state.watch("llama-swap-refresh", function()
  fetch()
end)

noctalia.state.watch(ACTION_STATE, function(value)
  runAction(value)
end)

function onConfigChanged()
  baseUrl = swap.normalizeBase(noctalia.getConfig("url"))
  if baseUrl == "" then
    baseUrl = DEFAULT_URL
  end
  refreshSeconds = tonumber(noctalia.getConfig("refreshInterval")) or 5
  noctalia.setUpdateInterval(math.max(refreshSeconds * 1000, 1000))
  fetch()
end