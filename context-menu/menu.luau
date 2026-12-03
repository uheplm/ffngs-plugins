--!nonstrict

local SETTINGS_PANEL_ID = "ffngs/context-menu:settings"
-- Keep synchronized with [[panel]].width in plugin.toml; panel scripts cannot read it.
local PANEL_WIDTH = 360
-- Noctalia reserves 14 px on each side before laying out panel.render content.
local PANEL_INSET = 14
local SCROLLBAR_WIDTH = 8
local dataStore = require("./lib/data.luau")
local keys = require("./lib/keys.luau")

local data = dataStore.default()
local menuId = ""
local menu = nil
local selectedIndex = 1
local navigation = {}
local dynamicLabels = {}
local pendingLabels = {}
local dynamicErrors = {}
local sliderValues = {}
local toggleStates = {}
local pendingToggles = {}
local inlineDmenuSelection = {}
local dynamicRevision = 0
local dynamicLists = {}
local pendingDmenus = {}
local dmenuErrors = {}
local generation = 0
local panelOpen = false
local loadError = nil
local openDmenuList

local function currentItems()
    local items = menu and menu.items or {}
    for _, index in ipairs(navigation) do
        local parent = items[index]
        if parent == nil then return {} end
        if parent.type == "submenu" then
            items = parent.children or {}
        elseif parent.type == "dmenu_list" then
            local choices = dynamicLists[parent.id]
            if choices == nil then return {} end
            items = choices.items
        else
            return {}
        end
    end
    return items
end

local function currentParent()
    local items = menu and menu.items or {}
    local parent = nil
    for _, index in ipairs(navigation) do
        parent = items[index]
        if parent == nil then return nil end
        if parent.type == "submenu" then
            items = parent.children or {}
        elseif parent.type == "dmenu_list" then
            local choices = dynamicLists[parent.id]
            items = choices and choices.items or {}
        else
            return nil
        end
    end
    return parent
end

local function activeLayout()
    local parent = currentParent()
    local choices = parent and dynamicLists[parent.id]
    return choices and choices.layout or {}
end

local function labelKey(item, field)
    return menuId .. ":" .. tostring(item.id) .. ":" .. field
end

local function hasExpansion(text)
    return string.find(text, "%$%(") ~= nil
end

local function shellQuote(text)
    return "'" .. string.gsub(text, "'", "'\\''") .. "'"
end

local function commandSubstitutionEnd(text, opening)
    local frames = {}
    local quote = nil
    local index = opening + 2
    while index <= #text do
        local char = string.sub(text, index, index)
        local nextChar = string.sub(text, index + 1, index + 1)
        if quote == "'" then
            if char == "'" then quote = nil end
        elseif quote == '"' then
            if char == "\\" then
                index += 1
            elseif char == '"' then
                quote = nil
            elseif char == "$" and nextChar == "(" then
                table.insert(frames, "double")
                quote = nil
                index += 1
            end
        elseif char == "\\" then
            index += 1
        elseif char == "'" or char == '"' then
            quote = char
        elseif char == "$" and nextChar == "(" then
            table.insert(frames, "plain")
            index += 1
        elseif char == "(" then
            table.insert(frames, "group")
        elseif char == ")" then
            if #frames == 0 then return index end
            local frame = table.remove(frames)
            quote = frame == "double" and '"' or nil
        end
        index += 1
    end
    return nil
end

local function labelScript(template)
    local parts = { "printf '%s' " }
    local cursor = 1
    while true do
        local first, last = string.find(template, "%$%(", cursor)
        if first == nil then
            table.insert(parts, shellQuote(string.sub(template, cursor)))
            break
        end
        local closing = commandSubstitutionEnd(template, first)
        if closing == nil then
            table.insert(parts, shellQuote(string.sub(template, cursor)))
            break
        end
        table.insert(parts, shellQuote(string.sub(template, cursor, first - 1)))
        table.insert(parts, '"' .. string.sub(template, first, closing) .. '"')
        cursor = closing + 1
    end
    return table.concat(parts, " ")
end

local function dynamicValue(item, field, template)
    if not hasExpansion(template) then return template, true end
    local key = labelKey(item, field)
    if dynamicErrors[key] ~= nil then return nil, false, dynamicErrors[key] end
    if dynamicLabels[key] ~= nil then return dynamicLabels[key], true end
    if pendingLabels[key] then return nil, false end

    pendingLabels[key] = true
    local script = labelScript(template)
    local requestedGeneration = generation
    local requestedMenu = menuId
    local requestedRevision = dynamicRevision
    local started = noctalia.runAsync({
        "bash", "--noprofile", "--norc", "-c", script,
    }, function(result)
        if requestedGeneration ~= generation or requestedMenu ~= menuId
            or requestedRevision ~= dynamicRevision then
            return
        end
        pendingLabels[key] = nil
        if result.exitCode == 0 then
            dynamicLabels[key] = string.sub(
                string.gsub(result.stdout or "", "[\r\n]+$", ""), 1, 1000)
        else
            local detail = result.stderr ~= "" and result.stderr
                or `exit status {tostring(result.exitCode)}`
            dynamicErrors[key] = detail
            noctalia.log(`[context-menu] dynamic {field} command failed: {detail}`)
        end
        if panelOpen then render() end
    end, 5000)
    if not started then
        pendingLabels[key] = nil
        dynamicErrors[key] = "could not start Bash"
        noctalia.log(`[context-menu] could not start Bash for dynamic {field}`)
    end
    return nil, false
end

local function dynamicLabel(item)
    local template = item.label or ""
    local value, ready = dynamicValue(item, "label", template)
    return ready and value or template
end

local function dynamicGlyph(item)
    local template = item.glyph or ""
    local value, ready = dynamicValue(item, "glyph", template)
    if not ready then return "" end
    if #value > 80 then
        local key = labelKey(item, "glyph")
        local detail = "resolved glyph name exceeds 80 characters"
        if dynamicErrors[key] == nil then
            dynamicErrors[key] = detail
            noctalia.log(`[context-menu] {detail}: {tostring(value)}`)
        end
        return ""
    end
    return value
end

local function sliderInitialValue(item, minimum, maximum)
    local template = item.initialValue
    if template == nil or template == "" then return minimum end
    if type(template) == "number" then
        return math.clamp(template, minimum, maximum)
    end
    local value, ready, err = dynamicValue(item, "initialValue", template)
    if not ready then return minimum, err end
    local number = tonumber(value)
    if number == nil then
        local key = labelKey(item, "initialValue")
        local detail = "slider initial value did not resolve to a number"
        if dynamicErrors[key] == nil then
            dynamicErrors[key] = detail
            noctalia.log(`[context-menu] {detail}: {tostring(value)}`)
        end
        return minimum, dynamicErrors[key]
    end
    return math.clamp(number, minimum, maximum)
end

local function toggleState(item)
    local key = labelKey(item, "toggle")
    if toggleStates[key] ~= nil then return toggleStates[key], true end

    local source = item.initialState
    if source == nil or source == "" then return false, true end
    if type(source) == "boolean" then return source, true end

    local value, ready, err = dynamicValue(item, "initialState", source)
    if not ready then return false, false, err end
    local normalized = string.lower(string.match(value, "^%s*(.-)%s*$") or "")
    local parsed = ({
        ["true"] = true, ["1"] = true, ["yes"] = true,
        ["on"] = true, ["enabled"] = true,
        ["false"] = false, ["0"] = false, ["no"] = false,
        ["off"] = false, ["disabled"] = false,
    })[normalized]
    if parsed == nil then
        local stateKey = labelKey(item, "initialState")
        local detail = "toggle initial state did not resolve to true or false"
        if dynamicErrors[stateKey] == nil then
            dynamicErrors[stateKey] = detail
            noctalia.log(`[context-menu] {detail}: {tostring(value)}`)
        end
        return false, false, dynamicErrors[stateKey]
    end
    return parsed, true
end

local function localImagePath(source)
    if string.sub(source, 1, 7) ~= "file://" then return source end
    local path = string.sub(source, 8)
    if string.sub(path, 1, 1) ~= "/" then return source end
    local decoded = string.gsub(path, "%%(%x%x)", function(hex)
        return string.char(tonumber(hex, 16))
    end)
    return decoded
end

local function shortcutMatches(item, chord)
    local itemKey = keys.normalize(item.shortcut)
    local pressedKey = keys.normalize(chord)
    return itemKey ~= nil and itemKey == pressedKey
end

local function findShortcut(items, chord)
    for index, item in ipairs(items or {}) do
        if item.type == "button" and shortcutMatches(item, chord) then
            return item, index
        elseif item.type == "row" then
            for _, button in ipairs(item.children or {}) do
                if shortcutMatches(button, chord) then return button, index end
            end
        end
    end
    return nil
end

local function isSelectable(item)
    return item ~= nil and item.type ~= "separator"
        and item.type ~= "image" and item.type ~= "label"
end

local function normalizeSelectedIndex(items, index)
    if #items == 0 then return 1 end
    local candidate = math.clamp(index, 1, #items)
    if isSelectable(items[candidate]) then return candidate end
    for nextIndex = candidate + 1, #items do
        if isSelectable(items[nextIndex]) then return nextIndex end
    end
    for previousIndex = candidate - 1, 1, -1 do
        if isSelectable(items[previousIndex]) then return previousIndex end
    end
    return candidate
end

local function moveSelection(items, direction, steps)
    local index = selectedIndex
    local previouslySelected = items[index]
    for _ = 1, steps do
        local candidate = index + direction
        while candidate >= 1 and candidate <= #items and not isSelectable(items[candidate]) do
            candidate += direction
        end
        if candidate < 1 or candidate > #items then break end
        index = candidate
    end
    selectedIndex = index
    if previouslySelected and previouslySelected.type == "dmenu_list" then
        inlineDmenuSelection[previouslySelected.id] = nil
    end
end

local function runCommand(command, afterClick, refreshDelay, startError, onRefresh)
    local refreshPanel = afterClick == "refresh"
    if not refreshPanel then panel.close() end
    local started = noctalia.runAsync({
        "bash", "--noprofile", "--norc", "-c", command,
    }, function(result)
        if result.timedOut or result.exitCode ~= 0 then
            local detail = result.stderr ~= "" and result.stderr
                or result.stdout ~= "" and result.stdout
                or `exit status {tostring(result.exitCode)}`
            noctalia.notifyError("Context Menu", detail)
        end
        if refreshPanel and panelOpen then
            local function updatePanel()
                if not panelOpen then return end
                dynamicRevision += 1
                dynamicLabels = {}
                pendingLabels = {}
                dynamicErrors = {}
                render()
                if onRefresh and panelOpen then onRefresh() end
            end
            local delay = refreshDelay or 500
            if delay == 0 then
                updatePanel()
            else
                local startedDelay = noctalia.runAsync({
                    "bash", "--noprofile", "--norc", "-c",
                    "sleep " .. tostring(delay / 1000),
                }, function(delayResult)
                    if delayResult.timedOut or delayResult.exitCode ~= 0 then
                        local detail = delayResult.stderr ~= "" and delayResult.stderr
                            or `exit status {tostring(delayResult.exitCode)}`
                        noctalia.notifyError("Context Menu", detail)
                        return
                    end
                    updatePanel()
                end, delay + 2000)
                if not startedDelay then
                    noctalia.notifyError("Context Menu", "Could not schedule the panel update.")
                end
            end
        end
    end, 30000)
    if not started then
        noctalia.notifyError("Context Menu", startError)
    end
end

local function runButton(item)
    if type(item.command) ~= "string" or item.command == "" then
        noctalia.notifyError("Context Menu", "This button has no command.")
        return
    end
    runCommand(
        item.command, item.afterClick, item.refreshDelay,
        "Could not start the button command."
    )
end

local function runSlider(item, value)
    if type(item.command) ~= "string" or item.command == "" then
        noctalia.notifyError("Context Menu", "This slider has no command.")
        return
    end
    local precision = math.clamp(item.precision or 0, 0, 6)
    local formatted = string.format("%." .. tostring(precision) .. "f", value)
    formatted = string.gsub(formatted, ",", ".")
    local command = string.gsub(item.command, "{value}", formatted)
    local started = noctalia.runAsync({
        "bash", "--noprofile", "--norc", "-c", command,
    }, function(result)
        if result.timedOut or result.exitCode ~= 0 then
            local detail = result.stderr ~= "" and result.stderr
                or result.stdout ~= "" and result.stdout
                or `exit status {tostring(result.exitCode)}`
            noctalia.notifyError("Context Menu", detail)
        end
    end, 30000)
    if not started then
        noctalia.notifyError("Context Menu", "Could not start the slider command.")
    end
end

local function runToggle(item, enabled, previousState)
    local key = labelKey(item, "toggle")
    toggleStates[key] = enabled
    local command = enabled and item.onEnable or item.onDisable
    if type(command) ~= "string" or command == "" then
        render()
        return
    end

    pendingToggles[key] = true
    local requestedGeneration = generation
    local requestedMenu = menuId
    render()
    local started = noctalia.runAsync({
        "bash", "--noprofile", "--norc", "-c", command,
    }, function(result)
        if result.timedOut or result.exitCode ~= 0 then
            local detail = (result.stderr or "") ~= "" and result.stderr
                or (result.stdout or "") ~= "" and result.stdout
                or `exit status {tostring(result.exitCode)}`
            noctalia.notifyError("Context Menu", detail)
        end
        if requestedGeneration ~= generation or requestedMenu ~= menuId then return end

        pendingToggles[key] = nil
        local initialState = item.initialState
        if type(initialState) == "string" and hasExpansion(initialState) then
            toggleStates[key] = nil
            local stateKey = labelKey(item, "initialState")
            dynamicLabels[stateKey] = nil
            pendingLabels[stateKey] = nil
            dynamicErrors[stateKey] = nil
        elseif not result.timedOut and result.exitCode == 0 then
            toggleStates[key] = enabled
        else
            toggleStates[key] = previousState
        end
        render()
    end, 30000)
    if not started then
        pendingToggles[key] = nil
        toggleStates[key] = previousState
        noctalia.notifyError("Context Menu", "Could not start the toggle command.")
        render()
    end
end

local function runDmenuChoice(item)
    if type(item.handler) ~= "string" or item.handler == "" then
        noctalia.notifyError("Context Menu", "This dmenu list has no selection handler.")
        return
    end
    local script = table.concat({
        "DMENU_LABEL=", shellQuote(item.label or ""), "\n",
        "DMENU_VALUE=", shellQuote(item.value or item.label or ""), "\n",
        "export DMENU_LABEL DMENU_VALUE\n",
        item.handler,
    })
    local onRefresh
    if item.inlineList ~= nil then
        onRefresh = function()
            inlineDmenuSelection[item.inlineList.id] = nil
            openDmenuList(item.inlineList)
        end
    end
    runCommand(
        script, item.afterClick, item.refreshDelay,
        "Could not start the dmenu handler.", onRefresh
    )
end

local function samePath(left, right)
    if #left ~= #right then return false end
    for index, value in ipairs(left) do
        if value ~= right[index] then return false end
    end
    return true
end

openDmenuList = function(item)
    if pendingDmenus[item.id] then return end
    pendingDmenus[item.id] = true
    dmenuErrors[item.id] = nil
    if item.displayMode == "inline" then
        dynamicLists[item.id] = nil
        inlineDmenuSelection[item.id] = nil
    end

    local requestedPath = {}
    for _, index in ipairs(navigation) do
        table.insert(requestedPath, index)
    end
    local requestedIndex = selectedIndex
    local requestedGeneration = generation
    local requestedMenu = menuId
    render()

    local started = noctalia.runAsync({
        "bash", "--noprofile", "--norc", "-c", item.source,
    }, function(result)
        if requestedGeneration ~= generation or requestedMenu ~= menuId then
            return
        end
        pendingDmenus[item.id] = nil
        if result.timedOut or result.exitCode ~= 0 then
            local stderr = result.stderr or ""
            local stdout = result.stdout or ""
            local detail = stderr ~= "" and stderr
                or stdout ~= "" and stdout
                or `exit status {tostring(result.exitCode)}`
            dmenuErrors[item.id] = detail
            noctalia.notifyError("Context Menu", detail)
            render()
            return
        end

        local decoded, output = pcall(noctalia.json.decode, result.stdout or "")
        if not decoded then
            local detail = "Dmenu source returned invalid JSON: " .. tostring(output)
            dmenuErrors[item.id] = detail
            noctalia.notifyError("Context Menu", detail)
            render()
            return
        end
        local valid, validationError = dataStore.validateDmenuOutput(output)
        if not valid then
            local detail = "Invalid dmenu output: " .. validationError
            dmenuErrors[item.id] = detail
            noctalia.notifyError("Context Menu", detail)
            render()
            return
        end

        local layout = output.layout or {}
        local choices = {}
        for index, choice in ipairs(output.items) do
            table.insert(choices, {
                id = item.id .. "-choice-" .. tostring(index),
                type = "dmenu_choice",
                label = choice.label,
                value = choice.value or choice.label,
                glyph = choice.glyph or "",
                color = choice.color,
                background = choice.background ~= nil and choice.background ~= ""
                    and choice.background or layout.itemBackground,
                handler = item.command,
                afterClick = item.afterClick,
                refreshDelay = item.refreshDelay,
                inlineList = item.displayMode == "inline" and item or nil,
                fontSize = item.fontSize,
                fontWeight = item.fontWeight,
                textAlign = item.textAlign,
            })
        end
        dynamicLists[item.id] = { items = choices, layout = layout }
        if samePath(requestedPath, navigation) and selectedIndex == requestedIndex then
            if item.displayMode == "inline" then
                inlineDmenuSelection[item.id] = #choices > 0 and 1 or nil
            else
                table.insert(navigation, requestedIndex)
                selectedIndex = 1
            end
        end
        render()
    end, 10000)
    if not started then
        pendingDmenus[item.id] = nil
        dmenuErrors[item.id] = "Could not start the dmenu source command."
        noctalia.notifyError("Context Menu", dmenuErrors[item.id])
        render()
    end
end

local function activate(item)
    if item == nil then return end
    if item.type == "submenu" then
        table.insert(navigation, selectedIndex)
        selectedIndex = 1
        render()
    elseif item.type == "dmenu_list" then
        openDmenuList(item)
    elseif item.type == "dmenu_choice" then
        runDmenuChoice(item)
    elseif item.type == "button" then
        runButton(item)
    elseif item.type == "toggle" then
        local state, ready = toggleState(item)
        local key = labelKey(item, "toggle")
        if ready and not pendingToggles[key] then
            runToggle(item, not state, state)
        end
    end
end

local function itemColor(item)
    return type(item.color) == "string" and item.color ~= ""
        and item.color or "on_surface"
end

local function itemFill(item, selected)
    if selected then
        if item.type == "dmenu_choice"
            and type(item.background) == "string" and item.background ~= "" then
            return item.background
        end
        return "primary/0.18"
    end
    if type(item.background) == "string" and item.background ~= "" then
        return item.background
    end
    return nil
end

local function shortcutHint(item)
    return keys.display(item.shortcut)
end

local function renderRow(item, index, availableWidth)
    if item.type == "separator" then
        return ui.separator({
            key = "item-" .. tostring(item.id),
            thickness = 1,
            spacing = 4,
            color = "on_surface/0.12",
            orientation = "horizontal",
        })
    end
    local selected = index == selectedIndex and isSelectable(item)
    local color = itemColor(item)
    if item.type == "image" then
        local source, ready, err = dynamicValue(item, "source", item.source or "")
        local paddingH = item.paddingH or 0
        local paddingV = item.paddingV or 0
        local imageHeight = item.height or 160
        -- Fixed-width images otherwise stop at the reserved scrollbar gutter.
        local imageRowWidth = availableWidth + SCROLLBAR_WIDTH
        local imageChild
        if err ~= nil then
            imageChild = ui.label({
                text = "Image source failed: " .. tostring(err),
                color = "error",
                maxLines = 2,
            })
        elseif not ready or source == "" then
            imageChild = ui.box({
                width = math.max(1, imageRowWidth - paddingH * 2),
                height = imageHeight,
                radius = 8,
                fill = "surface_container_low",
            })
        else
            imageChild = ui.image({
                key = tostring(item.id) .. "-" .. source,
                path = localImagePath(source),
                width = math.max(1, imageRowWidth - paddingH * 2),
                height = imageHeight,
                fit = item.fit or "cover",
                radius = 8,
            })
        end
        return ui.row({
            key = "item-" .. tostring(item.id),
            width = imageRowWidth,
            gap = 0,
            align = "center",
            justify = "center",
            paddingH = paddingH,
            paddingV = paddingV,
            fill = itemFill(item, selected),
            radius = 8,
        }, { imageChild })
    end
    if item.type == "dmenu_list" and item.displayMode == "inline" then
        local choices = dynamicLists[item.id] and dynamicLists[item.id].items or {}
        local selectedChoiceIndex = inlineDmenuSelection[item.id]
        if selectedChoiceIndex ~= nil then
            if selectedChoiceIndex > #choices then
                selectedChoiceIndex = #choices > 0 and #choices or nil
                inlineDmenuSelection[item.id] = selectedChoiceIndex
            end
        end
        local headerChildren = {}
        local glyph = dynamicGlyph(item)
        if glyph ~= "" then
            table.insert(headerChildren, ui.glyph({
                name = glyph, size = 16, color = color,
            }))
        end
        table.insert(headerChildren, ui.label({
            text = dynamicLabel(item),
            color = color,
            fontSize = item.fontSize,
            fontWeight = item.fontWeight or "normal",
            textAlign = item.textAlign or "start",
            maxLines = 1,
            flexGrow = 1,
        }))
        table.insert(headerChildren, ui.glyph({
            name = "chevron-down", size = 14, color = "on_surface/0.55",
        }))
        local children = {
            ui.row({
                key = "item-" .. tostring(item.id),
                width = availableWidth,
                gap = 10,
                paddingH = item.paddingH == nil and 10 or item.paddingH,
                paddingV = item.paddingV == nil and 8 or item.paddingV,
                align = "center",
                radius = 8,
                fill = itemFill(item, selected),
                onClick = function()
                    selectedIndex = index
                    openDmenuList(item)
                end,
            }, headerChildren),
        }
        if pendingDmenus[item.id] then
            table.insert(children, ui.label({
                text = item.loadingLabel ~= nil and item.loadingLabel ~= ""
                    and item.loadingLabel or "Loading choices...",
                color = "on_surface_variant",
                fontSize = 11,
            }))
        elseif dmenuErrors[item.id] ~= nil then
            table.insert(children, ui.label({
                text = dmenuErrors[item.id],
                color = "error",
                fontSize = 11,
                maxLines = 2,
            }))
        end
        for choiceIndex, choice in ipairs(choices) do
            local choiceChildren = {}
            if choice.glyph and choice.glyph ~= "" then
                table.insert(choiceChildren, ui.glyph({
                    name = choice.glyph,
                    size = 16,
                    color = itemColor(choice),
                }))
            end
            table.insert(choiceChildren, ui.label({
                text = choice.label,
                color = itemColor(choice),
                fontSize = choice.fontSize,
                fontWeight = choice.fontWeight or "normal",
                textAlign = choice.textAlign or "start",
                maxLines = 1,
                flexGrow = 1,
            }))
            table.insert(children, ui.row({
                key = "inline-choice-" .. tostring(item.id) .. "-" .. tostring(choiceIndex),
                width = availableWidth,
                gap = 10,
                paddingH = (item.paddingH == nil and 10 or item.paddingH) + 10,
                paddingV = 8,
                align = "center",
                radius = 8,
                fill = itemFill(choice, choiceIndex == selectedChoiceIndex),
                onClick = function()
                    selectedIndex = index
                    inlineDmenuSelection[item.id] = choiceIndex
                    runDmenuChoice(choice)
                end,
            }, choiceChildren))
        end
        return ui.column({
            key = "inline-dmenu-" .. tostring(item.id),
            gap = 4,
            width = availableWidth,
        }, children)
    end
    if item.type == "toggle" then
        local checked, ready, stateError = toggleState(item)
        local stateKey = labelKey(item, "toggle")
        local toggleChildren = {}
        local glyph = dynamicGlyph(item)
        if glyph ~= "" then
            table.insert(toggleChildren, ui.glyph({
                name = glyph, size = 16, color = color,
            }))
        end
        table.insert(toggleChildren, ui.label({
            text = dynamicLabel(item),
            color = color,
            fontSize = item.fontSize,
            fontWeight = item.fontWeight or "normal",
            textAlign = item.textAlign or "start",
            maxLines = 1,
            flexGrow = 1,
        }))
        table.insert(toggleChildren, ui.toggle({
            key = "toggle-" .. tostring(item.id),
            checked = checked,
            enabled = ready and not pendingToggles[stateKey],
            onChange = function(value)
                runToggle(item, value == "true", checked)
            end,
        }))
        local toggleRow = ui.row({
            key = "item-" .. tostring(item.id),
            width = availableWidth,
            gap = 10,
            paddingH = item.paddingH == nil and 10 or item.paddingH,
            paddingV = item.paddingV == nil and 8 or item.paddingV,
            align = "center",
            radius = 8,
            fill = itemFill(item, selected),
        }, toggleChildren)
        if stateError ~= nil then
            return ui.column({
                key = "toggle-item-" .. tostring(item.id),
                width = availableWidth,
                gap = 2,
            }, {
                toggleRow,
                ui.label({
                    text = "Initial state failed: " .. tostring(stateError),
                    color = "error",
                    fontSize = 11,
                    maxLines = 2,
                }),
            })
        end
        return toggleRow
    end
    if item.type == "slider" then
        local minimum = item.min == nil and 0 or item.min
        local maximum = item.max == nil and 100 or item.max
        local precision = math.clamp(item.precision or 0, 0, 6)
        local step = item.step or 10 ^ -precision
        local valueKey = labelKey(item, "slider")
        local initialValue, initialError = sliderInitialValue(item, minimum, maximum)
        local value = math.clamp(
            sliderValues[valueKey] == nil and initialValue or sliderValues[valueKey],
            minimum, maximum)
        local sliderChildren = {
            ui.row({ align = "center", gap = 8 }, {
                ui.label({
                    text = dynamicLabel(item),
                    color = color,
                    fontSize = item.fontSize,
                    fontWeight = item.fontWeight or "normal",
                    textAlign = item.textAlign or "start",
                    maxLines = 1,
                    flexGrow = 1,
                }),
                ui.label({
                    text = string.gsub(
                        string.format("%." .. tostring(precision) .. "f", value),
                        ",", "."),
                    color = color,
                    fontSize = item.fontSize,
                    fontWeight = item.fontWeight or "normal",
                    textAlign = item.textAlign or "end",
                }),
            }),
            ui.slider({
                key = "slider-" .. tostring(item.id),
                min = minimum,
                max = maximum,
                step = step,
                value = value,
                controlSize = "sm",
                onChange = function(rawValue)
                    local number = tonumber(rawValue)
                    if number ~= nil then
                        sliderValues[valueKey] = math.clamp(number, minimum, maximum)
                    end
                end,
                onDragEnd = function()
                    local selectedValue = sliderValues[valueKey] or value
                    render()
                    runSlider(item, selectedValue)
                end,
            }),
        }
        if initialError ~= nil then
            table.insert(sliderChildren, ui.label({
                text = "Initial value failed: " .. tostring(initialError),
                color = "error",
                maxLines = 2,
            }))
        end
        return ui.column({
            key = "item-" .. tostring(item.id),
            gap = 4,
            width = availableWidth,
            paddingH = item.paddingH == nil and 10 or item.paddingH,
            paddingV = item.paddingV == nil and 8 or item.paddingV,
            fill = itemFill(item, selected),
            radius = 8,
        }, sliderChildren)
    end
    if item.type == "row" then
        local buttons = {}
        local rowButtons = item.children or {}
        local buttonGap = item.gap == nil and 4 or item.gap
        local configuredRowPaddingH = item.paddingH == nil
            and (item.padding == nil and 0 or item.padding)
            or item.paddingH
        local rowPaddingH = math.min(configuredRowPaddingH, availableWidth / 2)
        local rowPaddingV = item.paddingV == nil
            and (item.padding == nil and 0 or item.padding)
            or item.paddingV
        local buttonArea = math.max(
            0, availableWidth - 2 * rowPaddingH
                - math.max(0, #rowButtons - 1) * buttonGap)
        local totalFlex = 0
        for _, button in ipairs(rowButtons) do
            totalFlex += button.flex == nil and 1 or button.flex
        end
        for _, button in ipairs(rowButtons) do
            local weight = button.flex == nil and 1 or button.flex
            local buttonWidth = totalFlex > 0
                and buttonArea * weight / totalFlex
                or buttonArea / math.max(1, #rowButtons)
            local configuredButtonPadding = button.paddingH == nil
                and math.min(10, buttonWidth / 4)
                or button.paddingH
            local buttonPadding = math.min(configuredButtonPadding, buttonWidth / 2)
            local innerWidth = math.max(0, buttonWidth - buttonPadding * 2)
            local buttonLabel = dynamicLabel(button)
            local hasLabel = buttonLabel ~= ""
            local buttonChildren = {}
            local glyph = dynamicGlyph(button)
            local showGlyph = glyph ~= "" and innerWidth >= 18
            local hint = shortcutHint(button)
            local showHint = hint ~= "" and innerWidth >= 24
            local childCount = (hasLabel and 1 or 0)
                + (showGlyph and 1 or 0) + (showHint and 1 or 0)
            local childGap = childCount > 1
                and math.min(6, innerWidth / (childCount - 1))
                or 0
            local glyphWidth = showGlyph and 14 or 0
            local minimumLabelWidth = hasLabel and 24 or 0
            local hintWidth = showHint and math.min(
                24, math.max(0, innerWidth - glyphWidth
                    - childGap * (childCount - 1) - minimumLabelWidth)) or 0
            if hintWidth == 0 then
                showHint = false
                childCount = (hasLabel and 1 or 0) + (showGlyph and 1 or 0)
                childGap = childCount > 1
                    and math.min(6, innerWidth / (childCount - 1))
                    or 0
                hintWidth = 0
            end
            local labelWidth = hasLabel and math.max(
                0, innerWidth - glyphWidth - hintWidth - childGap * (childCount - 1))
                or 0
            if showGlyph then
                table.insert(buttonChildren, ui.glyph({
                    name = glyph, size = 14, color = itemColor(button),
                }))
            end
            if labelWidth > 0 then
                table.insert(buttonChildren, ui.label({
                    text = buttonLabel,
                    color = itemColor(button),
                    fontSize = button.fontSize,
                    fontWeight = button.fontWeight or "normal",
                    textAlign = button.textAlign or "start",
                    maxLines = 1,
                    maxWidth = labelWidth,
                    flexGrow = 1,
                }))
            end
            if showHint then
                table.insert(buttonChildren, ui.label({
                    text = hint, color = "on_surface/0.5", fontSize = 10,
                    maxLines = 1, maxWidth = hintWidth,
                }))
            end
            table.insert(buttons, ui.row({
                key = "button-" .. tostring(button.id),
                gap = childGap,
                paddingH = buttonPadding,
                paddingV = button.paddingV == nil and 6 or button.paddingV,
                align = "center",
                justify = button.align or (hasLabel and "start" or "center"),
                flexGrow = button.flex == nil and 1 or button.flex,
                radius = 8,
                fill = itemFill(button, false),
                onClick = function() runButton(button) end,
            }, buttonChildren))
        end
        return ui.row({
            key = "item-" .. tostring(item.id),
            gap = item.gap == nil and 4 or item.gap,
            align = "center",
            paddingH = rowPaddingH,
            paddingV = rowPaddingV,
            fill = itemFill(item, selected),
            radius = 8,
        }, buttons)
    end

    local children = {}
    local glyph = item.type == "dmenu_choice" and (item.glyph or "")
        or dynamicGlyph(item)
    if glyph ~= "" then
        table.insert(children, ui.glyph({ name = glyph, size = 16, color = color }))
    end
    local labelText = item.type == "dmenu_choice" and item.label or dynamicLabel(item)
    if labelText ~= "" then
        table.insert(children, ui.label({
            text = labelText,
            color = color,
            fontSize = item.fontSize,
            fontWeight = item.fontWeight
                or (item.type == "label" and "semibold" or "normal"),
            textAlign = item.textAlign or "start",
            maxLines = 1,
            flexGrow = 1,
        }))
    end
    local hint = shortcutHint(item)
    if hint ~= "" then
        table.insert(children, ui.label({
            text = hint, color = "on_surface/0.55", fontSize = 11,
        }))
    end
    if item.type == "submenu" or item.type == "dmenu_list" then
        table.insert(children, ui.glyph({
            name = "chevron-right", size = 14, color = "on_surface/0.55",
        }))
    end
    local interactive = item.type == "button"
        or item.type == "submenu"
        or item.type == "dmenu_list"
        or item.type == "dmenu_choice"
    return ui.row({
        key = "item-" .. tostring(item.id),
        gap = 10,
        paddingH = item.paddingH == nil and 10 or item.paddingH,
        paddingV = item.paddingV == nil
            and (item.type == "label" and 5 or 8)
            or item.paddingV,
        align = "center",
        justify = item.type == "button" and labelText == "" and "center" or "start",
        radius = 8,
        fill = itemFill(item, selected),
        onClick = interactive and function()
            selectedIndex = index
            activate(item)
        end or nil,
    }, children)
end

local function estimatedTextHeight(item, minimum, defaultPaddingV)
    local paddingV = item.paddingV == nil and defaultPaddingV or item.paddingV
    return math.max(minimum, (item.fontSize or 14) * 1.25 + 2 * paddingV)
end

function render()
    local children = {}
    local layout = menu and activeLayout() or {}
    local panelPadding = (layout.padding or (menu and menu.padding)) or 10
    if loadError ~= nil then
        table.insert(children, ui.label({
            text = loadError, color = "error", maxLines = 3,
        }))
    elseif menu == nil then
        table.insert(children, ui.label({
            text = `No menu named "{menuId}" is configured.`,
            color = "on_surface_variant",
        }))
        table.insert(children, ui.button({
            text = "Configure menus", glyph = "settings",
            onClick = function()
                panel.close()
                noctalia.togglePanel(SETTINGS_PANEL_ID)
            end,
        }))
    else
        local current = currentItems()
        local itemGap = layout.itemGap or menu.itemGap or 3
        local showName = menu.showName ~= false
        local showSettingsButton = menu.showSettingsButton ~= false
        local showFooter = showName or showSettingsButton
        if #navigation > 0 then
            table.insert(children, ui.button({
                text = "Back", glyph = "chevron-left", variant = "ghost",
                onClick = function()
                    selectedIndex = table.remove(navigation) or 1
                    render()
                end,
            }))
        end
        if #current == 0 then
            table.insert(children, ui.label({
                text = currentParent() and currentParent().type == "dmenu_list"
                    and "No choices available."
                    or (#navigation > 0 and "This submenu is empty." or "This menu is empty."),
                color = "on_surface_variant",
            }))
        else
            local rows = {}
            local contentHeight = 0
            local contentWidth = math.max(
                1, PANEL_WIDTH - 2 * (PANEL_INSET + panelPadding) - SCROLLBAR_WIDTH)
            selectedIndex = normalizeSelectedIndex(current, selectedIndex)
            for index, item in ipairs(current) do
                table.insert(rows, renderRow(item, index, contentWidth))
                if item.type == "image" then
                    contentHeight += (item.height or 160)
                        + 2 * (item.paddingV == nil and 8 or item.paddingV)
                elseif item.type == "dmenu_list" and item.displayMode == "inline" then
                    local choices = dynamicLists[item.id]
                    local choiceHeight = estimatedTextHeight(item, 42, 8)
                    contentHeight += estimatedTextHeight(item, 38, 8)
                        + (choices and #choices.items or 0) * choiceHeight
                    if pendingDmenus[item.id] then
                        contentHeight += 20
                    elseif dmenuErrors[item.id] ~= nil then
                        contentHeight += 28
                    end
                elseif item.type == "toggle" then
                    contentHeight += estimatedTextHeight(item, 38, 8)
                    if dynamicErrors[labelKey(item, "initialState")] ~= nil then
                        contentHeight += 28
                    end
                elseif item.type == "slider" then
                    contentHeight += math.max(
                        62, (item.fontSize or 14) * 1.25 + 40)
                elseif item.type == "row" then
                    local rowHeight = 34
                    for _, button in ipairs(item.children or {}) do
                        rowHeight = math.max(rowHeight, estimatedTextHeight(button, 34, 6))
                    end
                    contentHeight += rowHeight
                else
                    local minimum = item.type == "separator" and 12
                        or item.type == "label" and 28 or 38
                    local defaultPaddingV = item.type == "label" and 5 or 8
                    contentHeight += item.type == "separator" and minimum
                        or estimatedTextHeight(item, minimum, defaultPaddingV)
                end
            end
            contentHeight += math.max(0, #rows - 1) * itemGap
            local fixedHeight = panelPadding * 2
            if #navigation > 0 then
                fixedHeight += 38 + itemGap
            end
            local selected = current[selectedIndex]
            local hasDmenuStatus = selected and selected.type == "dmenu_list"
                and selected.displayMode ~= "inline"
                and (pendingDmenus[selected.id] or dmenuErrors[selected.id] ~= nil)
            local revealKey = "item-" .. tostring(current[selectedIndex].id)
            if selected and selected.type == "dmenu_list"
                and selected.displayMode == "inline"
                and inlineDmenuSelection[selected.id] ~= nil then
                revealKey = "inline-choice-" .. tostring(selected.id) .. "-"
                    .. tostring(inlineDmenuSelection[selected.id])
            end
            if hasDmenuStatus then
                fixedHeight += 14 + itemGap
            end
            if showFooter then
                fixedHeight += 2 + (showSettingsButton and 38 or 16) + itemGap * 2
            end
            local maxScrollHeight = math.max(
                1, (layout.maxHeight or menu.maxHeight or 620) - fixedHeight)
            if contentHeight > maxScrollHeight then
                table.insert(children, ui.column({ height = maxScrollHeight }, {
                    ui.scroll({
                        key = "menu-items-" .. tostring(#navigation),
                        flexGrow = 1,
                        gap = itemGap,
                        revealKey = revealKey,
                    }, rows),
                }))
            else
                table.insert(children, ui.column({ gap = itemGap }, rows))
            end
        end
        local selected = current[selectedIndex]
        if selected and selected.type == "dmenu_list"
            and selected.displayMode ~= "inline" then
            if pendingDmenus[selected.id] then
                table.insert(children, ui.label({
                    text = selected.loadingLabel ~= nil and selected.loadingLabel ~= ""
                        and selected.loadingLabel or "Loading choices...",
                    color = "on_surface_variant",
                    fontSize = 11,
                }))
            elseif dmenuErrors[selected.id] ~= nil then
                table.insert(children, ui.label({
                    text = dmenuErrors[selected.id],
                    color = "error",
                    fontSize = 11,
                    maxLines = 2,
                }))
            end
        end
        if showFooter then
            table.insert(children, ui.separator({ spacing = 2 }))
            local footer = {}
            if showName then
                table.insert(footer, ui.label({
                    text = menu.name ~= "" and menu.name or menu.id,
                    color = "on_surface/0.5",
                    fontSize = 10,
                    maxLines = 1,
                    flexGrow = 1,
                }))
            end
            if showSettingsButton then
                table.insert(footer, ui.button({
                    glyph = "settings", tooltip = "Configure menus",
                    variant = "ghost",
                    onClick = function()
                        panel.close()
                        noctalia.togglePanel(SETTINGS_PANEL_ID)
                    end,
                }))
            end
            table.insert(children, ui.row({
                align = "center",
                justify = showName and "start" or "end",
                gap = 6,
            }, footer))
        end
    end
    panel.render(ui.column({
        key = "context-menu-" .. menuId,
        width = PANEL_WIDTH - 2 * PANEL_INSET,
        gap = menu and (activeLayout().itemGap or menu.itemGap) or 4,
        padding = panelPadding,
        fill = menu and (
            layout.background ~= nil and layout.background ~= ""
                and layout.background or menu.background
        ) or "surface_container",
        radius = 12,
    }, children))
end

function onOpen(context)
    generation += 1
    panelOpen = true
    menuId = type(context) == "string" and context or ""
    navigation = {}
    selectedIndex = 1
    dynamicLabels = {}
    pendingLabels = {}
    dynamicErrors = {}
    sliderValues = {}
    toggleStates = {}
    pendingToggles = {}
    inlineDmenuSelection = {}
    dynamicRevision += 1
    dynamicLists = {}
    pendingDmenus = {}
    dmenuErrors = {}
    loadError = nil

    local loaded, err = dataStore.load()
    if loaded == nil then
        data = dataStore.default()
        loadError = err
        menu = nil
    else
        data = loaded
        menu = nil
        for _, candidate in ipairs(data.menus) do
            if candidate.id == menuId then
                menu = candidate
                break
            end
        end
    end
    render()
end

function onClose()
    panelOpen = false
    generation += 1
    menu = nil
    navigation = {}
    pendingLabels = {}
    sliderValues = {}
    toggleStates = {}
    pendingToggles = {}
    inlineDmenuSelection = {}
    dynamicLists = {}
    pendingDmenus = {}
    dmenuErrors = {}
end

function onKey(chord, pressed)
    if not pressed or menu == nil then return end
    local items = currentItems()
    local selected = items[selectedIndex]
    local inlineChoices = selected and selected.type == "dmenu_list"
        and selected.displayMode == "inline"
        and dynamicLists[selected.id] and dynamicLists[selected.id].items
    local inlineChoiceIndex = selected and inlineDmenuSelection[selected.id]
    local boundItem = findShortcut(items, chord)
    if boundItem ~= nil then
        runButton(boundItem)
        return
    end

    if chord == "Down" then
        if inlineChoices and #inlineChoices > 0 then
            if inlineChoiceIndex == nil then
                inlineDmenuSelection[selected.id] = 1
            elseif inlineChoiceIndex < #inlineChoices then
                inlineDmenuSelection[selected.id] = inlineChoiceIndex + 1
            else
                inlineDmenuSelection[selected.id] = nil
                moveSelection(items, 1, 1)
            end
        else
            moveSelection(items, 1, 1)
        end
        render()
    elseif chord == "Up" then
        if inlineChoices and #inlineChoices > 0 and inlineChoiceIndex ~= nil
            and inlineChoiceIndex > 1 then
            inlineDmenuSelection[selected.id] = inlineChoiceIndex - 1
        else
            if selected and selected.type == "dmenu_list" then
                inlineDmenuSelection[selected.id] = nil
            end
            moveSelection(items, -1, 1)
        end
        render()
    elseif chord == "Page_Down" or chord == "Page_Up" then
        local direction = chord == "Page_Down" and 1 or -1
        moveSelection(items, direction, 8)
        render()
    elseif chord == "Return" then
        if inlineChoices and inlineChoiceIndex ~= nil then
            runDmenuChoice(inlineChoices[inlineChoiceIndex])
        else
            activate(items[selectedIndex])
        end
    elseif chord == "Right" then
        local item = items[selectedIndex]
        if item and item.type == "submenu" then activate(item) end
    elseif (chord == "Left" or chord == "BackSpace") and #navigation > 0 then
        selectedIndex = table.remove(navigation) or 1
        render()
    end
end
