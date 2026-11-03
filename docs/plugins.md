# Plugin SDK

Plugins live under `$XDG_CONFIG_HOME/barbar/plugins/` (default `~/.config/barbar/plugins/`). Register one in `barbar.toml`:

```toml
[[plugins]]
name = "weather"
source = "weather/init.lua"
interval_ms = 60000
[plugins.settings]
city = "Tbilisi"
```

`source` first resolves relative to the config file, then under `plugins/`. A builtin entry prefers its local editable copy: `builtin:wifi` loads `plugins/wifi.lua` if present. Local copies are never overwritten. To return to the embedded version, move the local copy outside the watched directory or delete it yourself.

Use `require("barbar")` or the global `bar`. Helpers resolve from the plugin's directory, then the shared plugins directory. `require("helpers.format")` looks for `helpers/format.lua` or `helpers/format/init.lua`; a helper returns its public Lua value. Each VM caches its own modules and rejects import cycles. C modules are unavailable.

```lua
local bar = require("barbar")
local name = bar.name
bar.add({name=name, position="right", icon="symbol:cloud.sun", color="@accent", clickable=true})
local busy = false

local function refresh()
    if busy then return end
    busy = true
    bar.async(function()
        local ok, text = pcall(bar.exec, {"/usr/bin/printf", "Sunny"}, 2000)
        busy = false
        bar.set(name, {label=ok and text or "Unavailable"})
    end)
end

bar.on("init", refresh)
bar.on("tick", refresh)
bar.on("mouse.clicked", function(event)
    if event.item == name and event.button == 0 then refresh() end
end)
bar.on("mouse.entered", function(event)
    if event.item == name then bar.set(name, {highlight=true}) end
end)
bar.on("mouse.exited", function(event)
    if event.item == name then bar.set(name, {highlight=false}) end
end)
```

Set `clickable=true` on items with a Lua click action. Passive items get static-text accessibility roles and no hover highlight, hand cursor, or native press action. Native sliders, aliases, and popup/menu owners infer interactivity automatically. Pending/disabled radio controls and read-only discovery rows remain passive. Hover events still reach passive popup rows so moving through a panel keeps it open.

Click and hover callbacks receive only their event's data. Filter `event.item`; subscriptions receive events for all items. `mouse.clicked` includes `button` (0 left, 1 right, 2 middle), numeric `modifiers`, `modifier_names` (`shift`, `ctrl`, `alt`, `cmd`), and the one-based `display`. Hover events include `item` and `display`. `mouse.dragged` includes item, x/y in local bar points, button, and display. `mouse.scrolled` includes item, delta, and display.

Popups use normal items with `position="popup"`. Assign their names to the owner's `popup_items`, then set `popup_open=true` and `popup_display=event.display` to open on the triggering screen. The native renderer anchors the child panel to its owner. Right-click also toggles the panel on the clicked display. Set `popup_open=false` on exit for a hover-only panel. Use an atomic `bar.batch` when replacing rows. Nested native context menus use `popup`; selection emits `popup.selected` with zero-based index/path.

Native sampling:

| API | Result |
| --- | --- |
| `bar.sensor("cpu")`, `cpu.changed` | `available`, percent 0..100, `cores`, `per_core` percentages. First sample establishes a baseline. |
| `bar.sensor("memory")`, `memory.changed` | `available`, `total`, `used`, `available_bytes`, `wired`, `compressed` in bytes, percentage. Free/inactive/speculative pages are reclaimable. |
| `bar.sensor("input_source")`, `input_source.changed` | `id`, localized `name`, language code. Notification-based, without capturing input. |
| `bar.sensor("wifi")`, `wifi.changed` | `available`, `powered`, optional `ssid`, interface. Changes use CoreWLAN notifications. |
| `bar.sample("disc", "/")` | Async filesystem capacity: available, total/used/available_bytes, percent; failure includes error. |
| `bar.sample("wifi", "status")` | Read available/powered/can_toggle and optional ssid without scanning. |
| `bar.sample("wifi")` | Async network scan: available/powered/can_toggle, optional ssid, `networks` containing ssid, RSSI dBm, secure, connected. |
| `bar.sample("bluetooth", "status")` | Available/powered/can_toggle and authorized paired devices with name, id, paired, connected. Missing discovery permission does not hide the adapter's power state. |
| `bar.sample("bluetooth", "scan")` | Adds nearby named BLE advertisements after a bounded three-second discovery. It never pairs or connects. |
| `bar.set_radio_power("wifi" or "bluetooth", enabled)` | Async adapter power control. Requires a boolean; returns confirmed available/powered/can_toggle, or throws on failure/timeout. |
| `bar.sleep(milliseconds)` | Async delay, 0..60000ms, without a subprocess. Callback/job deadlines still apply. |

Use `bar.async` for slow requests so click/exit handlers can run while work is pending. Handle errors with `pcall`. Check hover state before opening a panel after an async result. Background jobs are aborted when the plugin is replaced or unloaded. Wi-Fi/filesystem calls run behind a four-request limit with a 12-second timeout; an underlying OS call retains its slot until it finishes. Bluetooth runs in short-lived helper processes with separate limits of two reads and one control, a nine-second deadline, and process-group cleanup on cancellation. A Bluetooth framework stall cannot occupy the other sensors' worker slots.

`bar.open_settings("wifi")` and `bar.open_settings("bluetooth")` open the matching macOS settings page. `bar.open_app("com.apple.iCal")` opens or focuses an app. `bar.calendar_app` is the shared config selection; time/date plugins let `settings.calendar_app` override it. `bar.permissions()` reports boolean grants plus numeric `bluetooth_status`/`location_status` enums, without prompting. Permission requests are explicit CLI actions and require a native UI session when sent to the daemon.

The official radio panels put an on/off action above discovery results and a settings action below them. Missing access exposes an **Allow Bluetooth access** or **Allow Location access** action. `bar.request_permission(kind)` supports those two permissions and should only be called from a user action; macOS asks the user to approve. The panels stay open while crossing the gap and moving between panel rows, with a 250ms dismissal grace period. Power requests run in background jobs; duplicate clicks are ignored, stale discovery results cannot undo a confirmed power state, and failed requests remain visible. Handle `popup.closed` to prevent late async results reopening a dismissed panel.

Wi-Fi power uses public CoreWLAN APIs. Bluetooth power uses dynamically resolved `IOBluetoothPreferenceGetControllerPowerState`/`IOBluetoothPreferenceSetControllerPowerState`, also used by [blueutil](https://github.com/toy/blueutil/blob/main/blueutil.m). These are private APIs; `can_toggle=false` disables the action if authorization or required functions are unavailable. Bluetooth authorization is checked before initializing the legacy framework; unknown power state is omitted from denied responses. Each helper initializes legacy APIs on its main thread without AppKit, avoiding a coordinator initialization hang observed in the GUI process. Power changes are serialized per adapter and checked against its reported state. `bar.sample` rejects power commands; mutations use the explicit control API.

Icons and images fit within their square `image_size` slot with their original aspect ratio. Slots shrink uniformly if the row has less space. SF Symbols keep their native outline, without the image corner clipping applied to raster/app icons. Alias captures also preserve their proportions inside the item bounds.

`bar.theme.palette` contains resolved colors. Use `@role` in color properties so a theme controls all widgets, hover panels, graphs, and selected states. Theme `[item]` values apply automatically to `bar.add`. Reading `bar.theme` during initialization is safe: changing a theme reloads plugins with the new palette.

With `auto_reload=true`, config, plugins, modules, and theme changes trigger a staged reload after a 150ms debounce. Successful reloads replace the Lua VMs and their timers, jobs, and child processes while preserving the daemon and native sensor cache. Syntax or initialization errors keep the previous plugins and item model active. Local Lua state restarts; commands, events, and other external effects during initialization cannot be rolled back.

The [README API table](../README.md#lua-plugins) lists the other item, graph, animation, event, command, and streaming methods. Plugin commands run as your user; Lua VM limits do not provide OS-level isolation.
