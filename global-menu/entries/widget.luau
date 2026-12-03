--!nonstrict
-- widget.luau - the bar menu bar for amancode22/global-menu
--
-- Renders the focused application's name plus one label per top-level
-- menu, the way a native macOS menu bar behaves. Clicking the app name
-- opens the application menu (About / window controls / Quit); clicking
-- a label opens (or switches, or closes) the shared popup panel, which
-- reads the selection from the plugin state channel.

local PANEL_ID = "amancode22/global-menu:menu"

-- Corner radii follow the shell's roundness setting (shell.corner_radius_scale,
-- plugin API 26+); the raw pixel value is used if the setting cannot be read.
-- The scale is read once at the start of each render, not once per element, and
-- render() runs again whenever the config reloads, so changes still show up.
local radiusScale = nil

local function refreshRadiusScale()
    local ok, scale = pcall(noctalia.getSetting, "shell.corner_radius_scale")
    radiusScale = (ok and type(scale) == "number") and scale or false
end

local function getRadius(baseRadius)
    if radiusScale == nil then refreshRadiusScale() end
    if radiusScale then return math.floor(baseRadius * radiusScale) end
    return baseRadius
end

-- Highlight appearance comes from two plugin settings; the defaults ("primary",
-- "tint") reproduce the original faint primary tint.
local ACCENT_ROLES = { primary = true, secondary = true, tertiary = true }

local function accentRole()
    local role = noctalia.getConfig("highlight_color")
    if ACCENT_ROLES[role] then return role end
    return "primary"
end

local function isSolid()
    return noctalia.getConfig("highlight_style") == "solid"
end

-- Fill of a lit element: a faint tint (alpha is the tint strength) or the solid role.
local function litFill(alpha)
    local role = accentRole()
    if isSolid() then return role end
    return role .. "/" .. alpha
end

-- Text or glyph colour on a lit element.
local function litForeground()
    local role = accentRole()
    if isSolid() then return "on_" .. role end
    return role
end

local FONT_WEIGHTS = {
    normal = true, medium = true, semibold = true, bold = true,
}
local lastWidgetSettings = nil

local function numberSetting(key, fallback, minimum, maximum)
    local value = tonumber(noctalia.getConfig(key)) or fallback
    return math.clamp(value, minimum, maximum)
end

local function fontSettings()
    local weight = noctalia.getConfig("menu_font_weight")
    if not FONT_WEIGHTS[weight] then weight = "normal" end
    return {
        fontFamily = tostring(noctalia.getConfig("menu_font_family") or ""),
        fontWeight = weight,
        fontSize = numberSetting("font_size", 13, 8, 30),
        letterSpacing = numberSetting("letter_spacing", 0, 0, 3),
    }
end

local function appFontSettings()
    local weight = noctalia.getConfig("app_font_weight")
    if not FONT_WEIGHTS[weight] then weight = "normal" end
    return {
        fontFamily = tostring(noctalia.getConfig("app_font_family") or ""),
        fontWeight = weight,
        fontSize = numberSetting("app_font_size", 13, 8, 30),
        letterSpacing = numberSetting("app_letter_spacing", 0, 0, 3),
    }
end

local function trackedText(text, spacing)
    text = tostring(text or "")
    if spacing <= 0 or utf8 == nil or utf8.codes == nil or utf8.char == nil then
        return text
    end
    local parts = {}
    local ok = pcall(function()
        local points = {}
        for _, code in utf8.codes(text) do
            table.insert(points, utf8.char(code))
        end
        local thinSpaces = string.rep("\226\128\137", spacing)
        for index, point in ipairs(points) do
            parts[#parts + 1] = point
            if index < #points then parts[#parts + 1] = thinSpaces end
        end
    end)
    return ok and table.concat(parts) or text
end

local function pillPaddingX()
    return numberSetting("padding_x", 7, 0, 32)
end

local function pillPaddingY()
    return numberSetting("padding_y", 2, 0, 16)
end

local function widgetGap()
    return numberSetting("widget_gap", 8, 0, 32)
end

local function publishWidgetSettings()
    local settings = fontSettings()
    settings.showAppIcon = noctalia.getConfig("show_app_icon") == true
    settings.popupMaxHeight = numberSetting("popup_max_height", 420, 160, 620)
    settings.itemBackground = noctalia.getConfig("item_background") or "subtle"
    settings.itemHoverColor = noctalia.getConfig("item_hover_color") or "highlight"
    settings.itemGap = numberSetting("item_gap", 3, 0, 20)
    settings.itemContentGap = numberSetting("item_content_gap", 10, 0, 24)
    settings.itemPaddingX = numberSetting("item_padding_x", 12, 0, 32)
    settings.itemPaddingY = numberSetting("item_padding_y", 0, 0, 16)
    if lastWidgetSettings ~= nil then
        local unchanged = true
        for key, value in pairs(settings) do
            if lastWidgetSettings[key] ~= value then
                unchanged = false
                break
            end
        end
        if unchanged then return end
    end
    lastWidgetSettings = settings
    noctalia.state.set("widgetSettings", settings)
end

-- reserved openMenu labels the popup panel understands
local APP_MENU = "__app__"
local OVERFLOW_MENU = "__overflow__"

local data = nil        -- last published menu snapshot
local openMenu = nil    -- what the panel shows: a menu label or a reserved one
local hoveredEntry = nil

-- a close+reopen round in flight (re-anchoring the popup under a newly
-- clicked label); if the reopen gets lost, update() tries once more
local pendingReopenSince = nil
local REOPEN_GRACE_MS = 800
local TICK_MS = 250

-- bar fitting: a bar widget has no width to read, so the strip is
-- budgeted from the output's logical width and the pills are measured
-- with conservative per-character estimates. Labels that would overflow
-- move under a » button instead of being cut off by the bar edge.
local PILL_ICON_SIZE = 16
local PILL_ICON_GAP = 5
local CHAR_NARROW = 7.4     -- average px per Latin character
local CHAR_WIDE = 13.0      -- CJK / fullwidth codepoints
local lastOverflowKey = nil

-- ---------------------------------------------------------------- helpers

local function visibleMenus()
    if data == nil or data.tree == nil then return {} end
    local labels = {}
    for _, node in ipairs(data.tree) do
        if type(node) == "table" and node.separator ~= true and
                node.label ~= nil and node.label ~= "" then
            table.insert(labels, node.label)
        end
    end
    -- 0 (the default) shows every top-level menu; the width budget below
    -- decides what fits, so labels are only dropped when a cap is set on
    -- purpose
    local maxMenus = tonumber(noctalia.getConfig("max_menus")) or 0
    if maxMenus > 0 then
        while #labels > maxMenus do
            table.remove(labels)
        end
    end
    return labels
end

local function appName()
    if data == nil then return nil end
    if data.appName ~= nil and data.appName ~= "" then return data.appName end
    if data.app ~= nil and data.app ~= "" then return data.app end
    if data.title ~= nil and data.title ~= "" then return data.title end
    return nil
end

local function showAppName()
    if noctalia.getConfig("show_app_name") == false then return false end
    return appName() ~= nil
end

local iconCache = {}

local function appIconPath(size)
    if data == nil or data.app == nil or data.app == "" then return nil end
    local key = tostring(data.app) .. ":" .. tostring(size)
    if iconCache[key] == nil then
        local ok, path = pcall(function()
            return noctalia.appIconPath(tostring(data.app), size)
        end)
        iconCache[key] = (ok and path ~= nil) and path or false
    end
    local cached = iconCache[key]
    return cached ~= false and cached or nil
end

-- text width in logical px; utf8 codepoint aware (CJK reads wider), with
-- a plain byte-count fallback when utf8 is unavailable
local function textWidth(text, bold, fontSize)
    local w = 0
    local counted = false
    if utf8 ~= nil and utf8.codes ~= nil then
        pcall(function()
            for _, code in utf8.codes(text or "") do
                if code == 0x2009 then
                    w = w + 3.25
                elseif code >= 0x2E80 then
                    w = w + CHAR_WIDE
                else
                    w = w + CHAR_NARROW
                end
            end
            counted = true
        end)
    end
    if not counted then w = #(text or "") * CHAR_NARROW end
    if bold then w = w * 1.08 end
    return w * ((fontSize or fontSettings().fontSize) / 13)
end

local function pillWidth(text, bold, fontSize)
    return pillPaddingX() * 2 + textWidth(text, bold, fontSize)
end

-- the width the menu strip may occupy: an explicit bar_max_width wins;
-- otherwise half of this bar's output width in logical px, clamped
local function barBudget()
    if barWidget.isVertical() then return nil end
    local cfg = tonumber(noctalia.getConfig("bar_max_width")) or 0
    if cfg > 0 then return cfg end

    local logical = nil
    local outName = nil
    pcall(function() outName = barWidget.outputName() end)
    local outputs = nil
    pcall(function() outputs = noctalia.outputs() end)
    if type(outputs) == "table" then
        for _, output in ipairs(outputs) do
            if type(output) == "table" and output.width ~= nil and
                    (outName == nil or output.name == outName) then
                local scale = tonumber(output.scale) or 1
                if scale < 1 then scale = 1 end
                logical = (tonumber(output.width) or 0) / scale
                break
            end
        end
    end
    if logical == nil or logical <= 0 then return 640 end
    return math.clamp(logical * 0.5, 300, 1000)
end

-- split the menus into labels that fit and labels that overflow
local function layoutLabels()
    local menus = visibleMenus()
    local budget = barBudget()
    if budget == nil then return menus, {} end

    local gap = widgetGap()
    local used = 0
    if showAppName() and appName() ~= nil then
        local appFont = appFontSettings()
        local iconWidth = noctalia.getConfig("show_app_icon") == true
                and (PILL_ICON_SIZE + PILL_ICON_GAP) or 0
        used = pillWidth(
                trackedText(appName(), appFont.letterSpacing),
                appFont.fontWeight == "bold" or appFont.fontWeight == "semibold",
                appFont.fontSize) + iconWidth + gap
    end

    local visible = {}
    local overflow = {}
    for index, label in ipairs(menus) do
        local w = pillWidth(trackedText(label, fontSettings().letterSpacing), false)
                + gap
        if #visible > 0 and used + w > budget then
            for tail = index, #menus do
                table.insert(overflow, menus[tail])
            end
            break
        end
        used = used + w
        table.insert(visible, label)
    end
    return visible, overflow
end

-- point the popup at a menu and make sure it is open. When it is already
-- open we close it and reopen right away, so the shell re-anchors it under
-- the freshly clicked label instead of leaving it where it was standing
local function showMenu(label)
    if pendingReopenSince ~= nil then
        -- a reopen is still in flight; it will land showing this menu
        openMenu = label
        noctalia.state.set("openMenu", label)
        return
    end
    local panelOpen = noctalia.state.get("panelOpen") == true
    openMenu = label
    noctalia.state.set("openMenu", label)
    if not panelOpen then
        noctalia.togglePanel(PANEL_ID)
        return
    end
    pendingReopenSince = noctalia.nowMs()
    noctalia.togglePanel(PANEL_ID)     -- close it where it stands...
    noctalia.togglePanel(PANEL_ID)     -- ...and reopen anchored at this click
end

-- clicking a label: open the panel, switch its menu, or close it again
local function onMenuClick(label)
    local panelOpen = noctalia.state.get("panelOpen") == true
    if panelOpen and openMenu == label then
        noctalia.togglePanel(PANEL_ID)          -- closes the popup
        return
    end
    showMenu(label)
end

-- clicking the app name behaves like macOS: it opens the application's
-- own menu (About, Minimize, Maximize, Resize, Quit), or closes the popup
-- when that menu is already showing
local function openOrToggle()
    local panelOpen = noctalia.state.get("panelOpen") == true
    if panelOpen and openMenu == APP_MENU then
        noctalia.togglePanel(PANEL_ID)          -- closes the popup
        return
    end
    showMenu(APP_MENU)
end

function onClick()
    openOrToggle()
end

-- ----------------------------------------------------------------- render

local function render()
    refreshRadiusScale()
    publishWidgetSettings()
    local name = appName()
    if data == nil or (name == nil and #visibleMenus() == 0) then
        barWidget.setVisible(false)
        return
    end

    local container = barWidget.isVertical() and ui.column or ui.row
    local panelOpen = noctalia.state.get("panelOpen") == true
    local visible, overflow = layoutLabels()
    local children = {}
    -- Hover is handled by each entry, not by the widget-wide onHover hook.
    local function entryHover(key)
        return function(state)
            if state == "true" then
                if hoveredEntry ~= key then
                    hoveredEntry = key
                    render()
                end
            elseif hoveredEntry == key then
                hoveredEntry = nil
                render()
            end
        end
    end

    if showAppName() then
        local appFont = appFontSettings()
        local tooltip = data.title
        if tooltip == nil or tooltip == "" then tooltip = name end
        -- macOS style: the app name lights up while its own menu (or the
        -- About view reached from it) is open
        local appActive = panelOpen and
                (openMenu == APP_MENU or openMenu == "__about__")
        local appHovered = hoveredEntry == "app-name"
        local appHighlighted = appActive or appHovered
        local appChildren = {}
        if noctalia.getConfig("show_app_icon") == true then
            local path = appIconPath(PILL_ICON_SIZE)
            if path ~= nil then
                appChildren[#appChildren + 1] = ui.image({
                    path = path, width = PILL_ICON_SIZE, height = PILL_ICON_SIZE,
                    radius = getRadius(4), fit = "contain",
                })
            else
                appChildren[#appChildren + 1] = ui.glyph({
                    name = "app-window", size = PILL_ICON_SIZE,
                    color = appHighlighted and litForeground() or accentRole(),
                })
            end
        end
        appChildren[#appChildren + 1] = ui.label({
            text = trackedText(name, appFont.letterSpacing),
            fontFamily = appFont.fontFamily ~= "" and appFont.fontFamily or nil,
            fontSize = appFont.fontSize,
            fontWeight = appFont.fontWeight,
            color = appHighlighted and litForeground() or accentRole(),
        })
        table.insert(children, ui.row({
            key = "app-name",
            gap = PILL_ICON_GAP,
            align = "center",
            paddingH = pillPaddingX(),
            paddingV = pillPaddingY(),
            radius = getRadius(6),
            fill = appActive and litFill("0.16") or
                    (appHovered and (accentRole() .. "/0.12") or nil),
            onClick = function() openOrToggle() end,
            onHover = entryHover("app-name"),
            tooltip = tooltip,
        }, appChildren))
    end

    for index, label in ipairs(visible) do
        -- the menu whose popup is open gets its own lit pill, so the bar
        -- always shows which dropdown belongs to which label
        local active = panelOpen and openMenu == label
        local key = "menu-" .. tostring(index) .. "-" .. label
        local hovered = hoveredEntry == key
        table.insert(children, ui.row({
            key = key,
            gap = 0,
            align = "center",
            paddingH = pillPaddingX(),
            paddingV = pillPaddingY(),
            radius = getRadius(6),
            fill = active and litFill("0.16") or
                    (hovered and (accentRole() .. "/0.12") or nil),
            onClick = function() onMenuClick(label) end,
            onHover = entryHover(key),
            tooltip = label,
        }, {
            ui.label({ text = trackedText(label, fontSettings().letterSpacing),
                       fontFamily = fontSettings().fontFamily ~= "" and
                               fontSettings().fontFamily or nil,
                       fontSize = fontSettings().fontSize,
                       fontWeight = fontSettings().fontWeight,
                       color = (active or hovered) and litForeground() or nil }),
        }))
    end

    if #overflow > 0 then
        -- everything that did not fit stays reachable under »
        local moreActive = panelOpen and openMenu == OVERFLOW_MENU
        local moreHovered = hoveredEntry == "menu-more"
        table.insert(children, ui.row({
            key = "menu-more",
            gap = 0,
            align = "center",
            paddingH = pillPaddingX(),
            paddingV = pillPaddingY(),
            radius = getRadius(6),
            fill = moreActive and litFill("0.16") or
                    (moreHovered and (accentRole() .. "/0.12") or nil),
            onClick = function() onMenuClick(OVERFLOW_MENU) end,
            onHover = entryHover("menu-more"),
            tooltip = "More menus",
        }, {
            ui.glyph({
                name = "chevrons-right", size = 14,
                color = (moreActive or moreHovered) and litForeground() or
                        "on_surface/0.6",
            }),
        }))
    end

    -- publish the overflowed labels for the panel's » surface
    local overflowKey = table.concat(overflow, "\n")
    if overflowKey ~= lastOverflowKey then
        lastOverflowKey = overflowKey
        noctalia.state.set("overflow", #overflow > 0 and overflow or nil)
    end

    barWidget.setVisible(true)
    barWidget.render(container({ gap = widgetGap(), align = "center" }, children))
end

-- ------------------------------------------------------------- wiring

noctalia.state.watch("menu", function(value)
    data = value
    if data ~= nil then
        -- a fresh application may not contain the remembered selection;
        -- follow macOS and land on the application menu instead
        if openMenu ~= APP_MENU then
            local known = false
            for _, label in ipairs(visibleMenus()) do
                if label == openMenu then
                    known = true
                    break
                end
            end
            if not known then
                openMenu = APP_MENU
                noctalia.state.set("openMenu", APP_MENU)
            end
        end
    end
    render()
end)

noctalia.state.watch("openMenu", function(value)
    if value ~= nil then openMenu = value end
    -- re-render so the lit pill follows what the popup now shows
    render()
end)

-- opening/closing the popup lights or dims the active label's pill; the
-- open event also settles a close+reopen round
noctalia.state.watch("panelOpen", function(value)
    if value == true then
        pendingReopenSince = nil
    end
    render()
end)

-- self-healing for the close+reopen round: if the reopen request was lost
-- the popup would stay closed, so try exactly once more after a grace period
function update()
    if pendingReopenSince == nil then return end
    if noctalia.state.get("panelOpen") == true then
        pendingReopenSince = nil
        return
    end
    if noctalia.nowMs() - pendingReopenSince > REOPEN_GRACE_MS then
        pendingReopenSince = nil
        noctalia.togglePanel(PANEL_ID)
    end
end

noctalia.setUpdateInterval(TICK_MS)

render()
