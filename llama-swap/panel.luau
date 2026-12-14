--!nonstrict
-- Stats and control panel for llama-swap:
--   - profile section: active profile name plus a dropdown (activates
--     llama-swap routing profiles)
--   - model list in a card with load / unload controls, unload-all, and its
--     own scroll area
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
-- Model ids whose row is expanded to show the full launch command.
local expandedIds = {}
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

local function toggleExpanded(id)
  expandedIds[id] = not expandedIds[id]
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

  -- The active profile name rides along in the section header so it reads
  -- at a glance, without opening the dropdown.
  local headerChildren = {
    ui.label({ text = noctalia.tr("panel.profiles"), fontSize = 12 }),
  }
  if profiles.active ~= nil then
    headerChildren[#headerChildren + 1] = ui.label({
      text = profiles.active,
      fontSize = 12,
      fontWeight = "bold",
      color = "primary",
      maxLines = 1,
    })
  end

  local children = {
    ui.row({ justify = "space_between", align = "center" }, headerChildren),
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
  local isOpen = expandedIds[model.id] == true
  -- The launch command is never previewed here: it lives only in the
  -- expanded detail block below the row.
  local sub = {}
  if model.description ~= "" then
    table.insert(sub, model.description)
  end

  local actionButton
  if model.state == "stopped" then
    actionButton = ui.button({
      key = "model-load-" .. index,
      glyph = "upload",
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
      glyph = "skull",
      enabled = not busy,
      tooltip = noctalia.tr("panel.unload"),
      onClick = function()
        dispatch("unload", model.id)
      end,
    })
  end

  local textChildren = {
    ui.label({ text = label, fontSize = 13, fontWeight = "bold", maxLines = 1 }),
  }
  if #sub > 0 then
    textChildren[#textChildren + 1] = ui.label({
      text = table.concat(sub, " — "),
      fontSize = 11,
      maxLines = 1,
    })
  end

  local rowChildren = {
    ui.glyph({ name = "circle", size = 10, color = stateColor(model.state) }),
    ui.column({ flexGrow = 1, gap = 2 }, textChildren),
    ui.label({ text = model.state, fontSize = 12, color = stateColor(model.state) }),
  }
  if model.cmd ~= "" then
    rowChildren[#rowChildren + 1] = ui.button({
      key = "model-expand-" .. index,
      glyph = isOpen and "chevron-up" or "chevron-down",
      variant = "ghost",
      tooltip = isOpen and noctalia.tr("panel.collapse") or noctalia.tr("panel.expand"),
      onClick = function()
        toggleExpanded(model.id)
      end,
    })
  end
  rowChildren[#rowChildren + 1] = actionButton

  local row = ui.row({
    key = "model-" .. index,
    gap = 10,
    padding = 8,
    fill = "surface/0.25",
    radius = 8,
    align = "center",
  }, rowChildren)

  if not isOpen or model.cmd == "" then
    return row
  end

  -- Expanded detail: the launch command wraps over as many lines as it
  -- needs (no maxLines, so no ellipsis).
  return ui.column({ gap = 6 }, {
    row,
    ui.column({ gap = 2, padding = 8, fill = "surface/0.25", radius = 8 }, {
      ui.label({ text = noctalia.tr("panel.command"), fontSize = 11, color = "tertiary" }),
      ui.label({ text = model.cmd, fontSize = 11 }),
    }),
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

  local list = {}
  if #models == 0 then
    list[#list + 1] = ui.label({ text = noctalia.tr("panel.noModels"), maxLines = 2 })
  else
    for index, model in ipairs(models) do
      list[#list + 1] = modelRow(model, index)
    end
  end

  -- The scroll area doubles as the card: it must stay a direct child of the
  -- root column with flexGrow = 1 so the host constrains it and the list
  -- scrolls instead of overflowing the panel (a card wrapping a nested
  -- scroll grows with its content and spills past the panel bottom).
  local card = ui.scroll({
    key = "models-card",
    flexGrow = 1,
    gap = 6,
    padding = 12,
    fill = "surface_container",
    radius = 12,
  }, list)

  return {
    ui.row({ justify = "space_between", align = "center" }, header),
    card,
  }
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

  -- Compact sections above the model card: server info, banners, profile
  -- and stats stay fixed; only the model list scrolls, inside its card.
  local body = {}

  local subParts = { state.url or "" }
  if state.version ~= nil then
    table.insert(subParts, state.version)
  end
  if state.updatedAtMs ~= nil then
    table.insert(subParts, noctalia.tr("panel.updated", {
      time = noctalia.formatTime("{:%H:%M:%S}", math.floor(state.updatedAtMs / 1000)),
    }))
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

  local sections = { header }
  for _, child in ipairs(body) do
    sections[#sections + 1] = child
  end

  -- The model card (a styled scroll) takes the remaining panel space and
  -- scrolls internally; it must be a direct child of the root column.
  for _, child in ipairs(modelSection(models)) do
    sections[#sections + 1] = child
  end

  -- The root column gets an explicit height (panel height minus its
  -- padding) so the host lays it out at a known extent; the flexGrow scroll
  -- below then claims the remaining space instead of growing to its content
  -- and spilling past the panel bottom.
  panel.render(ui.column({ gap = 10, padding = 12, height = 776 }, sections))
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
