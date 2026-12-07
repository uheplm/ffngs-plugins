--!nonstrict

local STATE_KEY = "climaton-heater.state"
local REQUEST_KEY = "climaton-heater.request"
local SETTINGS_PANEL = "ffngs/climaton-heater:settings"
local snapshot = noctalia.state.get(STATE_KEY)
local selectedTemperature = nil
local draggingTemperature = false
local pendingTemperature = nil

local MODES = {
  { label = "Off", value = 0, glyph = "power" },
  { label = "Comfort", value = 1, glyph = "sun" },
  { label = "Eco", value = 2, glyph = "leaf" },
  { label = "Away", value = 3, glyph = "moon" },
  { label = "Hands", value = 4, glyph = "hand-stop" },
}

local function request(action, fields)
  local value = fields or {}
  value.action = action
  noctalia.state.set(REQUEST_KEY, value)
end

local function ready()
  return type(snapshot) == "table"
    and snapshot.configured == true
    and snapshot.phase == "ready"
    and snapshot.busy ~= true
end

local function render()
  local phase = type(snapshot) == "table" and snapshot.phase or "starting"
  local reconnectSeconds = type(snapshot) == "table" and tonumber(snapshot.reconnect_in) or 0
  local controlsEnabled = ready()
  local statusText = if phase == "reconnecting" then string.format("Reconnecting... (%ds)", math.max(0, reconnectSeconds))
    elseif phase == "ready" then "Connected"
    elseif phase == "connecting" then "Connecting"
    elseif phase == "unconfigured" then "Not configured"
    elseif phase == "error" then "Connection error"
    else "Starting"
  local current = type(snapshot) == "table" and snapshot.current_temperature or nil
  local target = selectedTemperature
  if target == nil then
    target = if type(snapshot) == "table" and type(snapshot.target_temperature) == "number"
      then snapshot.target_temperature
      else 24
  end

  local children = {
    ui.row({ align = "center", gap = 8 }, {
      ui.glyph({ name = "thermometer", size = 22, color = "primary" }),
      ui.label({ text = "ClimatOn Heater", fontSize = 18, fontWeight = "bold", flexGrow = 1 }),
      ui.button({
        glyph = "settings",
        tooltip = "Connection settings",
        variant = "ghost",
        onClick = function()
          noctalia.togglePanel(SETTINGS_PANEL)
        end,
      }),
    }),
    ui.label({
      text = statusText,
      color = if phase == "error" then "error" else "on_surface_variant",
      textAlign = "center",
    }),
  }

  if phase ~= "reconnecting" and type(snapshot) == "table" and type(snapshot.error) == "string" and snapshot.error ~= "" then
    table.insert(children, ui.label({
      text = snapshot.error,
      color = "error",
      maxLines = 3,
      textAlign = "center",
    }))
  end
  if phase ~= "reconnecting" and type(snapshot) == "table" and type(snapshot.poll_error) == "string" and snapshot.poll_error ~= "" then
    table.insert(children, ui.label({
      text = snapshot.poll_error,
      color = "on_surface_variant",
      maxLines = 2,
      textAlign = "center",
    }))
  end

  table.insert(children, ui.label({
    text = string.format("%.0f C", target),
    fontSize = 48,
    fontWeight = "bold",
    color = if controlsEnabled then "on_surface" else "on_surface_variant",
    textAlign = "center",
  }))
  if pendingTemperature ~= nil and phase ~= "reconnecting" then
    table.insert(children, ui.label({
      text = "Waiting for heater",
      color = "on_surface_variant",
      textAlign = "center",
    }))
  end
  table.insert(children, ui.row({ align = "center", gap = 6 }, {
    ui.glyph({ name = "thermometer", size = 16, color = "on_surface_variant" }),
    ui.label({
      text = if type(current) == "number" then string.format("Current %.1f C", current) else "Current --.- C",
      color = "on_surface_variant",
    }),
  }))
  local power = type(snapshot) == "table" and snapshot.heating_power_percent or nil
  if type(snapshot) == "table" and snapshot.mode == 0 then
    power = 0
  end
  local powerLevel = if type(power) == "number" then math.floor(power / 10) else 0
  local powerBars = {}
  for index = 1, 10 do
    table.insert(powerBars, ui.label({
      text = "|",
      color = if index <= powerLevel then "primary" else "on_surface_variant",
      fontSize = 20,
      fontWeight = "bold",
    }))
  end
  table.insert(children, ui.row({ align = "center", gap = 8 }, {
    ui.label({ text = "Heating power", color = "on_surface_variant", flexGrow = 1 }),
    ui.label({
      text = if type(power) == "number" then string.format("%d%%", power) else "Unavailable",
      color = "on_surface_variant",
    }),
  }))
  table.insert(children, ui.row({ align = "center", gap = 3, justify = "center" }, powerBars))
  table.insert(children, ui.slider({
    key = "target-temperature",
    min = 5,
    max = 35,
    step = 1,
    value = target,
    controlSize = "md",
    enabled = controlsEnabled,
    onChange = function(value)
      local number = tonumber(value)
      if number ~= nil then
        selectedTemperature = math.clamp(number, 5, 35)
        draggingTemperature = true
        render()
      end
    end,
    onDragEnd = function()
      draggingTemperature = false
      if selectedTemperature ~= nil then
        pendingTemperature = math.floor(selectedTemperature + 0.5)
        request("set_temperature", { temperature = pendingTemperature })
      end
    end,
  }))

  table.insert(children, ui.label({
    text = "Heating mode",
    fontWeight = "semibold",
    color = if controlsEnabled then "on_surface" else "on_surface_variant",
    textAlign = "center",
  }))
  local modeTiles = {}
  for _, mode in ipairs(MODES) do
    local selected = type(snapshot) == "table" and snapshot.mode == mode.value
    local modeValue = mode.value
    table.insert(modeTiles, ui.column({
      key = "mode-" .. tostring(modeValue),
      width = 68,
      gap = 5,
      align = "center",
      onClick = function()
        if controlsEnabled then
          request("set_mode", { mode = modeValue })
        end
      end,
    }, {
      ui.column({
        width = 48,
        height = 48,
        radius = 24,
        fill = if controlsEnabled and selected then "primary" else "surface_container_high",
        border = if controlsEnabled and selected then "primary" else "outline_variant",
        borderWidth = if controlsEnabled and selected then 2 else 1,
        align = "center",
        justify = "center",
      }, {
        ui.glyph({
          name = mode.glyph,
          size = 20,
          color = if controlsEnabled and selected then "on_primary" else "on_surface_variant",
        }),
      }),
      ui.label({
        text = mode.label,
        fontSize = 11,
        fontWeight = if controlsEnabled and selected then "semibold" else "normal",
        color = if controlsEnabled and selected then "primary" else "on_surface_variant",
        textAlign = "center",
      }),
    }))
  end
  table.insert(children, ui.row({ gap = 4, align = "center", justify = "center" }, modeTiles))

  panel.render(ui.column({ gap = 10, padding = 14 }, children))
end

function onOpen(_context)
  snapshot = noctalia.state.get(STATE_KEY)
  selectedTemperature = type(snapshot) == "table" and snapshot.target_temperature or nil
  draggingTemperature = false
  pendingTemperature = nil
  render()
  if type(snapshot) == "table" and snapshot.configured == true then
    request("refresh")
  end
end

noctalia.state.watch(STATE_KEY, function(value)
  if type(value) ~= "table" then
    return
  end
  snapshot = value
  if value.phase == "error" then
    pendingTemperature = nil
    if type(value.target_temperature) == "number" and not draggingTemperature then
      selectedTemperature = value.target_temperature
    end
  end
  if type(value.target_temperature) == "number" then
    if pendingTemperature == nil or value.target_temperature == pendingTemperature then
      if not draggingTemperature then
        selectedTemperature = value.target_temperature
      end
      if value.target_temperature == pendingTemperature then
        pendingTemperature = nil
      end
    end
  end
  render()
end)

render()
