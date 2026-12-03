--!nonstrict

local M = {}
local ORDER = { Ctrl = 1, Alt = 2, Shift = 3 }

function M.normalize(value)
    if type(value) ~= "string" or #value > 40 then return nil end
    if string.sub(value, 1, 1) == "+"
        or string.sub(value, -1) == "+"
        or string.find(value, "%+%+") ~= nil then
        return nil
    end
    local parts = {}
    for part in string.gmatch(value, "[^+]+") do
        table.insert(parts, string.match(part, "^%s*(.-)%s*$"))
    end
    if #parts < 2 or #parts > 3 then return nil end

    local modifiers = {}
    local key = string.upper(parts[#parts])
    if #key ~= 1 or string.match(key, "^[A-Z0-9]$") == nil then return nil end
    for index = 1, #parts - 1 do
        local part = string.lower(parts[index])
        local modifier = if part == "control" then "Ctrl"
            elseif part == "option" then "Alt"
            elseif part == "ctrl" then "Ctrl"
            elseif part == "alt" then "Alt"
            elseif part == "shift" then "Shift"
            else nil
        if modifier == nil or modifiers[modifier] then return nil end
        modifiers[modifier] = true
    end
    if modifiers.Ctrl == modifiers.Alt then return nil end
    if modifiers.Shift and string.match(key, "^[A-Z]$") == nil then return nil end

    local ordered = {}
    for modifier in pairs(modifiers) do table.insert(ordered, modifier) end
    table.sort(ordered, function(a, b) return ORDER[a] < ORDER[b] end)
    table.insert(ordered, key)
    return table.concat(ordered, "+")
end

function M.display(value)
    local normalized = M.normalize(value)
    if normalized == nil then return "" end
    local glyphs = { Ctrl = "⌃", Alt = "⌥", Shift = "⇧" }
    local display = {}
    for part in string.gmatch(normalized, "[^+]+") do
        table.insert(display, glyphs[part] or string.upper(part))
    end
    return table.concat(display)
end

return M
