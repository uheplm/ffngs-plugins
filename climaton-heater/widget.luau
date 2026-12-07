--!nonstrict

local PANEL_ID = "ffngs/climaton-heater:control"
local STATE_KEY = "climaton-heater.state"
local REQUEST_KEY = "climaton-heater.request"
local TARGET_REVEAL_DURATION_MS = 1400
local TARGET_REVEAL_TICK_MS = 200
local IDLE_UPDATE_INTERVAL_MS = 60000
local MODES = {
  [0] = "Off",
  [1] = "Comfort",
  [2] = "Eco",
  [3] = "Away",
  [4] = "Hands",
}
local snapshot = noctalia.state.get(STATE_KEY)
local targetRevealUntil = 0
local previewTargetTemperature = nil

local function connected()
  return type(snapshot) == "table"
    and snapshot.phase == "ready"
    and snapshot.configured == true
end

local function render()
  local current = type(snapshot) == "table" and snapshot.current_temperature or nil
  local target = type(snapshot) == "table" and snapshot.target_temperature or nil
  local mode = type(snapshot) == "table" and snapshot.mode or nil
  local power = type(snapshot) == "table" and snapshot.heating_power_percent or nil
  local showingTarget = noctalia.nowMs() < targetRevealUntil
  if mode == 0 then
    power = 0
  end
  local label = if showingTarget
    then string.format("Target %.0f C", previewTargetTemperature)
    else if type(current) == "number" then string.format("%.1f C", current) else "--.- C"
  local status = if type(snapshot) == "table" then tostring(snapshot.phase or "starting") else "starting"
  local rows = {
    { key = "Current", value = if type(current) == "number" then string.format("%.1f C", current) else "Unavailable" },
    { key = "Target", value = if type(target) == "number" then string.format("%.0f C", target) else "Unavailable" },
    { key = "Mode", value = if type(mode) == "number" then (MODES[mode] or "Unknown") else status },
    { key = "Heating power", value = if type(power) == "number" then string.format("%d%%", power) else "Unavailable" },
  }
  if type(snapshot) == "table" and snapshot.phase ~= "reconnecting"
    and type(snapshot.error) == "string" and snapshot.error ~= "" then
    table.insert(rows, { key = "Status", value = snapshot.error })
  end

  barWidget.render(ui.row({ align = "center", gap = 4 }, {
    ui.glyph({
      name = mode == 0 and "power" or "thermometer",
      size = 16,
      color = mode == 0 and "on_surface_variant" or "primary",
    }),
    ui.label({ text = label }),
  }))
  barWidget.setTooltip(rows)
end

function onClick()
  noctalia.togglePanel(PANEL_ID)
end

function onRightClick()
  if connected() then
    noctalia.state.set(REQUEST_KEY, { action = "toggle" })
  end
end

function onScroll(axis, steps)
  if axis ~= "vertical" or type(steps) ~= "number" or steps == 0 or not connected() then
    return
  end
  local detents = math.max(1, math.floor(math.abs(steps) + 0.5))
  local delta = if steps < 0 then detents else -detents
  local target = previewTargetTemperature
    or (type(snapshot.target_temperature) == "number" and snapshot.target_temperature)
    or 24
  previewTargetTemperature = math.clamp(target + delta, 5, 35)
  targetRevealUntil = noctalia.nowMs() + TARGET_REVEAL_DURATION_MS
  noctalia.setUpdateInterval(TARGET_REVEAL_TICK_MS)
  render()
  noctalia.state.set(REQUEST_KEY, { action = "adjust_temperature", delta = delta })
end

function update()
  if targetRevealUntil > 0 and noctalia.nowMs() >= targetRevealUntil then
    targetRevealUntil = 0
    previewTargetTemperature = nil
    noctalia.setUpdateInterval(IDLE_UPDATE_INTERVAL_MS)
    render()
  end
end

noctalia.state.watch(STATE_KEY, function(value)
  snapshot = value
  render()
end)

render()
