--!nonstrict
-- Stats and control panel for llama-swap:
--   - profile dropdown (activates llama-swap routing profiles)
--   - model list with load / unload controls and unload-all
--   - aggregate activity totals
--   - version, URL and last-update info
--
-- Controls dispatch through the "llama-swap-action" state key; the service
-- performs the request and reports the outcome on "llama-swap-action-result".

local swap = require("./lib/swap.luau")

local ACTION_STATE = "llama-swap-action"
local RESULT_STATE = "llama-swap-action-result"

local state = nil
local open = false
local busy = false
local actionError = nil
-- Forward declaration: dispatch() re-renders on click and is defined before
-- render() below.
local render

local function stateColor(modelState)
  if modelState == "ready" then
    return "primary"
  end
  if modelState == "starting" or modelState == "stopping" then
    return "secondary"
  end
  return "tertiary"
end

local function dispatch(kind, name)
  if busy then
    return
  end
  busy = true
  actionError = nil
  noctalia.state.set(ACTION_STATE, { kind = kind, name = name, ts = noctalia.nowMs() })
  render()
end

-- ── Profile section ────────────────────────────────────────────────────────

-- Option 0 is always "None" (deactivate the profile); the configured
-- profiles follow in id order.
local function profileRow(profiles)
  if profiles == nil then
    return nil
  end

  local options = { noctalia.tr("panel.noneOption") }
  local activeIndex = 0
  for index, profile in ipairs(profiles.profiles) do
    options[#options + 1] = profile.id
    if profiles.active == profile.id then
      activeIndex = index
    end
  end

  local description = nil
  if profiles.active ~= nil then
    for _, profile in ipairs(profiles.profiles) do
      if profile.id == profiles.active and profile.description ~= "" then
        description = profile.description
        break
      end
    end
  end

  local children = {
    ui.label({ text = noctalia.tr("panel.profiles"), fontSize = 12 }),
    ui.select({
      key = "profile-select",
      options = options,
      selectedIndex = activeIndex,
      enabled = not busy,
      onChange = function(indexStr)
        local index = tonumber(indexStr)
        if index == nil then
          return
        end
        if index <= 0 then
          dispatch("profile", nil)
        else
          local profile = profiles.profiles[index]
          if profile ~= nil then
            dispatch("profile", profile.id)
          end
        end
      end,
    }),
  }
  if description ~= nil then
    children[#children + 1] = ui.label({
      text = description,
      fontSize = 11,
      maxLines = 2,
    })
  end
  return ui.column({ gap = 4 }, children)
end

-- ── Model section ──────────────────────────────────────────────────────────

local function modelRow(model, index)
  local label = model.name ~= "" and model.name or model.id
  if model.name ~= "" and model.id ~= model.name then
    label = label .. " · " .. model.id
  end
  local sub = {}
  if model.description ~= "" then
    table.insert(sub, model.description)
  end
  if model.cmd ~= "" then
    table.insert(sub, model.cmd)
  end

  local actionButton
  if model.state == "stopped" then
    actionButton = ui.button({
      key = "model-load-" .. index,
      glyph = "play",
      variant = "ghost",
      enabled = not busy,
      tooltip = noctalia.tr("panel.load"),
      onClick = function()
        dispatch("load", model.id)
      end,
    })
  else
    actionButton = ui.button({
      key = "model-unload-" .. index,
      glyph = "square",
      variant = "ghost",
      enabled = not busy,
      tooltip = noctalia.tr("panel.unload"),
      onClick = function()
        dispatch("unload", model.id)
      end,
    })
  end

  return ui.row({
    key = "model-" .. index,
    gap = 10,
    padding = 8,
    fill = "surface_container",
    radius = 8,
    align = "center",
  }, {
    ui.glyph({ name = "circle", size = 10, color = stateColor(model.state) }),
    ui.column({ flexGrow = 1, gap = 2 }, {
      ui.label({ text = label, fontSize = 13, fontWeight = "bold", maxLines = 1 }),
      ui.label({
        text = table.concat(sub, " — "),
        fontSize = 11,
        maxLines = 1,
      }),
    }),
    ui.label({ text = model.state, fontSize = 12, color = stateColor(model.state) }),
    actionButton,
  })
end

local function modelSection(models)
  local counts = swap.counts(models)
  local header = {
    ui.label({ text = noctalia.tr("panel.models"), fontSize = 12 }),
  }
  if counts.ready + counts.starting + counts.stopping > 0 then
    header[#header + 1] = ui.button({
      key = "unload-all",
      text = noctalia.tr("panel.unloadAll"),
      variant = "ghost",
      enabled = not busy,
      onClick = function()
        dispatch("unloadAll", nil)
      end,
    })
  end

  -- No inner scroll: the whole panel body scrolls as one column (see
  -- render), so the model rows just stack inline.
  local rows = {
    ui.row({ justify = "space_between", align = "center" }, header),
  }
  if #models == 0 then
    rows[#rows + 1] = ui.label({ text = noctalia.tr("panel.noModels"), maxLines = 2 })
  else
    for index, model in ipairs(models) do
      rows[#rows + 1] = modelRow(model, index)
    end
  end
  return rows
end

-- ── Stats section ──────────────────────────────────────────────────────────

local function statTile(key, label, value)
  return ui.column({
    key = key,
    flexGrow = 1,
    gap = 2,
    padding = 10,
    fill = "surface_container",
    radius = 8,
  }, {
    ui.label({ text = label, fontSize = 11, maxLines = 1 }),
    ui.label({ text = value, fontSize = 16, fontWeight = "bold", maxLines = 1 }),
  })
end

local function statsSection(stats)
  return {
    ui.label({ text = noctalia.tr("panel.stats"), fontSize = 12 }),
    ui.row({ gap = 8 }, {
      statTile("stat-requests", noctalia.tr("panel.requests"), swap.formatCount(stats.requests)),
      statTile("stat-input", noctalia.tr("panel.inputTokens"), swap.formatCount(stats.inputTokens)),
      statTile("stat-output", noctalia.tr("panel.outputTokens"), swap.formatCount(stats.outputTokens)),
      statTile("stat-cache", noctalia.tr("panel.cacheTokens"), swap.formatCount(stats.cacheTokens)),
    }),
  }
end

-- ── Banners ────────────────────────────────────────────────────────────────

local function banner(key, text)
  return ui.row({
    key = key,
    gap = 8,
    padding = 8,
    align = "center",
    fill = "error/0.12",
    radius = 8,
  }, {
    ui.glyph({ name = "alert-triangle", size = 16, color = "error" }),
    ui.label({ text = text, fontSize = 12, color = "error", flexGrow = 1, maxLines = 3 }),
    ui.button({ glyph = "refresh", variant = "ghost", onClick = "refresh" }),
  })
end

local function errorBody(errorReason, detail)
  local bodyKey = "panel.errorParse"
  if errorReason == "network" then
    bodyKey = "panel.errorNetwork"
  end
  local body = noctalia.tr(bodyKey)
  if detail ~= nil and detail ~= "" then
    body = body .. " (" .. detail .. ")"
  end
  return body
end

local function errorView(errorReason, detail)
  panel.render(ui.column({ gap = 12, padding = 24, align = "center" }, {
    ui.glyph({ name = "alert-triangle", size = 24, color = "error" }),
    ui.label({ text = errorBody(errorReason, detail), maxLines = 4 }),
    ui.button({
      text = noctalia.tr("panel.retry"),
      variant = "primary",
      onClick = "refresh",
    }),
  }))
end

-- ── Render ─────────────────────────────────────────────────────────────────

render = function()
  if not open then
    return
  end

  if state == nil then
    panel.render(ui.column({ padding = 24, align = "center" }, {
      ui.label({ text = noctalia.tr("panel.loading") }),
    }))
    return
  end

  if state.ok == false and state.models == nil and state.running == nil then
    errorView(state.error or "", state.detail or "")
    return
  end

  local models = state.models or state.running or {}

  local header = ui.row({ gap = 8, align = "center" }, {
    ui.glyph({ name = "brain", size = 18, color = "primary" }),
    ui.label({
      text = "llama-swap",
      fontSize = 16,
      fontWeight = "bold",
      flexGrow = 1,
      maxLines = 1,
    }),
    ui.button({ glyph = "settings", variant = "ghost", onClick = "openSettings" }),
    ui.button({ glyph = "refresh", variant = "ghost", onClick = "refresh" }),
  })

  -- Everything below the header lives in one scroll: the panel height is
  -- fixed in the manifest, so a long model list must not clip the sections
  -- around it.
  local body = {}

  local subParts = { state.url or "" }
  if state.version ~= nil then
    table.insert(subParts, state.version)
  end
  table.insert(body, ui.label({
    text = table.concat(subParts, " · "),
    fontSize = 12,
    maxLines = 2,
  }))

  if state.ok == false then
    table.insert(body, banner("stale-banner",
      errorBody(state.error or "", state.detail or "") .. " " .. noctalia.tr("panel.stale")))
  end
  if actionError ~= nil then
    table.insert(body, banner("action-banner",
      noctalia.tr("panel.actionFailed") .. ": " .. actionError))
  end

  local profileRowView = profileRow(state.profiles)
  if profileRowView ~= nil then
    table.insert(body, profileRowView)
  end

  if state.stats ~= nil then
    for _, child in ipairs(statsSection(state.stats)) do
      table.insert(body, child)
    end
  end

  for _, child in ipairs(modelSection(models)) do
    table.insert(body, child)
  end

  if state.updatedAtMs ~= nil then
    table.insert(body, ui.label({
      text = noctalia.tr("panel.updated", {
        time = noctalia.formatTime("{:%H:%M:%S}", math.floor(state.updatedAtMs / 1000)),
      }),
      fontSize = 11,
    }))
  end

  panel.render(ui.column({ gap = 10, padding = 12 }, {
    header,
    ui.scroll({ flexGrow = 1, gap = 10 }, body),
  }))
end

-- ── Entry callbacks ────────────────────────────────────────────────────────

function refresh()
  noctalia.state.set("llama-swap-refresh", noctalia.nowMs())
end

function openSettings()
  noctalia.openSettings()
end

function onOpen()
  open = true
  busy = false
  actionError = nil
  render()
  refresh()
end

function onClose()
  open = false
end

state = noctalia.state.get("llama-swap")
noctalia.state.watch("llama-swap", function(value)
  state = value
  render()
end)

-- Action outcomes clear the busy state and surface failures.
noctalia.state.watch(RESULT_STATE, function(value)
  busy = false
  if type(value) == "table" and value.ok == false then
    actionError = value.error or "?"
  end
  render()
end)