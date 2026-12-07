--!nonstrict

local STATE_KEY = "climaton-heater.state"
local REQUEST_KEY = "climaton-heater.request"
local snapshot = noctalia.state.get(STATE_KEY)
local host = ""
local port = "41122"
local publicKey = ""
local token = ""
local tokenInputRevision = 0
local connectionInputRevision = 0
local connectionFieldsTouched = false
local discoveryRevision = type(snapshot) == "table" and tonumber(snapshot.discovery_revision) or 0
local autoFillNextDiscovery = false

local function request(action, fields)
  local value = fields or {}
  value.action = action
  noctalia.state.set(REQUEST_KEY, value)
end

local function fillFromDevice(device)
  host = device.host
  port = tostring(device.port)
  publicKey = device.public_key
  connectionInputRevision += 1
  connectionFieldsTouched = true
end

local function render()
  local children = {
    ui.row({ align = "center", gap = 8 }, {
      ui.glyph({ name = "settings", size = 20, color = "primary" }),
      ui.label({ text = "Connection settings", fontSize = 18, fontWeight = "bold" }),
    }),
  }
  local phase = type(snapshot) == "table" and snapshot.phase or "starting"
  local reconnectSeconds = type(snapshot) == "table" and tonumber(snapshot.reconnect_in) or 0
  local statusText = if phase == "reconnecting" then string.format("Reconnecting... (%ds)", math.max(0, reconnectSeconds))
    elseif phase == "ready" then "Connected"
    elseif phase == "connecting" then "Connecting"
    elseif phase == "unconfigured" then "Not configured"
    elseif phase == "error" then "Connection error"
    else "Starting"
  table.insert(children, ui.label({
    text = statusText,
    color = if phase == "error" then "error" else "on_surface_variant",
  }))

  if phase ~= "reconnecting" and type(snapshot) == "table" and type(snapshot.error) == "string" and snapshot.error ~= "" then
    table.insert(children, ui.label({
      text = snapshot.error,
      color = "error",
      maxLines = 3,
    }))
  end

  table.insert(children, ui.separator({ spacing = 4 }))
  table.insert(children, ui.label({ text = "Connection", fontWeight = "bold" }))
  table.insert(children, ui.label({
    text = if type(snapshot) == "table" and snapshot.configured == true
      then "Connection and token are saved in plugin data. Leave the token blank to keep it, or enter a new token to replace it."
      else "Discover fills the local IPv4 address, port, and public key. Enter the 32-character ClimatOn device token separately.",
    color = "on_surface_variant",
    maxLines = 3,
  }))
  table.insert(children, ui.button({
    text = if type(snapshot) == "table" and snapshot.discovering == true then "Searching..." else "Discover heater",
    variant = "secondary",
    enabled = not (type(snapshot) == "table" and snapshot.discovering == true),
    onClick = function()
      autoFillNextDiscovery = true
      request("discover")
    end,
  }))
  if type(snapshot) == "table" and (tonumber(snapshot.discovery_revision) or 0) > 0 then
    local devices = if type(snapshot.discovered_devices) == "table" then snapshot.discovered_devices else {}
    if #devices == 1 then
      table.insert(children, ui.label({
        text = "Found " .. tostring(devices[1].name) .. " at " .. tostring(devices[1].host) .. ":" .. tostring(devices[1].port),
        color = "on_surface_variant",
        maxLines = 1,
      }))
    elseif #devices > 1 then
      table.insert(children, ui.label({
        text = "More than one compatible heater was found. Choose which one to use:",
        color = "on_surface_variant",
        maxLines = 2,
      }))
      for index, device in ipairs(devices) do
        local candidate = device
        table.insert(children, ui.row({ gap = 8, align = "center" }, {
          ui.label({
            text = tostring(candidate.name) .. " (" .. tostring(candidate.host) .. ":" .. tostring(candidate.port) .. ")",
            flexGrow = 1,
            maxLines = 1,
          }),
          ui.button({
            key = "use-discovered-device-" .. tostring(index),
            text = "Use",
            controlSize = "sm",
            onClick = function()
              fillFromDevice(candidate)
              render()
            end,
          }),
        }))
      end
    end
    if type(snapshot.discovery_error) == "string" and snapshot.discovery_error ~= "" then
      table.insert(children, ui.label({
        text = snapshot.discovery_error,
        color = "error",
        maxLines = 2,
      }))
    end
  end
  table.insert(children, ui.input({
    key = "heater-host-" .. tostring(connectionInputRevision),
    value = host,
    placeholder = "Device IPv4 address",
    controlSize = "sm",
    onChange = function(value)
      host = value
      connectionFieldsTouched = true
    end,
  }))
  table.insert(children, ui.input({
    key = "heater-port-" .. tostring(connectionInputRevision),
    value = port,
    placeholder = "UDP port (default 41122)",
    controlSize = "sm",
    onChange = function(value)
      port = value
      connectionFieldsTouched = true
    end,
  }))
  table.insert(children, ui.input({
    key = "heater-public-key-" .. tostring(connectionInputRevision),
    value = publicKey,
    placeholder = "Device public key (64 hex characters)",
    controlSize = "sm",
    onChange = function(value)
      publicKey = value
      connectionFieldsTouched = true
    end,
  }))
  table.insert(children, ui.input({
    key = "heater-token-" .. tostring(tokenInputRevision),
    value = token,
    placeholder = if type(snapshot) == "table" and snapshot.configured == true
      then "Saved token; leave blank to keep"
      else "ClimatOn device token (32 hex characters)",
    password = true,
    controlSize = "sm",
    onChange = function(value)
      token = value
    end,
  }))
  table.insert(children, ui.row({ gap = 8, align = "center" }, {
    ui.button({
      text = "Save and connect",
      variant = "primary",
      enabled = not (type(snapshot) == "table" and snapshot.busy == true),
      onClick = function()
        request("configure", {
          host = host,
          port = port,
          public_key = publicKey,
          token = token,
        })
        token = ""
        tokenInputRevision += 1
        render()
      end,
    }),
    ui.button({
      text = "Forget credentials",
      variant = "destructive",
      enabled = type(snapshot) == "table" and snapshot.configured == true,
      onClick = function()
        request("forget")
      end,
    }),
  }))

  panel.render(ui.column({ gap = 10, padding = 14 }, children))
end

function onOpen(_context)
  snapshot = noctalia.state.get(STATE_KEY)
  connectionInputRevision += 1
  discoveryRevision = type(snapshot) == "table" and tonumber(snapshot.discovery_revision) or 0
  autoFillNextDiscovery = false
  host = type(snapshot) == "table" and tostring(snapshot.host or "") or ""
  port = type(snapshot) == "table" and tostring(snapshot.port or 41122) or "41122"
  publicKey = type(snapshot) == "table" and tostring(snapshot.public_key or "") or ""
  token = ""
  tokenInputRevision += 1
  connectionFieldsTouched = false
  render()
  if type(snapshot) == "table" and snapshot.configured == true then
    request("refresh")
  else
    autoFillNextDiscovery = true
    request("discover")
  end
end

noctalia.state.watch(STATE_KEY, function(value)
  if type(value) ~= "table" then
    return
  end
  snapshot = value
  local nextRevision = tonumber(value.discovery_revision) or discoveryRevision
  if nextRevision > discoveryRevision then
    discoveryRevision = nextRevision
    if autoFillNextDiscovery then
      autoFillNextDiscovery = false
      local devices = value.discovered_devices
      if type(devices) == "table" and #devices == 1 then
        fillFromDevice(devices[1])
      end
    end
  end
  if not connectionFieldsTouched then
    if type(value.host) == "string" then
      host = value.host
    end
    if type(value.port) == "number" then
      port = tostring(value.port)
    end
    if type(value.public_key) == "string" then
      publicKey = value.public_key
    end
  end
  render()
end)

render()
