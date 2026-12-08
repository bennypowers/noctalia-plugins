-- Pure-Lua tests for llama-swap/lib/swap.luau.
-- Run from the repository root: lua tests/test_swap.lua

local chunk, loadErr = loadfile("llama-swap/lib/swap.luau")
assert(chunk, loadErr)

local swap = chunk()
assert(type(swap) == "table", "swap module must return a table")

local passed = 0
local failed = 0

local function test(name, fn)
  local ok, err = pcall(fn)
  if ok then
    passed = passed + 1
  else
    failed = failed + 1
    io.stderr:write("FAIL: " .. name .. "\n  " .. tostring(err) .. "\n")
  end
end

local function eq(actual, expected, label)
  if actual ~= expected then
    error((label or "value") .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual), 2)
  end
end

-- normalizeBase -------------------------------------------------------------

test("normalizeBase trims whitespace and trailing slashes", function()
  eq(swap.normalizeBase("  http://host:8080/  "), "http://host:8080", "url")
  eq(swap.normalizeBase("http://host:8080///"), "http://host:8080", "slashes")
  eq(swap.normalizeBase(nil), "", "nil")
end)

-- parseRunning --------------------------------------------------------------

test("parseRunning normalizes and sorts models", function()
  local models = swap.parseRunning({
    running = {
      { model = "zoo", state = "starting" },
      { model = "alpha", state = "ready", name = "Alpha 70B", cmd = "llama-server", ttl = 300 },
      { model = "mid", state = "stopping" },
      { model = "beta", state = "ready" },
    },
  })
  assert(models, "models")
  eq(#models, 4, "count")
  eq(models[1].id, "alpha", "first id")
  eq(models[1].name, "Alpha 70B", "first name")
  eq(models[1].cmd, "llama-server", "first cmd")
  eq(models[1].ttl, 300, "first ttl")
  eq(models[2].id, "beta", "second id")
  eq(models[3].id, "zoo", "third id (starting)")
  eq(models[4].id, "mid", "fourth id (stopping)")
  eq(models[2].name, "", "missing name defaults to empty")
  eq(models[2].ttl, 0, "missing ttl defaults to 0")
end)

test("parseRunning drops entries without a usable id", function()
  local models = swap.parseRunning({
    running = {
      { model = "", state = "ready" },
      { state = "ready" },
      "garbage",
      { model = "ok", state = "ready" },
    },
  })
  assert(models, "models")
  eq(#models, 1, "count")
  eq(models[1].id, "ok", "id")
end)

test("parseRunning rejects foreign payloads", function()
  eq(swap.parseRunning(nil), nil, "nil")
  eq(swap.parseRunning({}), nil, "no running key")
  eq(swap.parseRunning({ running = "nope" }), nil, "running not a table")
end)

-- parseVersion --------------------------------------------------------------

test("parseVersion extracts the version string", function()
  eq(swap.parseVersion({ version = "v2.7.1", commit = "abc" }), "v2.7.1", "version")
  eq(swap.parseVersion({ version = "" }), nil, "empty")
  eq(swap.parseVersion({}), nil, "missing")
  eq(swap.parseVersion(nil), nil, "nil")
end)

-- parseStats ----------------------------------------------------------------

test("parseStats extracts aggregate totals", function()
  local stats = swap.parseStats({
    total_requests = 42,
    total_input_tokens = 1234,
    total_output_tokens = 567,
    total_cache_tokens = 89,
  })
  assert(stats, "stats")
  eq(stats.requests, 42, "requests")
  eq(stats.inputTokens, 1234, "input")
  eq(stats.outputTokens, 567, "output")
  eq(stats.cacheTokens, 89, "cache")
end)

test("parseStats tolerates missing cache tokens and rejects partial payloads", function()
  local stats = swap.parseStats({
    total_requests = 1,
    total_input_tokens = 2,
    total_output_tokens = 3,
  })
  assert(stats, "stats")
  eq(stats.cacheTokens, 0, "cache defaults to 0")
  eq(swap.parseStats({ total_requests = 1 }), nil, "partial payload")
  eq(swap.parseStats(nil), nil, "nil")
end)

-- parseProfiles ---------------------------------------------------------------

test("parseProfiles extracts active profile and sorted list", function()
  local profiles = swap.parseProfiles({
    active = "smart",
    profiles = {
      { id = "fast", description = "Small model" },
      { id = "smart", description = "Big model" },
    },
  })
  assert(profiles, "profiles")
  eq(profiles.active, "smart", "active")
  eq(#profiles.profiles, 2, "count")
  eq(profiles.profiles[1].id, "fast", "sorted first")
  eq(profiles.profiles[2].description, "Big model", "description")
end)

test("parseProfiles tolerates null active and malformed entries", function()
  local profiles = swap.parseProfiles({ active = nil, profiles = { { id = "x" }, "junk" } })
  assert(profiles, "profiles")
  eq(profiles.active, nil, "active")
  eq(#profiles.profiles, 1, "count")
  eq(profiles.profiles[1].description, "", "missing description")
  eq(swap.parseProfiles(nil), nil, "nil")
  eq(swap.parseProfiles({}), nil, "no profiles key")
end)

-- parseModelIds ---------------------------------------------------------------

test("parseModelIds extracts sorted ids from /v1/models", function()
  local ids = swap.parseModelIds({
    object = "list",
    data = { { id = "zoo" }, { id = "alpha" }, { object = "model" }, "junk" },
  })
  assert(ids, "ids")
  eq(#ids, 2, "count")
  eq(ids[1], "alpha", "sorted first")
  eq(swap.parseModelIds({ data = {} }), nil, "empty")
  eq(swap.parseModelIds(nil), nil, "nil")
end)

-- joinModels --------------------------------------------------------------------

test("joinModels merges configured ids with running states", function()
  local running = {
    { id = "b", name = "Beta", state = "ready", cmd = "cmd-b", ttl = 60, description = "" },
    { id = "ghost", state = "starting", cmd = "", ttl = 0, description = "" },
  }
  local models = swap.joinModels({ "a", "b", "c" }, running)
  eq(#models, 4, "count")
  eq(models[1].id, "b", "ready first")
  eq(models[1].name, "Beta", "name preserved")
  eq(models[2].id, "ghost", "unlisted running model kept")
  eq(models[3].id, "a", "stopped a")
  eq(models[3].state, "stopped", "stopped state")
  eq(models[4].id, "c", "stopped c")
end)

test("joinModels falls back to running rows without a configured list", function()
  local running = { { id = "b", state = "ready", cmd = "", ttl = 0, name = "", description = "" } }
  local models = swap.joinModels(nil, running)
  eq(#models, 1, "count")
  eq(swap.joinModels({ "a" }, nil)[1].state, "stopped", "nil running")
end)

-- counts ----------------------------------------------------------------------

test("counts summarizes model states", function()
  local counts = swap.counts({
    { state = "ready" },
    { state = "ready" },
    { state = "starting" },
    { state = "weird" },
  })
  eq(counts.ready, 2, "ready")
  eq(counts.starting, 1, "starting")
  eq(counts.stopping, 0, "stopping")
  eq(counts.total, 4, "total")
  local empty = swap.counts(nil)
  eq(empty.total, 0, "nil total")
end)

-- primaryModel ----------------------------------------------------------------

test("primaryModel prefers ready models", function()
  local models = {
    { id = "a", state = "stopping" },
    { id = "b", state = "starting" },
    { id = "c", state = "ready" },
  }
  eq(swap.primaryModel(models).id, "c", "ready first")
  local noReady = {
    { id = "a", state = "stopping" },
    { id = "b", state = "starting" },
  }
  eq(swap.primaryModel(noReady).id, "b", "skip stopping")
  eq(swap.primaryModel({ { id = "a", state = "stopping" } }), nil, "only stopping")
  eq(swap.primaryModel({}), nil, "empty")
  eq(swap.primaryModel(nil), nil, "nil")
end)

-- formatCount ------------------------------------------------------------------

test("formatCount compacts large numbers", function()
  eq(swap.formatCount(0), "0", "zero")
  eq(swap.formatCount(942), "942", "below thousand")
  eq(swap.formatCount(999.6), "1k", "rounds into thousand")
  eq(swap.formatCount(1200), "1.2k", "thousand")
  eq(swap.formatCount(10000), "10k", "no trailing zero")
  eq(swap.formatCount(3400000), "3.4M", "million")
  eq(swap.formatCount(5600000000), "5.6B", "billion")
  eq(swap.formatCount(nil), "0", "nil")
end)

-- formatTtl --------------------------------------------------------------------

test("formatTtl renders human-readable TTLs", function()
  eq(swap.formatTtl(nil), "", "nil")
  eq(swap.formatTtl(0), "", "zero")
  eq(swap.formatTtl(45), "45s", "seconds")
  eq(swap.formatTtl(300), "5m", "minutes")
  eq(swap.formatTtl(3600), "1h", "exact hour")
  eq(swap.formatTtl(3900), "1h 5m", "hour and minutes")
  eq(swap.formatTtl(7200), "2h", "hours")
end)

if failed > 0 then
  io.stderr:write(failed .. " test(s) failed\n")
  os.exit(1)
end
print(string.format("ok: %d test(s) passed", passed))