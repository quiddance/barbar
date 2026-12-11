# Plugin SDK

## Installing from GitHub

Use **Settings → Plugins** to install a public GitHub repository, or use the CLI:

```sh
barbar plugin install owner/repository
barbar plugin list
barbar plugin check
barbar plugin update owner/repository
barbar plugin auto-check false
barbar plugin auto-check true
```

Installation also accepts `https://github.com/owner/repository` (with optional `.git`). `-c path/to/barbar.toml` selects an existing configuration. Install adds a `[[plugins]]` entry with `name = "owner/repository"`, `source = "github:owner/repository"`, and a 60-second tick interval. Adjust its interval and settings normally; updates preserve that configuration. Installation saves a backup of the previous TOML and normalizes its formatting, like Settings does. Reload an already-open Settings draft before editing the new entry.

Repositories must contain `init.lua` and this root-level `barbar-plugin.toml`:

```toml
name = "Weather"
version = "1.0.0"
description = "Current weather in your bar."
```

Versions are three nonnegative integers, `major.minor.patch`, without leading zeros, prerelease suffixes, or build metadata. Publish a larger version on the repository's **default branch** to offer an update; releases and tags are not used. Helpers and assets can live alongside `init.lua`. Packages may contain at most 1,024 regular files totaling 10 MiB, each at most 1 MiB, with paths up to 16 components. Symlinks and submodules are rejected. All Lua files must compile. Install only repositories you trust: plugins can run commands as your user, and installation activates the plugin when the bar is running.

Automatic checks are enabled by default and run every six hours while Barbar runs, including a startup check when due. Disable them using the checkbox or `auto-check false`; **Check for Updates** remains available. Checks only fetch the manifest using GitHub's [repository contents API](https://docs.github.com/en/rest/repos/contents). Offline/API failures are shown per plugin in Settings and do not erase previously discovered updates. There are no update notifications and no automatic installations.

When updates are available, a small accent-colored arrow appears on the right of the bar. Clicking it opens Plugins in Settings, where each plugin has its own **Update** button. The indicator disappears after the available updates are installed; its state refreshes within five seconds. The Plugins page refreshes cached status every 15 seconds. Turning off checks leaves known updates visible.

Managed files and preferences live in `.barbar-plugins/` beside the configuration. Downloads are staged and validated before an atomic registry switch to a commit-specific directory; previous versions remain on disk. A failed download or validation leaves the installed version untouched. Reload initialization failures preserve the running bar and return a message in Settings/CLI; the selected version remains on disk, as with other saved settings. Git and curl are required; authentication for private repositories is not supported.

The native Settings bridge accepts `plugin_status`, `plugin_check`, `plugin_install` / `plugin_update` with a `repository` string, and `plugin_auto_check` with an `enabled` boolean. Responses contain `automatic_checks` and `plugins`, keyed by normalized `owner/repository`. Each entry includes `name`, `version`, `description`, installed `commit`, optional `available` manifest, `checked_at` Unix seconds, and optional `error`. Operations run off the AppKit thread. `barbar query` includes the cached `plugin_updates` count.

## Local plugins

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

`builtin:spotify` shows Spotify’s artist and track in the center, opens Spotify when you click the track, and dims while paused. Previous, play/pause, and next buttons stay grouped with it; long titles shrink to leave the controls usable beside a notch. When stopped or track data is unavailable, it stays visible as a Spotify button. Track updates use Spotify playback notifications without polling. Clicking a playback control sends Spotify’s own AppleScript command; macOS may ask you to allow Barbar to control Spotify. You can manage that permission under **System Settings → Privacy & Security → Automation**. A failed command leaves a visible status message; right-click it for permission guidance, then retry the control. On startup it uses the native media sensor when available; otherwise the next Spotify playback change populates the track. Other players never supply its track. Set `settings.item` to change its widget ID or `settings.position` to choose another region. Its name in Settings is **Spotify**.

The battery icon has five fill segments (six levels from empty to full), rounded to the nearest 20%. The exact percentage stays beside it, with a lightning mark while charging. It stays hidden on devices without a battery.

Time, date, clock, and input-source icons start hidden. Enable **Show icon** in the widget’s **Settings → Widgets → Configure → Appearance** inspector, or set the plugin’s `settings.show_icon=true`. Wi-Fi and Bluetooth show only their icons by default; `settings.show_label=true` restores their text. Their hover panels retain network/device information and power controls. `symbol:bluetooth` uses macOS’s native Bluetooth template and supports icon colors without an installed font.

On a notched display, centered widgets use a free area beside the notch, considering left/right widgets and explicit notch positions. When necessary they follow the bar’s overflow policy. Bars below the notch and displays without one retain normal centering.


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

Set `clickable=true` on items with a Lua click action. Passive items get static-text accessibility roles and no hand cursor or native press action. Set `hoverable=true` for a hover highlight without a click action, as Wi-Fi discovery rows do. Native sliders, aliases, and popup/menu owners infer interactivity automatically. Hover events still reach passive popup rows so moving through a panel keeps it open. An optional `detail` string appears dimmed at the right edge; `icon_style.width` reserves an icon column even when the icon is empty.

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


## Official utilities

Add them through **Settings → Widgets → Add Widget…**; no config-file edits are needed. Existing editable Lua copies are preserved by Barbar, so users with older local copies can move those copies aside to use the updated embedded source.

- **Date / Time / Clock:** opens a native month calendar and the next week’s agenda. Calendar access is requested only after clicking **Allow Calendar Access**. Event links open only when clicked. **Open Calendar** uses the configured calendar application; a per-plugin `calendar_app` keeps the direct-launch behavior.
- **Volume:** opens a volume slider with a live percentage, selectable output/input device rows, and hardware microphone mute. The current device is checked; the panel refreshes when volume or devices change. Unsupported controls are disabled with an explanation or tooltip. Selecting input never starts recording.
- **Network Traffic** (`builtin:network`): reads active-interface byte counters once per second; the panel shows recent combined traffic. Interface changes/counter resets restart the rate calculation.
- **Keep Awake** (`builtin:awake`): uses an IOKit idle-sleep assertion for 30 minutes, one hour, or until turned off. Display sleep and lid-close behavior are unaffected. Removing the plugin or quitting releases the assertion.
- **Timer** (`builtin:timer`): 5/10/15-minute countdowns and 25-minute focus / 5-minute break presets; pause, resume, cancel, and progress. Running deadlines and paused remaining time survive restart. Completion beeps and shows Done in the bar.
- **Weather** (`builtin:weather`): `settings.city=""` uses current location when authorized; the popup offers **Use Current Location** otherwise. A nonempty city overrides detection. `settings.fahrenheit=true` changes units. Requests send the city or coordinates rounded to two decimal places to Open-Meteo; forecast refresh is every 15 minutes, failed requests back off for one minute. Cached data is marked when stale after a failure. No location permission is requested automatically.
- **World Clocks** (`builtin:world_clocks`): add/remove named zones through Settings. `settings.show_time=true` shows the first clock beside the icon. Advanced configuration stores zones as comma-separated `Name=Area/City` entries. Times use the system time-zone database and update while the panel is open.

`bar.show_utility(kind, options)` opens the corresponding native panel. `bar.utility_status(kind, options)` asynchronously returns an item patch for the utility’s current status. Pass `options.item` to distinguish independent instances.

### Collapsed widgets and overflow

`[widgets.NAME] collapsed=true` keeps a widget in the More widgets popup; `drawing=false` hides it completely. Hover over More widgets to open its themed panel, with a 250ms grace period for moving into it. Click and keyboard activation remain available. Widgets that do not fit automatically enter overflow after the configured shrink/hide policy is applied. Overflow is computed independently on each display and retains grouped controls. Groups collapse as a unit, including when a child carries an older collapsed override. The panel scrolls when necessary; ordinary scroll gestures move the panel and Option-scroll passes through to the widget.


### CPU temperature and fans

`builtin:temperature` shows the mean of available CPU core/die temperatures. Click it for current fan RPM, supported ranges, and Automatic / Manual controls. `settings.fahrenheit=true` changes display units. Read-only monitoring needs no administrator access. Fanless or unsupported Macs show availability information instead of fabricated readings.

Automatic is the default: Barbar does not write any fan settings on startup. To set a manual speed, choose Manual, adjust a fan's slider, and click Set RPM. macOS requests administrator approval for a temporary helper session. No permanent privileged service, signing certificate, or notarization setup is required. Manual targets are deliberately not saved to configuration or restored at login. Other apps' manual overrides must be released in those apps first.

The helper accepts only fan indices and RPM within the SMC-reported minimum and maximum. It verifies writes, restores the fans it owns after socket disconnect or a six-second heartbeat timeout, and requests automatic cooling when a CPU sensor reaches 90°C, all CPU readings disappear, or macOS reports serious thermal pressure. Choosing Automatic, removing the plugin, sleeping, or quitting also releases control. A killed/crashed privileged helper or hardware failure can prevent restoration; if that happens, restart the Mac. Use only one fan-control app at a time.

Manual control currently supports direct per-fan mode keys (`F…Md` / `F…md`), including the M5 lowercase variant. Macs that require diagnostic unlocks or legacy forced-fan bitmasks remain monitor-only; Barbar does not disable Apple's thermal-management daemon. SMC is an undocumented interface, so capability is probed rather than inferred from the model name. Sensor/protocol references: [Stats sensor definitions](https://github.com/exelban/stats/blob/master/Modules/Sensors/values.swift), [SMC fan-control research](https://github.com/agoodkind/macos-smc-fan/blob/main/docs/research.md), and [AppleSMC wire protocol](https://github.com/hholtmann/smcFanControl/blob/master/smc-command/smc.h). The implementation uses the wire-format facts; no external fan-control code is bundled.

### Built-in window manager

`builtin:wm` is the optional **Window Manager Workspaces** strip. It is hidden when WM is off. `bar.wm(command)` asynchronously returns the WM snapshot or an error; `bar.on("wm.changed", callback)` receives updated workspace/focus state. This API does not enable WM. See [window manager commands](window-manager.md).

Spotify uses automatic title width (`width = 0`): short titles take only the space they need, while titles longer than 28 characters scroll back and forth in the capped area, pausing at each end. An ellipsis marks each clipped edge, including both edges during the middle of the scroll. A changed title starts at the beginning; unrelated widget updates do not restart it. Reduce Motion uses static tail truncation. Set `widgets."spotify.track".label_style.max_chars` to change the limit. The shared `label_style.scroll` renderer keeps the full text even when `max_chars` limits its measured width.
