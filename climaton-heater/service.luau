--!nonstrict

local STATE_KEY = "climaton-heater.state"
local REQUEST_KEY = "climaton-heater.request"
local MAX_PENDING = 16

local pluginDir = noctalia.pluginDir()
local dataDir, dataError = noctalia.pluginDataDir()
local helper = pluginDir and (pluginDir .. "/syncleo.py") or nil
local runtime = nil
local pending = {}
local sequence = 0
local lastStatus = 0

local function shellQuote(value)
  return "'" .. string.gsub(value, "'", "'\\''") .. "'"
end

local function fail(message)
  noctalia.state.set(STATE_KEY, {
    phase = "error",
    configured = false,
    error = message,
  })
end

local function send(request)
  if runtime == nil then
    if #pending < MAX_PENDING then
      table.insert(pending, request)
    else
      noctalia.notifyError("ClimatOn Heater", "The request queue is full.")
    end
    return
  end

  local files = noctalia.listDir(runtime)
  if files == nil or #files >= 64 then
    noctalia.notifyError("ClimatOn Heater", "Could not write a request to the private runtime directory.")
    return
  end

  sequence += 1
  local name = string.format("%013.0f-%06d", noctalia.nowMs(), sequence)
  local temporary = runtime .. "/" .. name .. ".pending"
  local destination = runtime .. "/" .. name .. ".json"
  local contents = noctalia.json.encode(request)
  local written, writeError = noctalia.writeFile(temporary, contents)
  if written then
    written, writeError = noctalia.renameFile(temporary, destination)
  end
  if not written then
    noctalia.removeFile(temporary)
    noctalia.notifyError("ClimatOn Heater", tostring(writeError or "Could not write the request."))
  end
end

local function handleLine(line)
  local ok, event = pcall(noctalia.json.decode, line)
  if not ok or type(event) ~= "table" then
    noctalia.log("ClimatOn Heater: received invalid helper output.")
    return
  end

  if event.kind ~= "status" or type(event.value) ~= "table" then
    return
  end

  local firstStatus = runtime == nil
  if type(event.value.runtime) == "string" then
    runtime = event.value.runtime
  end
  lastStatus = noctalia.nowMs()
  noctalia.state.set(STATE_KEY, event.value)

  if firstStatus and runtime ~= nil then
    for _, request in ipairs(pending) do
      send(request)
    end
    table.clear(pending)
  end
end

noctalia.state.set(STATE_KEY, { phase = "starting", configured = false })

if type(dataDir) ~= "string" or dataDir == "" then
  fail("Could not locate the plugin data directory: " .. tostring(dataError))
elseif type(pluginDir) ~= "string" or pluginDir == "" or helper == nil then
  fail("Could not locate the plugin directory.")
elseif not noctalia.commandExists("python3") then
  fail("Python 3 is required.")
else
  local command = "exec python3 -B -u " .. shellQuote(helper) .. " --watch --data " .. shellQuote(dataDir)
  local started = noctalia.runStream(command, handleLine)
  if not started then
    fail("Could not start the Syncleo helper.")
  end
end

noctalia.state.watch(REQUEST_KEY, function(request)
  if type(request) == "table" and type(request.action) == "string" then
    send(request)
    noctalia.state.set(REQUEST_KEY, nil)
  end
end)

function onIpc(event, payload)
  if event ~= "request" or type(payload) ~= "string" then
    return
  end
  local ok, request = pcall(noctalia.json.decode, payload)
  if ok and type(request) == "table" and type(request.action) == "string" then
    send(request)
  end
end

noctalia.setUpdateInterval(5000)

function update()
  if lastStatus > 0 and noctalia.nowMs() - lastStatus > 45000 then
    local state = noctalia.state.get(STATE_KEY) or {}
    state.phase = "error"
    state.error = "The Syncleo helper stopped reporting status. Reload the plugin to reconnect."
    noctalia.state.set(STATE_KEY, state)
    lastStatus = 0
  end
end
