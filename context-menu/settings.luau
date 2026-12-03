--!nonstrict

local dataStore = require("./lib/data.luau")
local keys = require("./lib/keys.luau")
local presets = require("./lib/presets.luau")

local data = dataStore.default()
local selectedMenuIndex = nil
local selectedItemIndex = nil
local containerPath = {}
local jsonBuffer = ""
local jsonRevision = 0
local showJsonEditor = false
local message = ""
local dirty = false
local panelOpen = false
local idSerial = 0
local selectedPresetIndex = 0
local COLOR_ROLES = {
    "primary", "on_primary", "primary_container", "on_primary_container",
    "secondary", "on_secondary", "secondary_container", "on_secondary_container",
    "tertiary", "on_tertiary", "tertiary_container", "on_tertiary_container",
    "error", "on_error", "error_container", "on_error_container",
    "background", "on_background", "surface", "on_surface",
    "surface_variant", "on_surface_variant",
    "surface_container_lowest", "surface_container_low", "surface_container",
    "surface_container_high", "surface_container_highest", "surface_dim",
    "surface_bright", "inverse_surface", "inverse_on_surface", "inverse_primary",
    "outline", "outline_variant", "shadow", "scrim", "surface_tint",
    "primary_fixed", "primary_fixed_dim", "on_primary_fixed",
    "on_primary_fixed_variant", "secondary_fixed", "secondary_fixed_dim",
    "on_secondary_fixed", "on_secondary_fixed_variant", "tertiary_fixed",
    "tertiary_fixed_dim", "on_tertiary_fixed", "on_tertiary_fixed_variant",
}

local function selectedMenu()
    return selectedMenuIndex and data.menus[selectedMenuIndex] or nil
end

local function itemsAtPath()
    local menu = selectedMenu()
    if menu == nil then return {} end
    local items = menu.items
    for _, index in ipairs(containerPath) do
        local parent = items[index]
        if parent == nil or type(parent.children) ~= "table" then return {} end
        items = parent.children
    end
    return items
end

local function currentContainerType()
    local menu = selectedMenu()
    if menu == nil then return nil end
    local items = menu.items
    local kind = nil
    for _, index in ipairs(containerPath) do
        local parent = items[index]
        if parent == nil then return nil end
        kind = parent.type
        items = parent.children or {}
    end
    return kind
end

local function selectedItem()
    return itemsAtPath()[selectedItemIndex]
end

local function newItemId()
    idSerial += 1
    return `item-{math.floor(noctalia.nowMs())}-{idSerial}`
end

local function copyPresetItem(item)
    local copied = {}
    for key, value in pairs(item) do
        if key == "id" then
            copied.id = newItemId()
        elseif key == "children" then
            copied.children = {}
            for _, child in ipairs(value) do
                table.insert(copied.children, copyPresetItem(child))
            end
        else
            copied[key] = value
        end
    end
    return copied
end

local function save()
    local ok, err = dataStore.save(data)
    if not ok then
        message = err
        noctalia.notifyError("Context Menu", err)
        render()
        return false
    end
    dirty = false
    message = "Saved."
    jsonBuffer = dataStore.encode(data) or jsonBuffer
    jsonRevision += 1
    render()
    return true
end

local function load()
    local loaded, err = dataStore.load()
    if loaded == nil then
        data = dataStore.default()
        selectedMenuIndex = nil
        selectedItemIndex = nil
        containerPath = {}
        jsonBuffer = ""
        jsonRevision += 1
        dirty = false
        message = err
        return
    end
    data = loaded
    selectedMenuIndex = #data.menus > 0 and 1 or nil
    selectedItemIndex = nil
    containerPath = {}
    jsonBuffer = dataStore.encode(data) or ""
    jsonRevision += 1
    message = ""
    dirty = false
end

local function markDirty()
    dirty = true
    message = "Unsaved changes"
    if panelOpen then render() end
end

local function createMenu()
    local used = {}
    for _, menu in ipairs(data.menus) do used[menu.id] = true end
    local index = 1
    while used[`menu-{index}`] do index += 1 end
    table.insert(data.menus, {
        id = `menu-{index}`,
        name = `Menu {index}`,
        showName = true,
        showSettingsButton = true,
        maxHeight = 620,
        itemGap = 4,
        padding = 10,
        background = "surface_container",
        items = {},
    })
    selectedMenuIndex = #data.menus
    selectedItemIndex = nil
    containerPath = {}
    markDirty()
    render()
end

local function addPreset()
    local preset = presets[selectedPresetIndex + 1]
    if preset == nil then return end

    local used = {}
    for _, existing in ipairs(data.menus) do used[existing.id] = true end
    local menuId = preset.id
    local suffix = 2
    while used[menuId] do
        menuId = preset.id .. "-" .. tostring(suffix)
        suffix += 1
    end

    local items = {}
    for _, item in ipairs(preset.items) do
        table.insert(items, copyPresetItem(item))
    end
    table.insert(data.menus, {
        id = menuId,
        name = preset.menuName or preset.name,
        showName = preset.showName ~= false,
        showSettingsButton = preset.showSettingsButton ~= false,
        maxHeight = preset.maxHeight or 620,
        itemGap = preset.itemGap or 4,
        padding = preset.padding or 10,
        background = preset.background or "surface_container",
        items = items,
    })
    selectedMenuIndex = #data.menus
    selectedItemIndex = nil
    containerPath = {}
    markDirty()
    render()
end

local function deleteMenu(index)
    table.remove(data.menus, index)
    if #data.menus == 0 then
        selectedMenuIndex = nil
    else
        selectedMenuIndex = math.clamp(selectedMenuIndex or 1, 1, #data.menus)
    end
    selectedItemIndex = nil
    containerPath = {}
    markDirty()
    render()
end

local function addItem(kind)
    local items = itemsAtPath()
    local item = {
        id = newItemId(),
        type = kind,
        label = kind == "label" and "Section"
            or kind == "separator" and "Separator"
            or "New item",
        glyph = "",
        color = "",
        background = "",
    }
    if kind == "button" then
        item.command = ""
        item.shortcut = ""
        item.afterClick = "close"
    elseif kind == "image" then
        item.source = ""
        item.height = 160
        item.fit = "cover"
    elseif kind == "slider" then
        item.command = ""
        item.min = 0
        item.max = 100
        item.precision = 0
        item.step = 1
        item.initialValue = "0"
    elseif kind == "toggle" then
        item.initialState = "false"
        item.onEnable = ""
        item.onDisable = ""
    elseif kind == "dmenu_list" then
        item.source = ""
        item.command = ""
        item.loadingLabel = "Loading choices..."
        item.displayMode = "submenu"
        item.afterClick = "close"
    elseif kind == "submenu" or kind == "row" then
        item.children = {}
    end
    table.insert(items, item)
    selectedItemIndex = #items
    markDirty()
    render()
end

local function deleteItem(index)
    local items = itemsAtPath()
    table.remove(items, index)
    if #items == 0 then
        selectedItemIndex = nil
    else
        selectedItemIndex = math.clamp(selectedItemIndex or 1, 1, #items)
    end
    markDirty()
    render()
end

local function moveItem(index, direction)
    local items = itemsAtPath()
    local target = index + direction
    if target < 1 or target > #items then return end
    items[index], items[target] = items[target], items[index]
    selectedItemIndex = target
    markDirty()
    render()
end

local function enterChildren()
    local item = selectedItem()
    if item == nil or (item.type ~= "submenu" and item.type ~= "row") then return end
    item.children = item.children or {}
    table.insert(containerPath, selectedItemIndex)
    selectedItemIndex = #item.children > 0 and 1 or nil
    render()
end

local function setItemType(kind)
    local item = selectedItem()
    if item == nil or item.type == kind then return end
    item.type = kind
    if kind == "button" then
        item.command = item.command or ""
        item.shortcut = item.shortcut or ""
        item.children = nil
        item.source = nil
    elseif kind == "dmenu_list" then
        item.source = item.source or ""
        item.command = item.command or ""
        item.loadingLabel = item.loadingLabel or "Loading choices..."
        item.displayMode = item.displayMode or "submenu"
        item.afterClick = item.afterClick or "close"
        item.shortcut = nil
        item.children = nil
        item.flex = nil
    elseif kind == "image" then
        item.source = item.source or ""
        item.height = item.height or 160
        item.fit = item.fit or "cover"
        item.command = nil
        item.shortcut = nil
        item.children = nil
        item.flex = nil
    elseif kind == "slider" then
        item.command = item.command or ""
        item.min = item.min == nil and 0 or item.min
        item.max = item.max == nil and 100 or item.max
        item.precision = item.precision == nil and 0 or item.precision
        item.step = item.step == nil and 1 or item.step
        item.initialValue = item.initialValue == nil and "0" or item.initialValue
        item.shortcut = nil
        item.children = nil
        item.flex = nil
    elseif kind == "toggle" then
        item.initialState = item.initialState == nil and "false" or item.initialState
        item.onEnable = item.onEnable or ""
        item.onDisable = item.onDisable or ""
        item.command = nil
        item.source = nil
        item.shortcut = nil
        item.children = nil
        item.flex = nil
    elseif kind == "submenu" or kind == "row" then
        item.children = item.children or {}
        item.command = nil
        item.source = nil
        item.shortcut = nil
        item.flex = nil
    elseif kind == "separator" then
        item.label = "Separator"
        item.glyph = ""
        item.color = ""
        item.background = ""
        item.children = nil
        item.command = nil
        item.source = nil
        item.shortcut = nil
        item.flex = nil
    else
        item.children = nil
        item.command = nil
        item.source = nil
        item.shortcut = nil
        item.flex = nil
    end
    if kind == "row" then
        local buttons = {}
        for _, child in ipairs(item.children) do
            if child.type == "button" then table.insert(buttons, child) end
        end
        item.children = buttons
    end
    if kind ~= "button" then
        item.flex = nil
        item.align = nil
    end
    if kind ~= "button" and kind ~= "dmenu_list" then
        item.afterClick = nil
        item.refreshDelay = nil
    end
    if kind ~= "dmenu_list" then
        item.loadingLabel = nil
        item.displayMode = nil
    end
    if kind ~= "row" then
        item.gap = nil
        item.padding = nil
    end
    if kind ~= "image" then
        if kind ~= "dmenu_list" then item.source = nil end
        item.height = nil
        item.fit = nil
    end
    if kind ~= "slider" then
        item.min = nil
        item.max = nil
        item.precision = nil
        item.step = nil
    end
    if kind ~= "toggle" then
        item.initialState = nil
        item.onEnable = nil
        item.onDisable = nil
    end
    markDirty()
    render()
end

local function setMenuNumber(menu, key, value)
    local number = tonumber(value)
    if number == nil then return end
    local minimum, maximum = 0, 64
    if key == "maxHeight" then
        minimum, maximum = 350, 1000
    elseif key == "itemGap" then
        maximum = 48
    end
    menu[key] = math.clamp(number, minimum, maximum)
    markDirty()
end

local function setItemNumber(item, key, value)
    if key == "fontSize" and value == "" then
        item.fontSize = nil
        markDirty()
        return
    end
    local number = tonumber(value)
    if number == nil then return end
    if key == "height" then
        item[key] = math.clamp(number, 24, 1000)
    elseif key == "fontSize" then
        item[key] = math.clamp(number, 8, 48)
    elseif key == "refreshDelay" then
        item[key] = math.clamp(number, 0, 10000)
    elseif key == "precision" then
        item[key] = math.clamp(math.floor(number), 0, 6)
    elseif key == "step" then
        item[key] = math.clamp(number, 0.000001, 2000000)
    elseif key == "min" or key == "max" then
        item[key] = math.clamp(number, -1000000, 1000000)
    else
        local maximum = key == "gap" and 48 or 64
        item[key] = math.clamp(number, 0, maximum)
    end
    markDirty()
end

local function setButtonFlex(item, value)
    if value == "" then
        item.flex = nil
        markDirty()
        return
    end
    local weight = tonumber(value)
    if weight == nil then return end
    item.flex = math.clamp(weight, 0, 100)
    markDirty()
end

local function importJson()
    local ok, imported = pcall(noctalia.json.decode, jsonBuffer)
    if not ok then
        message = `JSON parse failed: {tostring(imported)}`
        render()
        return
    end
    local valid, err = dataStore.validate(imported)
    if not valid then
        message = err
        render()
        return
    end
    for _, menu in ipairs(imported.menus) do menu.width = nil end
    local saved, saveError = dataStore.save(imported)
    if not saved then
        message = saveError
        render()
        return
    end
    data = imported
    selectedMenuIndex = #data.menus > 0 and 1 or nil
    selectedItemIndex = nil
    containerPath = {}
    dirty = false
    jsonRevision += 1
    message = "Imported and saved."
    render()
end

local function exportJson()
    local encoded, err = dataStore.encode(data)
    if encoded == nil then
        message = err
        render()
        return
    end
    jsonBuffer = encoded
    jsonRevision += 1
    if not noctalia.copyToClipboard(encoded, "text/plain") then
        message = "JSON is ready below, but could not copy it to the clipboard."
    else
        message = "JSON copied to clipboard."
    end
    render()
end

local function canCopyInvocation(menu)
    if not dataStore.isValidId(menu.id) then return false end
    for index, candidate in ipairs(data.menus) do
        if index ~= selectedMenuIndex and candidate.id == menu.id then
            return false
        end
    end
    return true
end

local function copyInvocation(menu)
    if not canCopyInvocation(menu) then
        message = "Use a unique menu ID with letters, numbers, _ or - first."
        noctalia.notifyError("Context Menu", message)
        render()
        return
    end

    local command = "noctalia msg panel-open ffngs/context-menu:menu " .. menu.id
    if not noctalia.copyToClipboard(command, "text/plain") then
        message = "Could not copy the invocation command to the clipboard."
        noctalia.notifyError("Context Menu", message)
    else
        message = dirty
            and "Command copied. Save changes before opening this menu."
            or "Invocation command copied."
    end
    render()
end

local function labeledInput(label, input)
    return ui.column({ flexGrow = 1, gap = 4 }, {
        ui.label({ text = label, color = "on_surface_variant", fontSize = 11 }),
        input,
    })
end

local function colorInput(label, key, value, onChange)
    local roles = {}
    local options = {}
    local selectedIndex = nil
    for _, role in ipairs(COLOR_ROLES) do
        if noctalia.getColor(role) ~= nil then
            table.insert(roles, role)
            table.insert(options, role)
            if value == role then selectedIndex = #roles - 1 end
        end
    end
    table.insert(options, "Custom color…")
    if selectedIndex == nil then selectedIndex = #roles end

    local custom = selectedIndex == #roles
    local preview = value ~= "" and dataStore.isValidColor(value)
        and value or "surface_container"
    local children = {
        ui.label({ text = label, color = "on_surface_variant", fontSize = 11 }),
        ui.row({ gap = 8, align = "center" }, {
            ui.select({
                key = key .. "-palette",
                options = options,
                selectedIndex = selectedIndex,
                flexGrow = 1,
                onChange = function(indexValue)
                    local index = tonumber(indexValue)
                    if index == nil then return end
                    if index >= #roles then
                        onChange("")
                    else
                        onChange(roles[index + 1])
                    end
                end,
            }),
            ui.box({
                width = 32,
                height = 32,
                radius = 8,
                fill = preview,
                border = "outline_variant",
                borderWidth = 1,
                tooltip = value ~= "" and value or "Default color",
            }),
        }),
    }
    if custom then
        table.insert(children, ui.input({
            key = key,
            value = value,
            placeholder = "#RRGGBB, #RRGGBBAA, or palette role",
            onChange = onChange,
        }))
    end
    return ui.column({ gap = 4 }, children)
end

local function menuEditor(menu)
    if menu == nil then
        return ui.column({ gap = 8, padding = 14, fill = "surface_container", radius = 10 }, {
            ui.label({ text = "Select a menu or create one.", color = "on_surface_variant" }),
        })
    end
    return ui.column({ gap = 6, padding = 12, fill = "surface_container", radius = 10 }, {
        ui.row({ align = "center", gap = 8 }, {
            ui.label({ text = "Menu settings", fontWeight = "bold", flexGrow = 1 }),
            ui.button({
                text = "Copy invocation",
                glyph = "copy",
                tooltip = "Copy the command to open this menu",
                enabled = canCopyInvocation(menu),
                onClick = function() copyInvocation(menu) end,
            }),
        }),
        labeledInput("Menu ID", ui.input({
            key = "menu-id-" .. tostring(selectedMenuIndex),
            value = menu.id,
            placeholder = "e.g. files",
            onChange = function(value) menu.id = value; markDirty() end,
        })),
        labeledInput("Display name", ui.input({
            key = "menu-name-" .. tostring(selectedMenuIndex),
            value = menu.name,
            placeholder = "e.g. File actions",
            onChange = function(value) menu.name = value; markDirty() end,
        })),
        labeledInput("Maximum height (px)", ui.input({
            key = "menu-maxheight-" .. tostring(selectedMenuIndex),
            value = tostring(menu.maxHeight or ""),
            placeholder = "620",
            onChange = function(value) setMenuNumber(menu, "maxHeight", value) end,
        })),
        labeledInput("Item spacing (px)", ui.input({
            key = "menu-gap-" .. tostring(selectedMenuIndex),
            value = tostring(menu.itemGap or ""),
            placeholder = "4",
            onChange = function(value) setMenuNumber(menu, "itemGap", value) end,
        })),
        labeledInput("Panel padding (px)", ui.input({
            key = "menu-padding-" .. tostring(selectedMenuIndex),
            value = tostring(menu.padding or ""),
            placeholder = "10",
            onChange = function(value) setMenuNumber(menu, "padding", value) end,
        })),
        ui.row({ align = "center", gap = 8 }, {
            ui.label({ text = "Show menu name", flexGrow = 1 }),
            ui.toggle({
                checked = menu.showName ~= false,
                onChange = function(value)
                    menu.showName = value == "true"
                    markDirty()
                end,
            }),
        }),
        ui.row({ align = "center", gap = 8 }, {
            ui.label({ text = "Show settings button", flexGrow = 1 }),
            ui.toggle({
                checked = menu.showSettingsButton ~= false,
                onChange = function(value)
                    menu.showSettingsButton = value == "true"
                    markDirty()
                end,
            }),
        }),
        colorInput("Panel background", "menu-background-" .. tostring(selectedMenuIndex),
            menu.background or "", function(value)
                menu.background = value
                markDirty()
            end),
    })
end

local function itemEditor(item)
    if item == nil then
        return ui.column({ gap = 8, padding = 14, fill = "surface_container", radius = 10 }, {
            ui.label({ text = "Select an item to edit it.", color = "on_surface_variant" }),
        })
    end
    local fields = {}
    local typeButtonRow = {}
    local typeButtonCount = 0
    if currentContainerType() ~= "row" then
        for _, itemType in ipairs({
            "label", "button", "submenu", "row", "dmenu_list", "image", "slider", "toggle",
        }) do
            local title = itemType == "dmenu_list" and "Dmenu list" or itemType
            table.insert(typeButtonRow, ui.button({
                text = title,
                selected = item.type == itemType,
                onClick = function() setItemType(itemType) end,
            }))
            typeButtonCount += 1
            if typeButtonCount == 4 then
                table.insert(fields, ui.row({ gap = 6 }, typeButtonRow))
                typeButtonRow = {}
                typeButtonCount = 0
            end
        end
    end
    if #typeButtonRow > 0 then
        table.insert(fields, ui.row({ gap = 6 }, typeButtonRow))
    end
    if item.type == "separator" then
        table.insert(fields, ui.label({
            text = "Displays a horizontal divider in the menu.",
            color = "on_surface_variant",
        }))
        return ui.column({
            gap = 8, padding = 12, fill = "surface_container", radius = 10,
        }, fields)
    end
    if item.type == "image" then
        table.insert(fields, labeledInput("Image source (path/URL or Bash expansion)", ui.input({
            key = "item-image-source-" .. item.id,
            value = item.source or "",
            placeholder = 'e.g. $(playerctl metadata mpris:artUrl)',
            onChange = function(value) item.source = value; markDirty() end,
        })))
        table.insert(fields, ui.row({ gap = 8 }, {
            labeledInput("Image height (px)", ui.input({
                key = "item-image-height-" .. item.id,
                value = tostring(item.height or 160),
                placeholder = "160",
                onChange = function(value) setItemNumber(item, "height", value) end,
            })),
            labeledInput("Image fit", ui.select({
                key = "item-image-fit-" .. item.id,
                options = { "Cover", "Contain" },
                selectedIndex = item.fit == "contain" and 1 or 0,
                onChange = function(value)
                    local index = tonumber(value)
                    if index == nil then return end
                    item.fit = index == 1 and "contain" or "cover"
                    markDirty()
                end,
            })),
        }))
    end
    if item.type == "slider" then
        table.insert(fields, ui.row({ gap = 8 }, {
            labeledInput("Minimum", ui.input({
                key = "item-slider-min-" .. item.id,
                value = tostring(item.min == nil and 0 or item.min),
                onChange = function(value) setItemNumber(item, "min", value) end,
            })),
            labeledInput("Maximum", ui.input({
                key = "item-slider-max-" .. item.id,
                value = tostring(item.max == nil and 100 or item.max),
                onChange = function(value) setItemNumber(item, "max", value) end,
            })),
        }))
        table.insert(fields, ui.row({ gap = 8 }, {
            labeledInput("Step", ui.input({
                key = "item-slider-step-" .. item.id,
                value = tostring(item.step == nil and 1 or item.step),
                placeholder = "1",
                onChange = function(value) setItemNumber(item, "step", value) end,
            })),
            labeledInput("Decimal places (0-6)", ui.input({
                key = "item-slider-precision-" .. item.id,
                value = tostring(item.precision or 0),
                placeholder = "0",
                onChange = function(value)
                    setItemNumber(item, "precision", value)
                end,
            })),
        }))
        table.insert(fields, labeledInput("Initial value (number or Bash expansion)", ui.input({
            key = "item-slider-initial-" .. item.id,
            value = tostring(item.initialValue == nil and "0" or item.initialValue),
            placeholder = 'e.g. 50 or $(some-command)',
            onChange = function(value)
                item.initialValue = value
                markDirty()
            end,
        })))
        table.insert(fields, labeledInput("Command (use {value})", ui.input({
            key = "item-slider-command-" .. item.id,
            value = item.command or "",
            placeholder = "e.g. wpctl set-volume @DEFAULT_AUDIO_SINK@ {value}",
            multiline = true,
            height = 80,
            onChange = function(value) item.command = value; markDirty() end,
        })))
    end
    if item.type == "toggle" then
        table.insert(fields, labeledInput("Initial state (value or Bash expansion)", ui.input({
            key = "item-toggle-initial-" .. item.id,
            value = tostring(item.initialState == nil and "false" or item.initialState),
            placeholder = "false or $(some-command)",
            onChange = function(value)
                item.initialState = value
                markDirty()
            end,
        })))
        table.insert(fields, ui.label({
            text = "State output: true/false, 1/0, yes/no, on/off, or enabled/disabled.",
            color = "on_surface_variant",
            fontSize = 11,
        }))
        table.insert(fields, labeledInput("On enable (Bash)", ui.input({
            key = "item-toggle-enable-" .. item.id,
            value = item.onEnable or "",
            placeholder = "Command to run when switched on",
            multiline = true,
            height = 72,
            onChange = function(value)
                item.onEnable = value
                markDirty()
            end,
        })))
        table.insert(fields, labeledInput("On disable (Bash)", ui.input({
            key = "item-toggle-disable-" .. item.id,
            value = item.onDisable or "",
            placeholder = "Command to run when switched off",
            multiline = true,
            height = 72,
            onChange = function(value)
                item.onDisable = value
                markDirty()
            end,
        })))
    end
    if item.type ~= "separator" and item.type ~= "row" and item.type ~= "image" then
        local fontWeights = { "normal", "medium", "semibold", "bold" }
        local selectedWeight = 0
        for index, weight in ipairs(fontWeights) do
            if item.fontWeight == weight then selectedWeight = index end
        end
        table.insert(fields, ui.row({ gap = 8 }, {
            labeledInput("Text size (px)", ui.input({
                key = "item-font-size-" .. item.id,
                value = item.fontSize and tostring(item.fontSize) or "",
                placeholder = "Default",
                onChange = function(value) setItemNumber(item, "fontSize", value) end,
            })),
            labeledInput("Text weight", ui.select({
                key = "item-font-weight-" .. item.id,
                options = { "Default", "Normal", "Medium", "Semibold", "Bold" },
                selectedIndex = selectedWeight,
                onChange = function(value)
                    local index = tonumber(value)
                    if index == nil then return end
                    if index == 0 then
                        item.fontWeight = nil
                    else
                        item.fontWeight = fontWeights[index]
                    end
                    markDirty()
                end,
            })),
        }))
        table.insert(fields, labeledInput("Text alignment", ui.select({
            key = "item-text-align-" .. item.id,
            options = { "Left", "Center", "Right" },
            selectedIndex = item.textAlign == "center" and 1
                or item.textAlign == "end" and 2 or 0,
            onChange = function(value)
                local index = tonumber(value)
                if index == nil then return end
                if index == 0 then
                    item.textAlign = nil
                else
                    item.textAlign = ({ "start", "center", "end" })[index + 1]
                end
                markDirty()
            end,
        })))
    end
    table.insert(fields, labeledInput("Label", ui.input({
        key = "item-label-" .. item.id,
        value = item.label or "",
        placeholder = "e.g. Now: $(date)",
        onChange = function(value) item.label = value; markDirty() end,
    })))
    table.insert(fields, ui.row({ gap = 6 }, {
        labeledInput("Glyph (name or Bash expansion)", ui.input({
            key = "item-glyph-" .. item.id,
            value = item.glyph or "",
            placeholder = "e.g. folder or $(command)",
            onChange = function(value) item.glyph = value; markDirty() end,
        })),
        colorInput("Text color", "item-color-" .. item.id, item.color or "",
            function(value)
                item.color = value
                markDirty()
            end),
    }))
    table.insert(fields, colorInput("Item background", "item-fill-" .. item.id,
        item.background or "", function(value)
            item.background = value
            markDirty()
        end))
    if item.type == "button" then
        if currentContainerType() == "row" then
            table.insert(fields, labeledInput("Content alignment", ui.select({
                key = "item-align-" .. item.id,
                options = { "Left", "Center", "Right" },
                selectedIndex = item.align == "center" and 1
                    or item.align == "end" and 2 or 0,
                onChange = function(value)
                    local index = tonumber(value)
                    if index == nil then return end
                    item.align = ({ "start", "center", "end" })[index + 1]
                    markDirty()
                end,
            })))
        end
        table.insert(fields, labeledInput("Shortcut", ui.input({
            key = "item-keybind-" .. item.id,
            value = item.shortcut or "",
            placeholder = "e.g. Ctrl+Shift+S",
            onChange = function(value)
                item.shortcut = value
                markDirty()
            end,
        })))
        local hint = keys.display(item.shortcut)
        if hint ~= "" then
            table.insert(fields, ui.label({
                text = `Shortcut preview: {hint}`,
                color = "on_surface_variant",
                fontSize = 11,
            }))
        end
        table.insert(fields, labeledInput("Command (Bash)", ui.input({
            key = "item-command-" .. item.id,
            value = item.command or "",
            placeholder = "e.g. xdg-open ~/Downloads",
            multiline = true,
            height = 80,
            onChange = function(value) item.command = value; markDirty() end,
        })))
        table.insert(fields, labeledInput("After click", ui.select({
            key = "item-after-click-" .. item.id,
            options = { "Close panel", "Update panel" },
            selectedIndex = item.afterClick == "refresh" and 1 or 0,
            onChange = function(value)
                local index = tonumber(value)
                if index == nil then return end
                item.afterClick = index == 1 and "refresh" or "close"
                markDirty()
            end,
        })))
        if item.afterClick == "refresh" then
            table.insert(fields, labeledInput("Panel update delay (ms)", ui.input({
                key = "item-refresh-delay-" .. item.id,
                value = tostring(item.refreshDelay or 500),
                placeholder = "500",
                onChange = function(value)
                    setItemNumber(item, "refreshDelay", value)
                end,
            })))
        end
        if currentContainerType() == "row" then
            table.insert(fields, labeledInput("Flex weight (default 1)", ui.input({
                key = "item-flex-" .. item.id,
                value = tostring(item.flex or 1),
                placeholder = "1",
                onChange = function(value) setButtonFlex(item, value) end,
            })))
        end
    end
    if item.type == "row" then
        table.insert(fields, labeledInput("Button gap (px)", ui.input({
            key = "item-row-gap-" .. item.id,
            value = tostring(item.gap or 4),
            placeholder = "4",
            onChange = function(value) setItemNumber(item, "gap", value) end,
        })))
    end
    if item.type ~= "separator" then
        local defaultPaddingH = item.type == "row" and 0
            or item.type == "image" and 0 or 10
        local defaultPaddingV = item.type == "row" and 0
            or item.type == "image" and 0
            or currentContainerType() == "row" and 6
            or item.type == "label" and 5 or 8
        local paddingH = item.paddingH
        local paddingV = item.paddingV
        if item.type == "row" then
            paddingH = paddingH == nil and (item.padding or 0) or paddingH
            paddingV = paddingV == nil and (item.padding or 0) or paddingV
        end
        table.insert(fields, ui.row({ gap = 8 }, {
            labeledInput("Horizontal padding (px)", ui.input({
                key = "item-padding-h-" .. item.id,
                value = tostring(paddingH == nil and defaultPaddingH or paddingH),
                placeholder = tostring(defaultPaddingH),
                onChange = function(value)
                    item.padding = nil
                    setItemNumber(item, "paddingH", value)
                end,
            })),
            labeledInput("Vertical padding (px)", ui.input({
                key = "item-padding-v-" .. item.id,
                value = tostring(paddingV == nil and defaultPaddingV or paddingV),
                placeholder = tostring(defaultPaddingV),
                onChange = function(value)
                    item.padding = nil
                    setItemNumber(item, "paddingV", value)
                end,
            })),
        }))
    end
    if item.type == "dmenu_list" then
        table.insert(fields, labeledInput("Display choices", ui.select({
            key = "item-dmenu-display-" .. item.id,
            options = { "Submenu", "In place" },
            selectedIndex = item.displayMode == "inline" and 1 or 0,
            onChange = function(value)
                local index = tonumber(value)
                if index == nil then return end
                item.displayMode = index == 1 and "inline" or "submenu"
                markDirty()
                render()
            end,
        })))
        table.insert(fields, labeledInput("Loading placeholder", ui.input({
            key = "item-loading-label-" .. item.id,
            value = item.loadingLabel or "Loading choices...",
            placeholder = "Loading choices...",
            onChange = function(value)
                item.loadingLabel = value
                markDirty()
            end,
        })))
        table.insert(fields, labeledInput("After selection", ui.select({
            key = "item-dmenu-after-click-" .. item.id,
            options = { "Close panel", "Update panel" },
            selectedIndex = item.afterClick == "refresh" and 1 or 0,
            onChange = function(value)
                local index = tonumber(value)
                if index == nil then return end
                item.afterClick = index == 1 and "refresh" or "close"
                markDirty()
            end,
        })))
        if item.afterClick == "refresh" then
            table.insert(fields, labeledInput("Panel update delay (ms)", ui.input({
                key = "item-dmenu-refresh-delay-" .. item.id,
                value = tostring(item.refreshDelay or 500),
                placeholder = "500",
                onChange = function(value)
                    setItemNumber(item, "refreshDelay", value)
                end,
            })))
        end
        table.insert(fields, labeledInput("Source command (Bash; outputs JSON)", ui.input({
            key = "item-source-" .. item.id,
            value = item.source or "",
            placeholder = "Print an object with an items array",
            multiline = true,
            height = 100,
            onChange = function(value) item.source = value; markDirty() end,
        })))
        table.insert(fields, ui.label({
            text = "The handler receives DMENU_LABEL and DMENU_VALUE.",
            color = "on_surface_variant",
            fontSize = 11,
        }))
        table.insert(fields, labeledInput("Selection handler (Bash)", ui.input({
            key = "item-handler-" .. item.id,
            value = item.command or "",
            placeholder = 'e.g. xdg-open "$DMENU_VALUE"',
            multiline = true,
            height = 80,
            onChange = function(value) item.command = value; markDirty() end,
        })))
    end
    if item.type == "submenu" or item.type == "row" then
        table.insert(fields, ui.button({
            text = item.type == "row" and "Edit buttons in row" or "Edit submenu items",
            glyph = "chevron-right",
            onClick = enterChildren,
        }))
    end
    return ui.column({ gap = 8, padding = 12, fill = "surface_container", radius = 10 }, fields)
end

local function renderMenuList()
    local children = {}
    for index, menu in ipairs(data.menus) do
        local selected = index == selectedMenuIndex
        table.insert(children, ui.row({
            key = "menu-row-" .. menu.id,
            gap = 6,
            padding = 6,
            align = "center",
            fill = selected and "primary/0.16" or "surface_container",
            radius = 8,
        }, {
            ui.button({
                text = menu.name ~= "" and menu.name or menu.id,
                variant = "ghost",
                flexGrow = 1,
                onClick = function()
                    selectedMenuIndex = index
                    selectedItemIndex = nil
                    containerPath = {}
                    render()
                end,
            }),
            ui.label({ text = menu.id, color = "on_surface_variant", fontSize = 10 }),
            ui.button({
                glyph = "trash",
                variant = "ghost",
                tooltip = "Delete menu",
                onClick = function() deleteMenu(index) end,
            }),
        }))
    end
    return children
end

local function renderItemList()
    local items = itemsAtPath()
    local children = {}
    if #containerPath > 0 then
        table.insert(children, ui.button({
            text = "Back to parent items",
            glyph = "chevron-left",
            variant = "ghost",
            onClick = function()
                selectedItemIndex = table.remove(containerPath)
                render()
            end,
        }))
    end
    for index, item in ipairs(items) do
        local selected = index == selectedItemIndex
        table.insert(children, ui.row({
            key = "edit-item-" .. item.id,
            gap = 6,
            padding = 6,
            align = "center",
            fill = selected and "primary/0.16" or "surface_container",
            radius = 8,
        }, {
            ui.button({
                text = item.label ~= "" and item.label or "(empty label)",
                glyph = type(item.glyph) == "string" and item.glyph ~= ""
                    and string.find(item.glyph, "%$%(") == nil and item.glyph or nil,
                variant = "ghost",
                flexGrow = 1,
                onClick = function()
                    selectedItemIndex = index
                    render()
                end,
            }),
            ui.label({
                text = item.type == "dmenu_list" and "Dmenu list" or item.type,
                color = "on_surface_variant",
                fontSize = 10,
            }),
            ui.button({
                glyph = "arrow-up",
                variant = "ghost",
                tooltip = "Move up",
                enabled = index > 1,
                onClick = function() moveItem(index, -1) end,
            }),
            ui.button({
                glyph = "arrow-down",
                variant = "ghost",
                tooltip = "Move down",
                enabled = index < #items,
                onClick = function() moveItem(index, 1) end,
            }),
            ui.button({
                glyph = "trash",
                variant = "ghost",
                tooltip = "Delete item",
                onClick = function() deleteItem(index) end,
            }),
        }))
    end
    local function addButton(text, glyph, kind)
        return ui.button({
            text = text,
            glyph = glyph,
            flexGrow = 1,
            onClick = function() addItem(kind) end,
        })
    end
    local function addButtonRow(first, second)
        local buttons = { first }
        if second ~= nil then table.insert(buttons, second) end
        table.insert(children, ui.row({ gap = 4 }, buttons))
    end
    if #containerPath > 0 then
        if currentContainerType() == "row" then
            addButtonRow(addButton("Add button", "plus", "button"))
        else
            addButtonRow(
                addButton("Add label", "plus", "label"),
                addButton("Add button", "plus", "button"))
            addButtonRow(
                addButton("Add submenu", "folder-plus", "submenu"),
                addButton("Add button row", "layout-grid", "row"))
            addButtonRow(
                addButton("Add dmenu list", "list", "dmenu_list"),
                addButton("Add image", "photo", "image"))
            addButtonRow(addButton("Add slider", "adjustments-horizontal", "slider"))
            addButtonRow(addButton("Add separator", "minus", "separator"))
        end
    else
        addButtonRow(
            addButton("Add label", "plus", "label"),
            addButton("Add button", "plus", "button"))
        addButtonRow(
            addButton("Add submenu", "folder-plus", "submenu"),
            addButton("Add button row", "layout-grid", "row"))
        addButtonRow(
            addButton("Add dmenu list", "list", "dmenu_list"),
            addButton("Add image", "photo", "image"))
        addButtonRow(addButton("Add slider", "adjustments-horizontal", "slider"))
        addButtonRow(addButton("Add separator", "minus", "separator"))
    end
    return children
end

function render()
    local menu = selectedMenu()
    local menuRows = renderMenuList()
    local items = renderItemList()
    local top = {
        ui.row({ align = "center", gap = 8 }, {
            ui.column({ flexGrow = 1, gap = 2 }, {
                ui.label({ text = "Context Menu Settings", fontSize = 20, fontWeight = "bold" }),
                ui.label({
                    text = dirty and "Unsaved changes" or (message ~= "" and message or "Create and edit reusable menus."),
                    color = dirty and "tertiary" or "on_surface_variant",
                    fontSize = 11,
                }),
            }),
            ui.button({ text = "New menu", glyph = "plus", onClick = createMenu }),
            ui.button({
                text = "Save",
                glyph = "device-floppy",
                variant = "primary",
                enabled = dirty,
                onClick = save,
            }),
        }),
        ui.separator({}),
    }
    local left = {
        ui.label({ text = "Menus", fontWeight = "bold" }),
        ui.label({ text = "Start from a preset", color = "on_surface_variant", fontSize = 11 }),
        ui.row({ gap = 6, align = "center" }, {
            ui.select({
                options = (function()
                    local options = {}
                    for _, preset in ipairs(presets) do
                        table.insert(options, preset.name)
                    end
                    return options
                end)(),
                selectedIndex = selectedPresetIndex,
                flexGrow = 1,
                onChange = function(value)
                    local index = tonumber(value)
                    if index ~= nil then
                        selectedPresetIndex = math.clamp(index, 0, #presets - 1)
                        render()
                    end
                end,
            }),
            ui.button({
                text = "Add preset",
                glyph = "plus",
                enabled = #presets > 0,
                onClick = addPreset,
            }),
        }),
    }
    if #menuRows == 0 then
        table.insert(left, ui.label({ text = "No menus yet.", color = "on_surface_variant" }))
    else
        table.insert(left, ui.scroll({ key = "menu-list", height = 150, gap = 4 }, menuRows))
    end
    table.insert(left, menuEditor(menu))
    local right = {
        ui.label({ text = "Items", fontWeight = "bold" }),
    }
    if menu == nil then
        table.insert(right, ui.label({ text = "Create a menu to add items.", color = "on_surface_variant" }))
    else
        if #containerPath > 0 then
            table.insert(right, ui.label({
                text = "Nested items",
                color = "on_surface_variant",
            }))
        end
        table.insert(right, ui.scroll({
            key = "item-list-" .. menu.id .. "-" .. tostring(#containerPath),
            flexGrow = 1,
            gap = 4,
        }, items))
        table.insert(right, itemEditor(selectedItem()))
    end
    local importExportChildren = {
        ui.row({ align = "center", gap = 8 }, {
            ui.label({ text = "JSON import / export", fontWeight = "bold", flexGrow = 1 }),
            ui.button({ text = "Export + copy", glyph = "copy", onClick = exportJson }),
            ui.button({ text = "Import", glyph = "file-import", onClick = importJson }),
            ui.button({
                text = showJsonEditor and "Hide editor" or "Show editor",
                glyph = showJsonEditor and "chevron-up" or "chevron-down",
                onClick = function()
                    showJsonEditor = not showJsonEditor
                    render()
                end,
            }),
        }),
    }
    if showJsonEditor then
        table.insert(importExportChildren, ui.label({
            text = "Menu definitions (JSON)",
            color = "on_surface_variant",
            fontSize = 11,
        }))
        table.insert(importExportChildren, ui.input({
            key = "json-editor-" .. tostring(jsonRevision),
            value = jsonBuffer,
            placeholder = "Paste a version 1 menu JSON document here, then Import.",
            multiline = true,
            height = 110,
            onChange = function(value) jsonBuffer = value end,
        }))
        table.insert(importExportChildren, ui.label({
            text = "Button commands and Bash label expansions execute as your user.",
            color = "tertiary",
            fontSize = 10,
            maxLines = 2,
        }))
    end
    local importExport = ui.column({
        gap = 6, padding = 10, fill = "surface_container", radius = 10,
    }, importExportChildren)
    table.insert(top, ui.row({ gap = 12, align = "stretch" }, {
        ui.column({ width = 300, gap = 8 }, left),
        ui.column({ flexGrow = 1, gap = 8 }, right),
    }))
    table.insert(top, importExport)
    panel.render(ui.scroll({
        key = "context-menu-settings",
        flexGrow = 1,
        gap = 10,
        padding = 14,
    }, top))
end

function onOpen(_context)
    panelOpen = true
    showJsonEditor = false
    load()
    render()
end

function onClose()
    panelOpen = false
end

function onKey(chord, pressed)
    if chord == "Escape" and pressed then panel.close() end
end
