--!nonstrict

local function toBrailleDigit(value)
    local pattern = 0x20
    local dots = {
        { weight = 8, dot = 0x01 },
        { weight = 4, dot = 0x02 },
        { weight = 2, dot = 0x08 },
        { weight = 1, dot = 0x10 },
    }

    for _, bit in ipairs(dots) do
        if math.floor(value / bit.weight) % 2 == 1 then
            pattern = pattern + bit.dot
        end
    end

    return utf8.char(0x2800 + pattern)
end

local function render()
    local time = os.date("*t")
    local hours = string.format("%02d", time.hour)
    local minutes = string.format("%02d", time.min)
    local seconds = string.format("%02d", time.sec)

    local display = string.format(
        "%s%s:%s%s:%s%s",
        toBrailleDigit(tonumber(hours:sub(1, 1))),
        toBrailleDigit(tonumber(hours:sub(2, 2))),
        toBrailleDigit(tonumber(minutes:sub(1, 1))),
        toBrailleDigit(tonumber(minutes:sub(2, 2))),
        toBrailleDigit(tonumber(seconds:sub(1, 1))),
        toBrailleDigit(tonumber(seconds:sub(2, 2)))
    )

    desktopWidget.render(ui.column({
        fill = "surface_container",
        radius = 6,
        paddingH = 8,
        paddingV = 2,
        align = "center",
    }, {
        ui.label({
            text = display,
            fontSize = 22,
            fontFamily = "monospace",
            color = "primary",
        }),
    }))
end

desktopWidget.setWantsSecondTicks(true)

function update()
    render()
end

render()
