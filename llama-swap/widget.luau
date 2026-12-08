--!nonstrict
-- Bar widget: the active llama-swap profile, or the loaded model count when
-- no profile is active. Click opens the stats/control panel, right-click
-- opens plugin settings.

local swap = require("./lib/swap.luau")

local PANEL_ID = "bennypowers/llama-swap:stats"
local TOOLTIP_MODELS = 5

local current = nil

local function tooltipRows(state, models)
  local rows = {}
  table.insert(rows, { noctalia.tr("widget.server"), state.url or "" })
  if state.version ~= nil then
    table.insert(rows, { noctalia.tr("widget.version"), state.version })
  end
  if state.profiles ~= nil then
    table.insert(rows, {
      noctalia.tr("widget.profile"),
      state.profiles.active or noctalia.tr("widget.none"),
    })
  end
  local counts = swap.counts(models)
  table.insert(rows, {
    noctalia.tr("widget.loaded"),
    noctalia.tr("widget.counts", {
      ready = tostring(counts.ready),
      starting = tostring(counts.starting),
      stopping = tostring(counts.stopping),
    }),
  })
  local limit = math.min(#models, TOOLTIP_MODELS)
  for index = 1, limit do
    local model = models[index]
    if model.state ~= "stopped" then
      local label = model.name ~= "" and model.name or model.id
      table.insert(rows, { label, model.state })
    end
  end
  if state.stats ~= nil then
    table.insert(rows, {
      noctalia.tr("widget.requests"),
      swap.formatCount(state.stats.requests),
    })
    table.insert(rows, {
      noctalia.tr("widget.tokens"),
      swap.formatCount(state.stats.inputTokens + state.stats.outputTokens),
    })
  end
  if state.updatedAtMs ~= nil then
    table.insert(rows, {
      noctalia.tr("widget.updated"),
      noctalia.formatTime("{:%H:%M:%S}", math.floor(state.updatedAtMs / 1000)),
    })
  end
  return rows
end

local function apply(state)
  current = state

  if state == nil then
    barWidget.setGlyph("brain")
    barWidget.setColor("tertiary")
    barWidget.setText("")
    barWidget.setTooltip(noctalia.tr("widget.idle"))
    return
  end

  local models = state.models or state.running or {}

  if state.ok == false then
    barWidget.setGlyph("alert-triangle")
    barWidget.setColor("error")
    local label = noctalia.tr("widget.error")
    if state.detail ~= nil and state.detail ~= "" then
      label = label .. " (" .. state.detail .. ")"
    end
    barWidget.setText(label)
    local rows = { { noctalia.tr("widget.stale"), label } }
    local counts = swap.counts(models)
    if counts.total > 0 then
      table.insert(rows, {
        noctalia.tr("widget.loaded"),
        noctalia.tr("widget.counts", {
          ready = tostring(counts.ready),
          starting = tostring(counts.starting),
          stopping = tostring(counts.stopping),
        }),
      })
    end
    barWidget.setTooltip(rows)
    return
  end

  barWidget.setGlyph("brain")
  local counts = swap.counts(models)

  if state.profiles ~= nil and state.profiles.active ~= nil then
    -- The headline: which llama-swap profile is routing right now.
    barWidget.setColor("primary")
    barWidget.setText(state.profiles.active)
  elseif counts.ready > 0 then
    local primary = swap.primaryModel(models)
    local text = primary ~= nil and (primary.name ~= "" and primary.name or primary.id)
      or tostring(counts.ready)
    if #models > 1 then
      text = text .. " +" .. tostring(counts.ready - 1)
    end
    barWidget.setColor("primary")
    barWidget.setText(text)
  else
    barWidget.setColor("tertiary")
    barWidget.setText(noctalia.tr("widget.idleModels"))
  end

  barWidget.setTooltip(tooltipRows(state, models))
end

apply(noctalia.state.get("llama-swap"))
noctalia.state.watch("llama-swap", apply)

function onClick()
  noctalia.togglePanel(PANEL_ID)
end

function onRightClick()
  noctalia.openSettings()
end