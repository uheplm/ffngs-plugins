--!nonstrict

local M = {}
local keys = require("./keys.luau")
local FILE_NAME = "menus.json"
local MAX_MENUS = 100
local MAX_ITEMS = 500
local MAX_DEPTH = 8
local ITEM_TYPES = {
    label = true, button = true, submenu = true, row = true,
    dmenu_list = true, separator = true, image = true, slider = true, toggle = true,
}

local function validText(value, maximum)
    return type(value) == "string"
        and #value <= maximum
        and string.find(value, "\0", 1, true) == nil
end

function M.default()
    return { version = 1, menus = {} }
end

local function validId(value)
    return type(value) == "string"
        and #value > 0
        and #value <= 64
        and string.match(value, "^[%w_-]+$") ~= nil
end

M.isValidId = validId

local function validColor(value)
    if value == nil or value == "" then return true end
    if type(value) ~= "string" or #value > 32 then return false end
    if string.sub(value, 1, 1) == "#" then
        return (#value == 7 or #value == 9)
            and string.match(value, "^#[%x]+$") ~= nil
    end
    local role, alpha = string.match(value, "^([%a_][%w_]*)/([%d%.]+)$")
    if role == nil then
        role = value
    else
        alpha = tonumber(alpha)
        if alpha == nil or alpha < 0 or alpha > 1 then return false end
    end
    return string.match(role, "^[%a_][%w_]*$") ~= nil
        and noctalia.getColor(role) ~= nil
end

M.isValidColor = validColor

local function validateItems(items, depth, seen, counter, parentType)
    if type(items) ~= "table" then return false, "items must be an array" end
    if depth > MAX_DEPTH then return false, "submenu nesting exceeds 8 levels" end
    for _, item in ipairs(items) do
        counter.count += 1
        if counter.count > MAX_ITEMS then return false, "menu has more than 500 items" end
        if type(item) ~= "table" or not ITEM_TYPES[item.type] then
            return false, "each item must have a supported menu item type"
        end
        if not validId(item.id) or seen[item.id] then
            return false, "item IDs must be unique and use letters, numbers, _ or -"
        end
        seen[item.id] = true
        if type(item.label) ~= "string" or #item.label > 1000 then
            return false, "item labels must be strings of at most 1000 characters"
        end
        if not validColor(item.color) or not validColor(item.background) then
            return false, "colors must be theme roles, theme roles with alpha, or #RRGGBB/#RRGGBBAA hex"
        end
        if item.fontSize ~= nil and
            (type(item.fontSize) ~= "number" or item.fontSize < 8 or item.fontSize > 48) then
            return false, "fontSize must be a number from 8 to 48"
        end
        if item.fontWeight ~= nil and item.fontWeight ~= "normal"
            and item.fontWeight ~= "medium" and item.fontWeight ~= "semibold"
            and item.fontWeight ~= "bold" then
            return false, "fontWeight must be normal, medium, semibold, or bold"
        end
        if item.textAlign ~= nil and item.textAlign ~= "start"
            and item.textAlign ~= "center" and item.textAlign ~= "end" then
            return false, "textAlign must be start, center, or end"
        end
        for _, key in ipairs({ "paddingH", "paddingV" }) do
            local value = item[key]
            if value ~= nil and
                (type(value) ~= "number" or value < 0 or value > 64) then
                return false, key .. " must be a number from 0 to 64"
            end
        end
        local glyphHasExpansion = type(item.glyph) == "string"
            and string.find(item.glyph, "%$%(") ~= nil
        if item.glyph ~= nil and
            (not validText(item.glyph, 1000)
                or (#item.glyph > 80 and not glyphHasExpansion)) then
            return false, "glyph names must be at most 80 characters, or 1000 with Bash substitution"
        end
        if item.shortcut ~= nil and
            (type(item.shortcut) ~= "string" or #item.shortcut > 40) then
            return false, "shortcuts must be strings of at most 40 characters"
        end
        if item.shortcut ~= nil and item.shortcut ~= "" then
            if item.type ~= "button" or keys.normalize(item.shortcut) == nil then
                return false, "button shortcuts must use Ctrl or Alt with a letter or digit"
            end
        end
        if item.afterClick ~= nil and
            ((item.type ~= "button" and item.type ~= "dmenu_list")
                or (item.afterClick ~= "close" and item.afterClick ~= "refresh")) then
            return false, "afterClick must be close or refresh on buttons or dmenu lists"
        end
        if item.refreshDelay ~= nil and
            ((item.type ~= "button" and item.type ~= "dmenu_list")
                or type(item.refreshDelay) ~= "number"
                or item.refreshDelay < 0 or item.refreshDelay > 10000) then
            return false, "refreshDelay must be a number from 0 to 10000 on buttons or dmenu lists"
        end
        if item.loadingLabel ~= nil and item.type ~= "dmenu_list" then
            return false, "loadingLabel is only valid on dmenu lists"
        end
        if item.displayMode ~= nil and
            (item.type ~= "dmenu_list"
                or (item.displayMode ~= "submenu" and item.displayMode ~= "inline")) then
            return false, "dmenu displayMode must be submenu or inline"
        end
        if item.type ~= "toggle"
            and (item.initialState ~= nil or item.onEnable ~= nil or item.onDisable ~= nil) then
            return false, "initialState, onEnable, and onDisable are only valid on toggles"
        end
        if item.flex ~= nil and
            (parentType ~= "row" or item.type ~= "button"
                or type(item.flex) ~= "number" or item.flex < 0 or item.flex > 100) then
            return false, "flex weights must be numbers from 0 to 100 on row buttons"
        end
        if item.align ~= nil and
            (parentType ~= "row" or item.type ~= "button"
                or (item.align ~= "start" and item.align ~= "center" and item.align ~= "end")) then
            return false, "content alignment must be start, center, or end on row buttons"
        end
        if item.type == "row" then
            if item.gap ~= nil and
                (type(item.gap) ~= "number" or item.gap < 0 or item.gap > 48) then
                return false, "row gaps must be numbers from 0 to 48"
            end
            if item.padding ~= nil and
                (type(item.padding) ~= "number" or item.padding < 0 or item.padding > 64) then
                return false, "row padding must be a number from 0 to 64"
            end
        elseif item.padding ~= nil then
            return false, "only rows may use the legacy padding field"
        end
        if item.type == "image" then
            if not validText(item.source, 1000) then
                return false, "image sources must be strings of at most 1000 characters"
            end
            if item.height ~= nil and
                (type(item.height) ~= "number" or item.height < 24 or item.height > 1000) then
                return false, "image height must be a number from 24 to 1000"
            end
            if item.fit ~= nil and item.fit ~= "cover" and item.fit ~= "contain" then
                return false, "image fit must be cover or contain"
            end
            if item.children ~= nil or item.command ~= nil then
                return false, "images cannot contain children or commands"
            end
        elseif item.type == "slider" then
            local minimum = item.min == nil and 0 or item.min
            local maximum = item.max == nil and 100 or item.max
            local precision = item.precision == nil and 0 or item.precision
            if type(minimum) ~= "number" or minimum < -1000000 or minimum > 1000000
                or type(maximum) ~= "number" or maximum < -1000000 or maximum > 1000000
                or maximum <= minimum then
                return false, "slider min/max must be numbers with min less than max"
            end
            if type(precision) ~= "number" or precision ~= math.floor(precision)
                or precision < 0 or precision > 6 then
                return false, "slider precision must be a whole number from 0 to 6"
            end
            local step = item.step == nil and 10 ^ -precision or item.step
            if type(step) ~= "number" or step < 0.000001
                or step > maximum - minimum then
                return false, "slider step must be positive and no greater than its range"
            end
            if item.initialValue ~= nil and type(item.initialValue) ~= "number"
                and not validText(item.initialValue, 1000) then
                return false, "slider initial values must be numbers or strings of at most 1000 characters"
            end
            if type(item.command) ~= "string" or #item.command > 4000 then
                return false, "slider commands must be strings of at most 4000 characters"
            end
            if item.children ~= nil then
                return false, "sliders cannot contain children"
            end
        elseif item.type == "toggle" then
            if item.initialState ~= nil and type(item.initialState) ~= "boolean"
                and not validText(item.initialState, 1000) then
                return false, "toggle initial states must be booleans or strings of at most 1000 characters"
            end
            for _, key in ipairs({ "onEnable", "onDisable" }) do
                if item[key] ~= nil and not validText(item[key], 4000) then
                    return false, key .. " must be a string of at most 4000 characters"
                end
            end
            if item.command ~= nil or item.source ~= nil or item.children ~= nil then
                return false, "toggles cannot use commands, sources, or children"
            end
        elseif item.type == "button" then
            if type(item.command) ~= "string" or #item.command > 4000 then
                return false, "button commands must be strings of at most 4000 characters"
            end
            if item.children ~= nil then return false, "buttons cannot contain children" end
        elseif item.type == "label" then
            if item.children ~= nil or item.command ~= nil then
                return false, "labels cannot contain children or commands"
            end
        elseif item.type == "dmenu_list" then
            if not validText(item.source, 8000) then
                return false, "dmenu list source commands must be strings of at most 8000 characters"
            end
            if not validText(item.command, 4000) then
                return false, "dmenu list handlers must be strings of at most 4000 characters"
            end
            if item.loadingLabel ~= nil and not validText(item.loadingLabel, 200) then
                return false, "dmenu loading labels must be strings of at most 200 characters"
            end
            if item.children ~= nil then
                return false, "dmenu lists cannot contain configured children"
            end
        elseif item.type == "separator" then
            if item.children ~= nil or item.command ~= nil or item.source ~= nil then
                return false, "separators cannot contain children or commands"
            end
        elseif item.type == "submenu" or item.type == "row" then
            if item.command ~= nil then return false, "containers cannot have commands" end
            local children = item.children or {}
            local ok, err = validateItems(children, depth + 1, seen, counter, item.type)
            if not ok then return false, err end
            if item.type == "row" then
                for _, child in ipairs(children) do
                    if child.type ~= "button" then
                        return false, "button rows may contain buttons only"
                    end
                end
            end
        end
    end
    return true
end

local function validateDmenuLayout(layout)
    if layout == nil then return true end
    if type(layout) ~= "table" then return false, "layout must be an object" end
    for key, value in pairs(layout) do
        if key == "background" or key == "itemBackground" then
            if not validColor(value) then
                return false, key .. " must be a theme role or hex color"
            end
        else
            local minimum, maximum
            if key == "maxHeight" then
                minimum, maximum = 350, 1000
            elseif key == "itemGap" then
                minimum, maximum = 0, 48
            elseif key == "padding" then
                minimum, maximum = 0, 64
            else
                return false, "layout contains unsupported field " .. tostring(key)
            end
            if type(value) ~= "number" or value < minimum or value > maximum then
                return false, key .. " is outside its supported range"
            end
        end
    end
    return true
end

function M.validateDmenuOutput(data)
    if type(data) ~= "table" or type(data.items) ~= "table" then
        return false, "expected a JSON object with an items array"
    end
    if #data.items > MAX_ITEMS then
        return false, "dmenu list output has more than 500 items"
    end
    for _, item in ipairs(data.items) do
        if type(item) ~= "table" or not validText(item.label, 1000) then
            return false, "each dmenu choice needs a label of at most 1000 characters"
        end
        if item.value ~= nil and not validText(item.value, 4000) then
            return false, "dmenu choice values must be strings of at most 4000 characters"
        end
        if item.glyph ~= nil and not validText(item.glyph, 80) then
            return false, "dmenu choice glyphs must be strings of at most 80 characters"
        end
        if not validColor(item.color) or not validColor(item.background) then
            return false, "dmenu choice colors must be theme roles or hex colors"
        end
    end
    local valid, err = validateDmenuLayout(data.layout)
    if not valid then return false, err end
    return true
end

function M.validate(data)
    if type(data) ~= "table" or data.version ~= 1 or type(data.menus) ~= "table" then
        return false, "expected a version 1 object with a menus array"
    end
    if #data.menus > MAX_MENUS then return false, "there may be at most 100 menus" end
    local menuIds = {}
    for _, menu in ipairs(data.menus) do
        if type(menu) ~= "table" or not validId(menu.id) or menuIds[menu.id] then
            return false, "menu IDs must be unique and use letters, numbers, _ or -"
        end
        menuIds[menu.id] = true
        if type(menu.name) ~= "string" or #menu.name > 120 then
            return false, "menu names must be strings of at most 120 characters"
        end
        if menu.showName ~= nil and type(menu.showName) ~= "boolean" then
            return false, "showName must be a boolean"
        end
        if menu.showSettingsButton ~= nil and type(menu.showSettingsButton) ~= "boolean" then
            return false, "showSettingsButton must be a boolean"
        end
        for _, key in ipairs({ "maxHeight", "itemGap", "padding" }) do
            local value = menu[key]
            local minimum, maximum = 0, 64
            if key == "maxHeight" then
                minimum, maximum = 350, 1000
            elseif key == "itemGap" then
                maximum = 48
            end
            if value ~= nil and
                (type(value) ~= "number" or value < minimum or value > maximum) then
                return false, key .. " is outside its supported range"
            end
        end
        if not validColor(menu.background) then return false, "invalid menu background color" end
        local ok, err = validateItems(menu.items or {}, 1, {}, { count = 0 })
        if not ok then return false, err end
    end
    return true
end

local function dataPath()
    local directory, err = noctalia.pluginDataDir()
    if type(directory) ~= "string" or directory == "" then
        return nil, tostring(err or "plugin data directory is unavailable")
    end
    return directory .. "/" .. FILE_NAME
end

function M.load()
    local path, pathError = dataPath()
    if path == nil then return nil, pathError end
    if not noctalia.fileExists(path) then return M.default() end
    local contents, readError = noctalia.readFile(path)
    if type(contents) ~= "string" then
        return nil, tostring(readError or "could not read menu definitions")
    end
    local decoded, data = pcall(noctalia.json.decode, contents)
    if not decoded then return nil, "invalid menus.json: " .. tostring(data) end
    local valid, validationError = M.validate(data)
    if not valid then return nil, "invalid menus.json: " .. validationError end
    for _, menu in ipairs(data.menus) do menu.width = nil end
    return data
end

function M.encode(data)
    local valid, validationError = M.validate(data)
    if not valid then return nil, validationError end
    local encoded, result = pcall(noctalia.json.encode, data)
    if not encoded or type(result) ~= "string" then
        return nil, "could not encode menu definitions: " .. tostring(result)
    end
    return result
end

function M.save(data)
    local encoded, encodeError = M.encode(data)
    if encoded == nil then return false, encodeError end
    local path, pathError = dataPath()
    if path == nil then return false, pathError end
    local written, writeError = noctalia.writeFile(path, encoded)
    if not written then
        return false, tostring(writeError or "could not write menu definitions")
    end
    return true
end

return M
