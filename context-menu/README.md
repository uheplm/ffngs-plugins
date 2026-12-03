# Context Menu

Create reusable dropdown menus and open one by passing its ID as a panel
context. The menu panel is separate from the settings/editor panel.

## Open a menu

Create a menu in the editor and give it an ID containing letters, numbers,
hyphens, or underscores. Open it from a Niri binding, script, or terminal:

```sh
noctalia msg panel-open ffngs/context-menu:menu files
```

The final argument (`files` above) is the menu ID. Other plugins or shell
commands can use the same command to open the panel with a different context.
Open the editor with:

```sh
noctalia msg panel-toggle ffngs/context-menu:settings
```

## Configure menus

The editor lets you create menus, arrange labels, separators, and buttons,
create submenus, group several buttons into one horizontal row, or add a
dynamic dmenu list.
Each item can have a glyph, text color, and background color; buttons can also
have an optional keyboard shortcut. JSON editing is hidden until explicitly
opened to keep the settings view lightweight. The menu panel width is controlled
by its `[[panel]].width` value in `plugin.toml`; content width accounts for the
configured horizontal padding. Maximum height, spacing, padding, and background
are configurable, including gap and padding independently for each button row.
Each row defaults to a 4 px gap and 0 px padding. Buttons in a row can also
align their contents left, center, or right. Every item has independently
configurable horizontal and vertical padding. Text items can override font size
(8–48 px), weight (normal, medium, semibold, or bold), and alignment (left,
center, or right); unset values keep the default styling. The JSON editor in
the settings panel supports import and export. Definitions are stored in the
plugin data directory as `menus.json`.

The editor includes seven starter presets: Apple-like, Window, Media, Wi-Fi,
Bluetooth, Sound, and Battery. Adding a preset creates a regular editable menu
with unique IDs. Preset actions use Noctalia's settings, session, network, and media
commands, Niri window actions, NetworkManager, BlueZ, playerctl, and WirePlumber
as applicable. Use **Copy invocation** in the selected menu's settings to copy
its `noctalia msg panel-open` command. Menu settings also let you hide the
menu-name footer and settings button independently; both remain visible by
default for existing menus.
The Apple-like preset shows a distribution logo, OS and host name, processor,
and memory dynamically, and includes common settings, locations, and session
actions. The Media preset includes dynamic album art and track metadata,
transport controls, and a volume slider.
The Wi-Fi preset scans for nearby networks and highlights the connected network
with the primary theme color.
The Battery preset shows the first system battery's percentage and offers
power-saver, balanced, and performance profiles through
`noctalia msg power-set <profile>`.

Button commands run as Bash commands under your user account. Labels, glyph
names, and slider initial values may include Bash command substitutions using
`$(...)`, such as `Now: $(date +%H:%M)`. Other Bash expansions (for example
`$HOME`) are not evaluated. Plain text is quoted. Treat menu definitions as
executable local configuration and do not import files you do not trust.

Shortcuts apply while the menu panel is open. Supported forms include
`Ctrl+S`, `Alt+S`, `Ctrl+Shift+S`, and `Alt+Shift+S`; unshifted shortcuts also
support digits. They are shown with macOS-style glyphs, for example `⌃⇧S`.
Super/Command is reserved by the compositor and is not captured by the panel.

## Requirements

The plugin declares `bash`, `bluetoothctl`, `nmcli`, `niri`, `noctalia`,
`playerctl`, `python3`, and `wpctl` as command dependencies. Preset
source commands use Python to encode dynamic choices as JSON; each preset also uses
the corresponding system command listed above.

## Item types

- **Label** — non-interactive text, optionally with a glyph and color.
- **Button** — runs a configured Bash command when clicked or when its
  shortcut is pressed. Choose whether it closes the panel (the default) or
  updates the panel's dynamic labels and images after the command completes.
  Refreshing buttons can wait up to 10 seconds before updating, which is useful
  for actions whose player or system metadata takes time to settle.
- **Submenu** — opens a nested list of items.
- **Button row** — groups multiple buttons horizontally.
- **Dmenu list** — runs a Bash source command each time it is opened, then shows
  the JSON choices in this plugin's panel without invoking Noctalia's launcher.
  Choose a keyboard-navigable submenu (the default) or display choices inline
  under the list item. Configure the loading placeholder and choose whether
  selecting a choice closes the panel or waits for its handler to finish before
  updating the panel.
- **Image** — displays an image from a local path or URL. Its source supports
  Bash command substitution, for example
  `$(playerctl metadata mpris:artUrl)` for the current player's album art.
- **Slider** — runs a configured Bash command when released, replacing
  `{value}` with the selected number. Configure its minimum, maximum, and
  step size, initial value (a number or Bash expansion), and decimal places
  (0-6); for example, use range `0`-`1`, step `0.1`, and one decimal place
  for normalized volume.
- **Toggle** — shows a switch with an initial state from a literal value or
  Bash command substitution. Separate Bash commands run when it is enabled or
  disabled; dynamic initial states are re-read after each command completes.
- **Separator** — adds a non-interactive horizontal divider between items.

The source command must print a JSON object with an `items` array. Each choice
needs a `label`; `value`, `glyph`, `color`, and `background` are optional:

```json
{
  "items": [
    { "label": "Downloads", "value": "/home/me/Downloads", "glyph": "folder" }
  ],
  "layout": {
    "maxHeight": 480,
    "itemGap": 4,
    "padding": 10,
    "background": "surface_container",
    "itemBackground": "surface_container_low"
  }
}
```

The entire `layout` object is optional. Supported layout fields are `maxHeight`
(350–1000 px), `itemGap` (0–48 px), `padding` (0–64 px), `background`, and
`itemBackground`. Layout values override the menu settings while the dynamic
list is open. If a choice omits `value`, its label is used. The dmenu item's Bash
handler receives the selected strings in
`DMENU_LABEL` and `DMENU_VALUE`, for example `xdg-open "$DMENU_VALUE"`.

Dynamic source and handler commands run as your user. The source must complete
within 10 seconds and the handler within 30 seconds; command failures and
invalid JSON are reported as notifications.

Buttons in a row stretch equally by default. In the row editor, each button can
have a flex weight from `0` to `100` to control how the available row width is
shared; omitted weights default to `1`. The weight is stored as the button's
`flex` field in menu JSON.
