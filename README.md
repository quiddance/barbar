# Barbar

A native macOS status bar with a Rust core, TOML configuration, and embedded Lua 5.4 plugins. AeroSpace is an official plugin, not a dependency of the core.

**Status: working early implementation, not yet a complete SketchyBar replacement.** The renderer, async plugin runtime, IPC, and AeroSpace integration run locally. [The parity checklist](docs/parity.md) separates implemented behavior from remaining work. No comparative performance claim has been established yet.

## Run

Requires macOS 13+, Rust, and Xcode Command Line Tools. Apple Silicon is tested; Intel is not yet tested.

```sh
cargo run --release --locked -- run
```

No config is needed for the starter bar: workspace/app information from AeroSpace (when available), battery, and clock. To customize:

```sh
mkdir -p ~/.config/barbar
cargo run --quiet -- init > ~/.config/barbar/barbar.toml
cargo run --release --locked -- check
cargo run --release --locked -- run
```

Only run the `init` redirection when creating a new config; it replaces an existing file. `$XDG_CONFIG_HOME/barbar/barbar.toml` is used when that environment variable is set. `-c path/to/barbar.toml` selects an explicit config. Lua file paths resolve relative to that config.

```sh
cargo install --path . --locked
barbar query
barbar set clock '{"color":"#a6b8fa"}'
barbar emit my.event '{"message":"hello"}'
barbar reload
barbar quit
```

`make app` builds an ad-hoc signed `target/Barbar.app`. It reads the same config and runs without a Dock icon. Launch it with `open target/Barbar.app`. `barbar quit` stops either the CLI or app instance. It does not install a login item or modify the macOS menu bar.

Hide the system menu bar yourself if you want Barbar to occupy its place. Barbar uses public AppKit APIs and does not reserve screen space; configure AeroSpace's outer top gap to suit the bar's height + offset (36 points with the defaults).

## Configuration

Start with [examples/barbar.toml](examples/barbar.toml). Defaults apply to omitted fields; unknown fields and invalid values are errors.

```toml
[bar]
height = 32
position = "top"       # top | bottom
displays = "all"       # all | main
background = "#181b24ee" # RRGGBB or RRGGBBAA
accent = "#a6b8fa"
animation_ms = 120     # content crossfade; 0 disables it

[[items]]
name = "hello"
position = "left"      # left | center | right | notch_left | notch_right
icon = "◈"             # text, or app:com.apple.Safari for a native app icon
label = "Hello"

[[plugins]]
name = "custom"
source = "plugins/custom.lua"
interval_ms = 1000     # 0 = events only; positive intervals must be >= 100ms
[plugins.settings]
greeting = "Hello"
```

Other bar fields: `margin`, `offset`, `padding`, `gap`, `corner_radius`, `foreground`, `font`, `font_size`, `hidden`.

Other item fields: `kind` (`item`, `graph`, `slider`, `bracket`), `color`, `background`, `highlight`, `drawing`, `width` (0 = automatic), `display` (0 = all; otherwise 1-based `NSScreen.screens` index), `value` (0..1), `samples`, `popup` (menu labels), `members` (bracket item names). Text truncates to fit; automatic widths compress when needed, and items that still cannot fit are omitted. The notch is excluded from layout. Crossfades honor Reduce Motion.

`check` parses config and compiles Lua without executing it. `reload` validates everything first, then cancels old plugins and resets items from config. Invalid TOML, missing plugin files, or Lua syntax errors preserve the running configuration. Lua runtime failures are logged and may leave that plugin partially initialized; runtime reload is not a transaction across plugin side effects.

## Lua plugins

Each configured plugin gets its own VM, event receiver, and async task. A command awaited by one plugin does not block AppKit or other plugins. Callbacks within one plugin execute sequentially.

```lua
local name = "greeting"
bar.add({ name = name, label = bar.settings.greeting, position = "left" })

bar.on("tick", function()
    -- An argument array: no implicit shell, interpolation, or quoting to maintain.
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
| `bar.set(name, patch)` | Validate and patch an item; errors leave its previous state intact. |
| `bar.remove(name)` | Remove an item. |
| `bar.push(name, value)` | Append a 0..1 graph sample; retain the latest 256. |
| `bar.query()` | Current bar and item snapshot. |
| `bar.on(event, callback)` | Subscribe to an event; receives its data table. |
| `bar.emit(event, data)` | Publish to plugins. |
| `bar.exec(argv, timeout_ms)` | Await a command; default 3000ms; throw on failure, timeout, or output over 1MiB per stream. |
| `bar.watch(argv, event)` | Start a line-oriented detector process; publish `{line=...}`. Reconnect with backoff up to 30s. |
| `bar.json(text)` | Decode JSON into Lua values. |
| `bar.log(text)` | Write a plugin-prefixed diagnostic to stderr. |
| `bar.settings` | This plugin's TOML settings. |

`bar.exec` must run in the plugin's top-level chunk or a registered callback, where it can yield. Lua includes base, table, string, math, utf8, and safe `os` functions such as `os.date`. Blocking `os.execute`, `io`, `package`, and `debug` are unavailable. Use `bar.exec`/`bar.watch` for external work. Plugins are trusted code: commands run with your account's permissions; VM isolation is not an OS security sandbox.

VMs have 16MiB memory limits. Lua yields every 10,000 instructions, and each invocation has a million-instruction budget plus a five-second async deadline. A plugin can register up to 128 callbacks and eight detectors. Aborting/reloading a plugin cancels its detectors; subprocess groups are killed on timeout/cancellation. Event queues retain 128 events; a lagged plugin receives `resync` and should refresh its state. Timers skip missed ticks instead of replaying them after sleep.

Core events: `init`, `tick`, `resync`, `front_app.changed` (`name`, `bundle_id`), `space.changed`, `display.changed`, `system.sleep`, `system.woke`, `mouse.clicked` (`item`, zero-based `button`, native `modifiers`, `display`), `mouse.entered`, `mouse.exited`, `mouse.scrolled` (`item`, `delta`, `display`), `slider.changed` (`item`, `value`), and `popup.selected` (`item`, zero-based `index`). Right-click an item to open its `popup`. Handle `slider.changed` by calling `bar.set` with the new value. A detector also emits `<event>.status` with `connected` and an optional error when it starts/exits.

## AeroSpace

Enable `source = "builtin:aerospace"`. The plugin shows each workspace with deduplicated, sorted app names, highlights the focused workspace, maps workspaces to AppKit displays, shows the focused app/window title, and switches workspaces on click. Workspaces can have arbitrary names, including spaces. Empty workspaces and temporary disconnections are handled.

Settings: `command` (executable, default `aerospace`), `prefix` (item namespace, default `aerospace`), `position` (default `left`), `hide_empty` (default `false`). Set `command` to an absolute executable path if launching the app without a shell's PATH.

The plugin detects `aerospace subscribe --help`. If available, it uses a persistent JSON-lines event stream. The installed AeroSpace 0.20.3-Beta does **not** provide that command. For this and older versions, add these hooks to your AeroSpace config, merging with existing callbacks:

```toml
exec-on-workspace-change = ['/bin/sh', '-c', '/absolute/path/to/barbar emit aerospace.changed']
on-focus-changed = ['exec-and-forget /absolute/path/to/barbar emit aerospace.changed']
```

Use the actual installed `barbar` path (`command -v barbar`). App activation and display notifications also refresh the plugin. `interval_ms = 10000` reconciles missed events, window closures, and reconnects on every supported version. Without hooks or `subscribe`, workspace changes between windows of the same app may wait for that reconciliation. Barbar never edits AeroSpace's config or moves windows automatically.

## Development

```sh
make test
cargo run -- -c examples/barbar.toml run --headless
```

The headless mode uses the same core and IPC without AppKit windows. The smoke test starts a temporary daemon and therefore requires that another Barbar instance is not running. Tests cover config validation, atomic item mutations, bounded graph buffers, subprocess timeout and cleanup, plugin isolation, actual embedded Lua, AeroSpace behavior, IPC, invalid reload preservation, reload lifecycle, and shutdown. Native drawing, monitor hotplug, and accessibility need macOS checks in addition to those tests.

See [architecture](docs/architecture.md) for ownership and performance decisions, and [parity](docs/parity.md) for the upstream feature inventory and next work.
