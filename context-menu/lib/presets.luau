--!nonstrict

local function label(id, text, glyph)
    return { id = id, type = "label", label = text, glyph = glyph or "" }
end

local function button(id, text, glyph, command, shortcut)
    return {
        id = id,
        type = "button",
        label = text,
        glyph = glyph or "",
        command = command,
        shortcut = shortcut or "",
    }
end

local function submenu(id, text, glyph, children)
    return {
        id = id,
        type = "submenu",
        label = text,
        glyph = glyph or "",
        children = children,
    }
end

local function separator(id)
    return { id = id, type = "separator", label = "Separator" }
end

local function dmenu(id, text, glyph, source, handler)
    return {
        id = id,
        type = "dmenu_list",
        label = text,
        glyph = glyph or "",
        source = source,
        command = handler,
    }
end

local function row(id, children)
    return {
        id = id, type = "row", label = "", children = children,
        gap = 4, padding = 0,
    }
end

local wifiSource = [=[nmcli -t -e yes -f IN-USE,SSID,SECURITY device wifi list --rescan yes |
python3 -c 'import json,sys
def fields(line):
    result=[]; value=[]; escaped=False
    for char in line.rstrip("\n"):
        if escaped:
            value.append({"n":"\n","r":"\r","t":"\t"}.get(char,char))
            escaped=False
        elif char=="\\":
            escaped=True
        elif char==":":
            result.append("".join(value)); value=[]
        else:
            value.append(char)
    if escaped: value.append("\\")
    result.append("".join(value))
    return result
items=[]
for line in sys.stdin:
    parts=fields(line)
    if len(parts)==3 and parts[1]:
        item={"label":parts[1],"value":parts[1],"glyph":"wifi"}
        if parts[0]=="*":
            item.update({"background":"primary","color":"on_primary"})
        items.append(item)
print(json.dumps({"items":items,"layout":{"maxHeight":440,"itemGap":4}}))'
]=]

local bluetoothSource = [=[bluetoothctl devices Paired |
python3 -c 'import json,sys
items=[]
for line in sys.stdin:
    parts=line.rstrip("\n").split(" ",2)
    if len(parts)==3 and parts[0]=="Device":
        items.append({"label":parts[2],"value":parts[1],"glyph":"bluetooth"})
print(json.dumps({"items":items,"layout":{"maxHeight":440,"itemGap":4}}))'
]=]

local playerSource = [=[playerctl -l |
python3 -c 'import json,sys
items=[]
for line in sys.stdin:
    name=line.strip()
    if name:
        items.append({"label":name,"value":name,"glyph":"player-play"})
print(json.dumps({"items":items,"layout":{"maxHeight":360,"itemGap":4}}))'
]=]

local batteryStatus = [=[$(for battery in /sys/class/power_supply/*; do
    if [ -r "$battery/type" ] && [ "$(cat "$battery/type")" = "Battery" ] \
        && [ -r "$battery/capacity" ]; then
        printf '%s%%' "$(cat "$battery/capacity")"
        exit 0
    fi
done
printf 'No battery')]=]

local powerProfilesSource = [=[printf '%s\n' '{"items":[{"label":"Power saver","value":"power-saver"},{"label":"Balanced","value":"balanced"},{"label":"Performance","value":"performance"}]}' ]=]

local function wpctlSource(target)
    return [=[wpctl status -n |
python3 -c 'import json,re,sys
target=sys.argv[1]
section=None
items=[]
for line in sys.stdin:
    if "Sinks:" in line:
        section="sinks"
        continue
    if "Sources:" in line:
        section="sources"
        continue
    if any(title in line for title in ("Sink endpoints:","Source endpoints:","Streams:","Filters:","Devices:","Clients:")):
        section=None
        continue
    if section==target:
        match=re.match(r"[\s│├└─]*\*?\s*(\d+)\.\s+(.*?)(?:\s+\[.*\])?\s*$",line)
        if match and match.group(2).strip():
            items.append({"label":match.group(2).strip(),"value":match.group(1),"glyph":"speaker"})
print(json.dumps({"items":items,"layout":{"maxHeight":420,"itemGap":4}}))' ]=]
        .. target
end

local bluetoothHandler = [=[if bluetoothctl info "$DMENU_VALUE" | python3 -c 'import sys; sys.exit(0 if any("Connected: yes" in line for line in sys.stdin) else 1)'; then
    bluetoothctl disconnect "$DMENU_VALUE"
else
    bluetoothctl connect "$DMENU_VALUE"
fi]=]

local wifiDmenu = dmenu(
    "available-networks", "Nearby Networks", "wifi",
    wifiSource,
    'nmcli device wifi connect "$DMENU_VALUE"'
)
wifiDmenu.loadingLabel = "Scanning nearby networks..."

local mediaPrevious = button(
    "previous", "", "player-skip-back",
    [=[playerctl previous && for i in {1..30}; do
    [ -n "$(playerctl metadata mpris:artUrl 2>/dev/null)" ] && break
    sleep 0.1
done]=]
)
mediaPrevious.afterClick = "refresh"
mediaPrevious.refreshDelay = 0
mediaPrevious.align = "center"
mediaPrevious.background = "primary"
mediaPrevious.color = "on_primary"
mediaPrevious.paddingH = 20
mediaPrevious.paddingV = 10

local mediaToggle = button(
    "toggle", "", [=[$([ "$(playerctl status 2>/dev/null)" = "Playing" ] && echo "player-pause" || echo "player-play")]=],
    "noctalia msg media toggle"
)
mediaToggle.afterClick = "refresh"
mediaToggle.refreshDelay = 1000
mediaToggle.align = "center"
mediaToggle.background = "primary"
mediaToggle.color = "on_primary"
mediaToggle.paddingH = 20
mediaToggle.paddingV = 10

local mediaNext = button(
    "next", "", "player-skip-forward",
    [=[playerctl next && for i in {1..30}; do
    [ -n "$(playerctl metadata mpris:artUrl 2>/dev/null)" ] && break
    sleep 0.1
done]=]
)
mediaNext.afterClick = "refresh"
mediaNext.refreshDelay = 0
mediaNext.align = "center"
mediaNext.background = "primary"
mediaNext.color = "on_primary"
mediaNext.paddingH = 20
mediaNext.paddingV = 10

local distroLogoSource = [=[$(ID=$(grep -oP '(?<=^ID=).*' /etc/os-release | tr -d '"'); LOGO=$(grep -oP '(?<=^LOGO=).*' /etc/os-release | tr -d '"'); find /usr/share/pixmaps /usr/share/icons -type f \( -name "${LOGO}.png" -o -name "${LOGO}.svg" -o -name "distributor-logo-${ID}.png" -o -name "distributor-logo-${ID}.svg" -o -name "distributor-logo.png" -o -name "distributor-logo.svg" -o -name "${ID}*.png" -o -name "${ID}*.svg" \) 2>/dev/null | head -n 1)]=]

return {
    {
        id = "apple-like",
        name = "Apple-like",
        menuName = "AppleMenu",
        showName = false,
        showSettingsButton = false,
        maxHeight = 620,
        itemGap = 4,
        padding = 10,
        background = "surface_container",
        items = {
            submenu("about-system", "About this system", "device-laptop", {
                {
                    id = "distro-logo",
                    type = "image",
                    label = "New item",
                    source = distroLogoSource,
                    color = "#00000000",
                    background = "#00000000",
                    height = 160,
                    fit = "contain",
                },
                {
                    id = "os-hostname",
                    type = "label",
                    label = '$(grep -oP \'(?<=^PRETTY_NAME=").*(?=")\' /etc/os-release) @ $(hostname)',
                    fontWeight = "semibold",
                    textAlign = "center",
                },
                {
                    id = "cpu-model",
                    type = "label",
                    label = '$(lscpu | awk -F: \'/Model name/ {gsub(/^[ \\t]+/, "", $2); print $2; exit}\')',
                    fontSize = 11,
                    textAlign = "center",
                },
                {
                    id = "memory",
                    type = "label",
                    label = '$(free -g | awk \'/^Mem:/ {print $2 " GB"}\') RAM',
                    fontSize = 11,
                    textAlign = "center",
                },
            }),
            separator("separator-system"),
            button(
                "noctalia-settings", "Noctalia Settings", "settings",
                "noctalia msg settings-open", "Ctrl+S"
            ),
            button(
                "application-manager", "Application Manager", "apps",
                "pamac-manager", "Ctrl+A"
            ),
            separator("separator-apps"),
            submenu("locations", "Locations", "folder", {
                button("home", "Home", "home", "xdg-open ~"),
                button("videos", "Videos", "video", "xdg-open ~/Videos"),
                button("pictures", "Pictures", "photo", "xdg-open ~/Pictures"),
                button("config", "Config", "terminal", "xdg-open ~/.config"),
            }),
            separator("separator-locations"),
            button("sleep", "Sleep...", "moon", "noctalia msg session suspend", "Alt+S"),
            button("restart", "Restart...", "refresh", "noctalia msg session reboot", "Alt+R"),
            button(
                "shutdown", "Shut Down...", "shutdown",
                "noctalia msg session shutdown", "Ctrl+Shift+S"
            ),
            separator("separator-power"),
            button(
                "lock-screen", "Lock Screen", "lock",
                "noctalia msg session lock", "Ctrl+Q"
            ),
            button(
                "log-out", "Log Out $(whoami)...", "user", "",
                "Ctrl+Shift+Q"
            ),
        },
    },
    {
        id = "window",
        name = "Window",
        showName = false,
        showSettingsButton = false,
        maxHeight = 620,
        itemGap = 4,
        padding = 10,
        background = "surface_container",
        items = {
            label("window-actions", "Window"),
            button("close", "Close Window", "x", "niri msg action close-window"),
            row("window-state", {
                button("fullscreen", "Fullscreen", "maximize", "niri msg action fullscreen-window"),
                button("maximize", "Maximize", "arrows-maximize", "niri msg action maximize-column"),
                button("floating", "Toggle Floating", "layout", "niri msg action toggle-window-floating"),
            }),
            button("center", "Center Window", "focus-centered", "niri msg action center-window"),
            button("previous", "Previous Window", "arrow-left", "niri msg action focus-window-previous"),
            row("workspace", {
                button(
                    "workspace-up", "Move to Workspace Up", "arrow-up",
                    "niri msg action move-column-to-workspace-up"
                ),
                button(
                    "workspace-down", "Move to Workspace Down", "arrow-down",
                    "niri msg action move-column-to-workspace-down"
                ),
            }),
            button("switcher", "Window Switcher", "window", "noctalia msg window-switcher"),
        },
    },
    {
        id = "media",
        name = "Media",
        showName = false,
        showSettingsButton = false,
        maxHeight = 620,
        itemGap = 4,
        padding = 10,
        background = "surface_container",
        items = {
            {
                id = "album-art",
                type = "image",
                label = "New item",
                glyph = "",
                color = "",
                background = "#00000000",
                source = "$(playerctl metadata mpris:artUrl)",
                height = 305,
                fit = "contain",
            },
            {
                id = "playback",
                type = "label",
                label = '$(playerctl metadata --format "{{ artist }} - {{ title }}")',
                glyph = "disc",
                color = "",
                background = "surface_container_highest",
                paddingV = 10,
            },
            {
                id = "controls",
                type = "row",
                label = "",
                paddingV = 0,
                gap = 4,
                children = {
                    mediaPrevious,
                    mediaToggle,
                    mediaNext,
                },
            },
            {
                id = "volume",
                type = "slider",
                label = "Volume",
                glyph = "volume",
                color = "",
                background = "",
                command = "noctalia msg volume-set {value}",
                initialValue = [=[$(wpctl get-volume @DEFAULT_AUDIO_SINK@ | awk '{print int($2 * 100)}')]=],
                min = 0,
                max = 100,
                step = 5,
                precision = 0,
                paddingH = 0,
            },
        },
    },
    {
        id = "wifi",
        name = "Wi-Fi",
        items = {
            label("wifi-status", "Wi-Fi"),
            row("wifi-power", {
                button("toggle", "Toggle Wi-Fi", "wifi", "noctalia msg wifi-toggle"),
                button(
                    "network-toggle", "Toggle Active Network", "network",
                    "noctalia msg network-toggle"
                ),
            }),
            wifiDmenu,
        },
    },
    {
        id = "bluetooth",
        name = "Bluetooth",
        items = {
            label("bluetooth-status", "Bluetooth"),
            button(
                "toggle", "Toggle Bluetooth", "bluetooth",
                "noctalia msg bluetooth-toggle"
            ),
            dmenu(
                "paired-devices", "Paired Devices", "devices",
                bluetoothSource,
                bluetoothHandler
            ),
        },
    },
    {
        id = "sound",
        name = "Sound",
        items = {
            label("output-label", "Output"),
            row("output-controls", {
                button("output-down", "Quieter", "volume-2", "noctalia msg volume-down 5"),
                button("output-mute", "Mute", "volume-off", "noctalia msg volume-mute"),
                button("output-up", "Louder", "volume", "noctalia msg volume-up 5"),
            }),
            dmenu(
                "output-device", "Choose Output Device", "speaker",
                wpctlSource("sinks"),
                "wpctl set-default \"$DMENU_VALUE\""
            ),
            label("input-label", "Input"),
            row("input-controls", {
                button("input-down", "Quieter", "microphone-2", "noctalia msg mic-volume-down 5"),
                button("input-mute", "Mute", "microphone-off", "noctalia msg mic-mute"),
                button("input-up", "Louder", "microphone", "noctalia msg mic-volume-up 5"),
            }),
            dmenu(
                "input-device", "Choose Input Device", "microphone",
                wpctlSource("sources"),
                "wpctl set-default \"$DMENU_VALUE\""
            ),
        },
    },
    {
        id = "battery",
        name = "Battery",
        items = {
            label("battery-percentage", "Battery: " .. batteryStatus),
            dmenu(
                "power-profile", "Power profile", "",
                powerProfilesSource, 'noctalia msg power-set "$DMENU_VALUE"'
            ),
        },
    },
}
