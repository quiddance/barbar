# Barbar

A native macOS status bar with a Rust core, TOML config, and Lua 5.4 plugins. Configure workspace indicators, app icons, graphs, sliders, and popup controls, then update them from Lua or the CLI. AeroSpace support comes from a bundled plugin; the core runs without it.

Barbar is still an early implementation. It has its own config and CLI. The [feature checklist](docs/parity.md) records coverage and remaining hardware checks. A [reproducible baseline](docs/benchmarks.md) measures it against SketchyBar; it does not yet establish a performance advantage.

## Screenshots

The [advanced example](examples/advanced.toml) with grouped items, a clock, network status, and battery level:

![Barbar's native bar with grouped Barbar and Status buttons, a clock, an online indicator, and battery level](docs/screenshots/bar.jpg)

The same demo with its slider and live graph moved into the center of the bar through item updates:

![Barbar with a native slider and a blue activity graph in the center of the bar](docs/screenshots/controls.jpg)

Run the demo with `cargo run --release --locked -- -c examples/advanced.toml run`. Click Barbar to animate it, click Status to open its controls, or right-click Barbar for the appearance menu. To reproduce the second layout while the demo is running:

```sh
barbar set popup.level '{"position":"center","width":140}'
barbar set popup.graph '{"position":"center","width":200,"label":"Activity"}'
```

## Run

You need macOS 13 or later, Rust, and Xcode Command Line Tools. Local testing has used Apple Silicon. CI is configured for Apple Silicon and Intel, but physical Intel and multi-monitor checks are still needed.

```sh
cargo run --release --locked -- run
```

To install the CLI and start with the official plugins:

```sh
cargo install --path . --locked
barbar run
```

On first run, Barbar creates `$XDG_CONFIG_HOME/barbar/barbar.toml`, or `~/.config/barbar/barbar.toml` when XDG_CONFIG_HOME is unset or relative. It also exports editable official Lua files to `plugins/` and bundled themes to `themes/` in that directory. Existing files are preserved. The starter enables AeroSpace, CPU, memory, disc, Wi-Fi, Bluetooth, input source, battery, date, and time; remove plugin entries you do not need.

`barbar init` prints the starter TOML without changing files. Pass `-c path/to/barbar.toml` to select an existing config explicitly. Local sources resolve relative to that file, then under its `plugins/` directory. `builtin:cpu`, for example, uses `plugins/cpu.lua` if present and otherwise the embedded official version.

`make app` builds an ad-hoc signed `target/Barbar.app`. Open it with `open target/Barbar.app`; it reads the same config and runs without a Dock icon. `barbar quit` stops either the CLI or app instance.

Barbar does not hide the system menu bar or reserve space for itself. Hide the menu bar in macOS settings if you want Barbar in its place. With AeroSpace, set an outer top gap that covers the bar's height and offset: 36 points with the defaults.

### Start at login

After installing the binary somewhere permanent, use:

```sh
barbar service install
barbar service status
barbar service uninstall
```

Installing the service starts Barbar through launchd and records the current executable path, any explicit `-c` path, and `XDG_CONFIG_HOME` if set. Uninstall before moving the binary or replacing the service. Logs go to `~/Library/Logs/Barbar/barbar.log`.

The repository also has a [Homebrew formula](Formula/barbar.rb) and CI workflows that build app archives for both architectures. Tagged releases create a draft with checksums. Developer ID signing and notarization require release credentials; builds use ad-hoc signatures when those credentials are absent.

## Configuration

Start with [examples/barbar.toml](examples/barbar.toml). The [advanced example](examples/advanced.toml) adds styles, nested menus, a popup panel, and animation callbacks. Omitted fields use defaults. Barbar rejects unknown fields and invalid values.

```toml
auto_reload = true
theme = "default"
calendar_app = "com.apple.iCal"

[bar]
height = 32
position = "top"        # top | bottom
displays = "all"        # all | main
animation_ms = 120      # content crossfade; 0 disables it
overflow = "shrink"     # shrink | hide

[[items]]
name = "hello"
position = "left"      # left | center | right | notch_left | notch_right | popup
icon = "symbol:star"   # text, SF Symbol, or app:com.apple.Safari
label = "Hello"

[[plugins]]
name = "custom"
source = "plugins/custom.lua"
interval_ms = 1000     # 0 = events only; positive intervals must be at least 100ms
[plugins.settings]
greeting = "Hello"
```

Bar geometry uses points. Other bar fields are `margin`, `offset`, `padding`, `gap`, `corner_radius`, `foreground`, `font`, `font_size`, `hidden`, `blur`, `shadow`, `border_color`, `border_width`, and `show_in_fullscreen`. A table such as `[bar.display_overrides.2]` overrides bar fields for the second display.

Barbar hides in fullscreen by default and returns when you leave it. The bar and its popup panels sit below the macOS menu bar, so an auto-hidden menu bar can slide over them when revealed. Set `show_in_fullscreen = true` to opt into fullscreen display.

Items have these options:

| Fields | Use |
| --- | --- |
| `kind` | `item`, `graph`, `slider`, `bracket`, `space`, or `alias` |
| `color`, `background`, `highlight`, `drawing`, `opacity` | Appearance and visibility |
| `width`, `display`, `padding_left`, `padding_right`, `y_offset` | Size and placement; width 0 is automatic, display 0 means all displays |
| `corner_radius`, `border_color`, `border_width` | Item background styling |
| `icon_style`, `label_style` | Separate text styles: `color`, `font`, `size`, `y_offset`, `padding`, `max_chars`, `scroll`, `align`, `width` |
| `image`, `image_size` | A local image path or `media.artwork`; use an absolute path for local images. Images and SF Symbols preserve their proportions inside an `image_size` square, bounded by available item space. |
| `clickable` | Set `true` for Lua click actions. Passive items have no hover highlight or hand cursor. Native sliders, aliases, and popup/menu owners are interactive automatically. |
| `value`, `samples`, `graph` | Values in 0..1; graph style has `history` (2..4096, default 256), `color`, `fill_color`, `line_width` |
| `members` | Bracket members, named directly or selected with `/regex/` |
| `popup` | Right-click menu entries: strings or tables with `label`, `enabled`, `checked`, and nested `children` |
| `popup_items`, `popup_open`, `popup_width`, `popup_display` | A panel containing named items, including graphs and sliders; give those items `position = "popup"`. Select a display from the triggering event. |
| `space` | Native Mission Control Space ID for a `space` item |
| `alias` | Capture selector for an `alias` item: `owner` with an optional `title`, or `window_id` |

Display numbers are one-based indexes into `NSScreen.screens`, rather than persistent hardware IDs. Layout keeps items clear of the notch. `overflow = "shrink"` compresses automatic widths; `hide` leaves widths alone. Both omit items that still cannot fit. Text truncates unless scrolling is enabled. Crossfades, interpolation, and scrolling honor Reduce Motion.

`barbar check` parses TOML and compiles Lua without executing plugins. `barbar reload` also runs the new plugins' top-level code and `init` handlers against staged item state before replacing the running config. A validation or initialization failure keeps the old config and plugins running. Commands and events a plugin sends during initialization can still have external effects; reload cannot undo them.

With `auto_reload = true`, Barbar watches config, plugin files, imported Lua modules, and themes, including atomic saves and symlinked dotfiles. It debounces changes and uses the same staged reload checks. Plugins get fresh VMs without restarting the daemon; failed replacements leave the previous setup running. Live CLI changes do not write back to TOML, so a reload replaces them. Watch limits are 4,096 paths and 16 directory levels; source assets are limited to 1 MiB each.

### Themes

The main config selects `theme = "default"`, `"light"`, or a name matching `themes/<name>.toml`. A custom theme inherits the default theme and can override just the palette:

```toml
# ~/.config/barbar/themes/mine.toml
[palette]
background = "#101520ee"
foreground = "#e5eaf5"
accent = "#86b8ff"

[bar]
border_width = 1

[item.graph]
line_width = 2
```

Select `theme = "mine"` in `barbar.toml`. Palette roles include `background`, `foreground`, `accent`, `muted`, `border`, `success`, `warning`, `error`, `hover`, `selection`, `graph_fill`, and `transparent`. Add your own roles as needed. Use `@accent` in any color property, or `@accent/30` for 30% opacity. Palette references, cycles, unknown roles, and colors are validated. Text labels beginning with `@` remain text.

Themes own shared bar and item styles, including graphs, hover colors, selected-item colors, and popup appearance. Static items and Lua-created items inherit them; explicit item styles take precedence. Plugins can use tokens directly (`bar.set(name, {color="@warning"})`) and inspect `bar.theme.palette`. See [themes/default.toml](themes/default.toml) for the complete starter palette.

## Control a running bar

Run these from another terminal:

```sh
barbar query
barbar set time '{"color":"@accent"}'
barbar configure '{"blur":true}'
barbar animate brand '{"opacity":0.5}' --duration 250 --easing ease_out
barbar emit my.event '{"message":"hello"}'
barbar reload
barbar quit
```

The CLI also has `add`, `remove`, `push`, `move` (one-based index), `sort` (name every item exactly once), `batch`, and `sensor`. `set`, `remove`, and `animate` accept `/regex/` item selectors. A batch accepts a JSON array of `add`, `set`, `remove`, `push`, `move`, `sort`, or `configure` operations and applies all of them or none.

```sh
barbar batch '[{"command":"set","item":"brand","patch":{"label":"Working"}},{"command":"set","item":"time","patch":{"highlight":true}}]'
```

`barbar sensor power` reads the latest cached value. It returns `null` until that detector has published a value; enable the detector through config or Lua first.

## Lua plugins

Each plugin has its own Lua VM, event receiver, and async task. A command awaited by one plugin leaves AppKit and other plugins free to run. Ordinary callbacks within a plugin run sequentially. Use `bar.async` for background work that should leave that plugin's click and hover callbacks responsive. See the [plugin SDK guide](docs/plugins.md).

Save this as `plugins/custom.lua` beside the config above:

```lua
local name = "greeting"
bar.add({ name = name, label = bar.settings.greeting, position = "left", clickable = true })

bar.on("tick", function()
    -- Arguments go directly to the process; use a shell explicitly if you need one.
    local text = bar.exec({ "/usr/bin/uname", "-m" }, 1000)
    bar.set(name, { label = text:gsub("%s+$", "") })
end)

bar.on("mouse.clicked", function(event)
    if event.item == name and event.button == 0 then
        bar.set(name, { highlight = true })
    end
end)
```

| API | Behavior |
| --- | --- |
| `bar.add(item)` | Add a named item; duplicates fail. |
| `bar.set(name, patch)` | Patch an item or `/regex/` selection; validation errors leave state intact. Nested style tables merge. |
| `bar.remove(name)` | Remove an item or `/regex/` selection. |
| `bar.push(name, value)` | Append a 0..1 graph sample, keeping the configured history. |
| `bar.configure(patch)` | Patch live bar settings. |
| `bar.animate(name, patch, duration_ms, easing, queue)` | Interpolate supported numeric and color fields; defaults are 200ms, `ease_in_out`, and no queue. |
| `bar.move(name, index)`, `bar.sort(names)` | Change item order; indexes start at 1 and sort must include every item once. |
| `bar.batch(operations)` | Apply a list of operations atomically, using the CLI batch format. |
| `bar.query()` | Read the current bar and item snapshot. |
| `bar.sensor(name)` | Enable a native detector and read its cache; returns `nil` before its first value. |
| `bar.on(event, callback)` | Subscribe to an event's data table; native sensor events also enable their detector. |
| `bar.emit(event, data)` | Publish an event to plugins. |
| `bar.observe(notification, event)` | Forward a distributed macOS notification as `{notification=..., info=...}`. |
| `bar.set_volume(value)` | Set output volume in 0..1 on supported audio devices. |
| `bar.permissions()` | Read Accessibility, Screen Recording, Bluetooth, and Location permission status without prompting. |
| `bar.request_permission("bluetooth" or "location")` | Show macOS's access request after a user click. The user approves access in the system dialog. |
| `bar.async(callback)` | Start a cancellable background Lua coroutine; up to 32 active jobs per plugin, 15-second deadlines. |
| `bar.sample(kind, argument)` | Await native `disc`, `wifi`, or `bluetooth` sampling away from the UI thread. |
| `bar.set_radio_power(kind, enabled)` | Await Wi-Fi/Bluetooth power control; `enabled` must be a boolean. Returns confirmed state, or throws on failure. |
| `bar.sleep(milliseconds)` | Yield for 0..60000ms without spawning a process; useful for hover dismissal and async jobs. |
| `bar.open_settings("wifi" or "bluetooth")` | Open the selected System Settings page. |
| `bar.open_app(name)` | Open/focus an app by name, bundle identifier, or app path. |
| `bar.exec(argv, timeout_ms)` | Await a command; default 3000ms; throws on failure, timeout, or output over 1MiB per stream. |
| `bar.watch(argv, event)` | Run a line-oriented detector process and publish `{line=...}`; reconnects with backoff up to 30s. |
| `bar.json(text)`, `bar.encode(value)`, `bar.null` | Decode JSON, encode JSON, or represent an explicit null. |
| `bar.log(text)` | Write a plugin-prefixed message to stderr. |
| `bar.settings`, `bar.name`, `bar.config_dir` | Read the plugin's TOML settings, configured name, and absolute config directory. |
| `bar.theme`, `bar.calendar_app` | Read the selected theme and shared calendar app. |

Animation easing options are `linear`, `ease_in`, `ease_out`, and `ease_in_out`. Durations are 1..60000ms. Set `queue` to true to append a transition. Supported fields include item width, value, opacity, offsets, padding, corner radius, borders, image size, text size/color/padding/offsets, and graph colors/line width. Completion emits `animation.completed` with `item` and `id`.

`require("barbar")` returns the SDK. Pure Lua `require("helpers.format")` searches the plugin's directory and the shared `plugins/` directory for `helpers/format.lua` or `helpers/format/init.lua`. Modules are cached per VM, support async SDK calls, and are reloaded with the plugin. C modules and `package` are unavailable.

`bar.exec` can yield in the top-level chunk, a registered callback, or a background job. Lua includes base, table, string, math, utf8, and safe `os` functions such as `os.date`. Blocking `os.execute`, `io`, and `debug` are unavailable. Use `bar.exec` or `bar.watch` for external work. Plugins are trusted code: their commands run with your account's permissions. Separate VMs do not provide OS-level isolation.

Each VM has a 16MiB memory limit. Lua yields every 10,000 instructions; each callback has a million-instruction budget and a five-second deadline. A plugin can register up to 128 callbacks and eight process detectors. Reloading or stopping a plugin cancels its detectors, and timeout or cancellation kills subprocess groups. Event queues hold 128 events. A lagging plugin receives `resync` and should reread its source. Timers skip missed ticks after sleep.

### Events

Lifecycle events are `init`, `tick`, `resync`, `system.sleep`, `system.woke`, and `clock.changed` (clock/timezone changes). Native app and display events are `front_app.changed` (`name`, `bundle_id`), `space.changed`, and `display.changed`.

Mouse events are `mouse.clicked` (`item`, zero-based `button`, native `modifiers`, `modifier_names`, `display`), `mouse.entered`/`mouse.exited` (`item`, `display`), `mouse.dragged` (`item`, `x`, `y`, `button`, `display`), and `mouse.scrolled` (`item`, `delta`, `display`). Native slider input updates the item's value and emits `slider.changed` with `item` and `value`; a plugin can use that event to change volume or another setting. Menu selection emits `popup.selected` with `item`, zero-based `index`, and a zero-based `path` for nested entries. Right-click opens an item's menu or toggles its `popup_items` panel.

Native detectors publish `cpu.changed`, `memory.changed`, `input_source.changed`, `power.changed`, `audio.changed`, `network.changed`, `wifi.changed`, `windows.changed`, `spaces.changed`, `brightness.changed`, and `media.changed`. Subscribe with `bar.on`, call `bar.sensor`, or list detector names in the top-level `detectors` array to enable them. Sensor data can be unavailable, so check for `nil`, `available`, or the sensor's presence field before using a value. A process detector also emits `<event>.status` with `connected` and an optional error when it starts or exits.

### Bundled plugins

| Source | Use |
| --- | --- |
| `builtin:cpu` | Mach CPU sampling every second; settings: `item`, `graph`. Reports aggregate and per-core percentages. |
| `builtin:memory` | Native memory sampling every second; settings: `item`, `graph`, `format="bytes"` or percentage default. Reclaimable inactive/speculative/free pages are excluded from used memory. |
| `builtin:disc` | Volume usage, with `builtin:disk` alias; settings: `item`, `path` (default `/`), `format="free"` or percentage default. Default interval 10 seconds. |
| `builtin:wifi` | Link changes, hover network scan and on/off control, click Wi-Fi settings; settings: `item`, `popup_width`. Network names can require Location access. |
| `builtin:bluetooth` | Paired/connected devices, nearby BLE devices, and on/off control in the hover panel; click Bluetooth settings. Settings: `item`, `popup_width`; status refresh defaults to 15 seconds. No pairing or connections are initiated. |
| `builtin:input_source` | Reacts to input source notifications; settings: `item`, `full_name`, `labels` (source ID to label). No keystroke capture or Input Monitoring permission. |
| `builtin:time` | `os.date` format, default `%H:%M`, 1-second interval; click the selected calendar app. |
| `builtin:date` | Default `%a %d %b`, 60-second interval; settings: `item`, `format`, `calendar_app`, shared with time. |
| `builtin:clock` | Combined legacy clock; settings: `item`, `format`, `calendar_app`; defaults to a 1-second interval. |
| `builtin:battery` | Battery level from IOKit power notifications; hides itself when there is no battery. |
| `builtin:aerospace` | Workspace apps, focus, and click-to-switch; see below. |
| `builtin:volume` | Native output-volume slider. |
| `builtin:media` | Now-playing text and artwork when available, with Music/Spotify notification fallbacks. |
| `builtin:spaces` | Mission Control Space indicators; settings: `prefix`, `position`, `show_apps`, `fullscreen`. |
| `builtin:command` | Run an argument-array command on a timer/events or read a persistent stream. |

The command plugin requires `settings.command`. It accepts `item`, `position`, `icon`, `events`, `timeout_ms`, `json`, and `stream`. Plain output becomes the label; JSON output becomes an item patch. Stream mode treats each line as an update. Commands receive `NAME`, `SENDER`, `CONFIG_DIR`, `INFO` (JSON), `BUTTON`, `MODIFIER`, and `SCROLL_DELTA` environment variables. A relative executable path containing `/` resolves from the config directory. Shell scripts must be executable or run through an explicit interpreter.

### Permissions and macOS support

Use `barbar permissions` to inspect access. Explicit requests are `barbar permissions accessibility`, `screen-capture`, `bluetooth`, or `location`. When the native app is running, requests go to that app so access belongs to its identity. macOS owns the consent prompt; approve it yourself. With no app running, a standalone request waits up to 30 seconds. Restart/reload after granting access if a provider does not refresh automatically.

The ordinary bar does not need Accessibility or Screen Recording. Window observation and alias clicks use Accessibility; alias capture needs Screen Recording. Wi-Fi scanning uses [CoreWLAN](https://developer.apple.com/documentation/corewlan/cwinterface/scanfornetworks%28withname%3Aincludehidden%3A%29); network names may require Location access, without requesting coordinates. Bluetooth reads [paired devices](https://developer.apple.com/documentation/iobluetooth/iobluetoothdevice) and scans BLE advertisements only when already authorized. Missing access produces an explanatory hover row; ordinary startup does not request these permissions.

Hover Wi-Fi or Bluetooth and click **Turn … on/off** in its panel. If access is missing, use **Allow Bluetooth access** or **Allow Location access**, then approve the macOS dialog. The panel stays open while you move into its controls. Clicking the bar widget still opens settings, and the panel has a separate settings button. Pending controls and informational rows have no hover highlight; a failed request reports an error and keeps the confirmed power state.

The renderer uses public AppKit APIs. Some optional integrations need private macOS APIs: Mission Control Space enumeration uses SkyLight, brightness uses DisplayServices, system-wide media data uses MediaRemote, and Bluetooth power uses optional IOBluetooth preference functions. Their availability can change between macOS releases. Plugins should handle unavailable data. Aliases use ScreenCaptureKit for capture and forward clicks only when permission allows.

## AeroSpace

Enable `source = "builtin:aerospace"` to show workspaces with sorted, deduplicated app names. The plugin highlights the focused workspace, maps workspaces to AppKit displays, and switches workspaces on click. The focused app follows the workspace list in the same group; its right-click menu contains the window title. Workspace names may contain spaces, and the plugin handles empty workspaces and temporary disconnections.

Settings are `command` (default `aerospace`), `prefix` (default `aerospace`), `position` (default `left`), and `hide_empty` (default `false`). Use an absolute executable path for `command` when launching without your shell's PATH.

The plugin probes `aerospace subscribe --help` and uses a persistent JSON-lines stream when that command exists. If your version has no `subscribe`, add these hooks to your AeroSpace config, merging them with any existing callbacks:

```toml
exec-on-workspace-change = ['/bin/sh', '-c', '/absolute/path/to/barbar emit aerospace.changed']
on-focus-changed = ['exec-and-forget /absolute/path/to/barbar emit aerospace.changed']
```

Replace the path with the output of `command -v barbar`. App activation, display changes, and enabled window notifications also refresh the plugin. Keep `interval_ms = 10000` to recover from missed events, window closures, and disconnections. Without hooks or a subscription stream, some workspace changes may wait for that timer. Barbar does not edit AeroSpace's config or move windows automatically.

## Development

```sh
make test
cargo run -- -c examples/barbar.toml run --headless
```

Headless mode runs the same core and IPC without AppKit windows or native detectors. The smoke test starts a temporary daemon; stop any running Barbar instance before running it. Tests cover config validation, atomic mutations and batches, graph bounds, subprocess cleanup, plugin isolation, embedded Lua, AeroSpace behavior, IPC, reload failure recovery, file watching, and shutdown. Native rendering, permission flows, monitor hotplug, fullscreen behavior, and assistive technology still need manual macOS checks.

After `make build`, `python3 tests/benchmark.py` measures hidden native bars with 20 static items and no plugins. If it finds SketchyBar, it runs a separate comparison instance without changing the user's instance. The report includes idle CPU, resident memory, and one-shot CLI update latency. Hidden bars do not measure visible redraw cost or a real plugin workload.

See [architecture](docs/architecture.md) for state ownership, reload behavior, and performance limits, or [feature parity](docs/parity.md) for the remaining work.
