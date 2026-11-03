# Architecture

Rust owns config, item state, plugin lifetimes, subprocesses, and a private Unix socket. The Objective-C bridge owns AppKit windows, drawing, accessibility elements, input, and native notifications. AppKit runs on the main thread. Static items redraw when state changes; a frame timer runs only for active interpolation or scrolling text. Barbar has no webview or JavaScript runtime.

## From config to pixels

1. TOML selects a theme under the XDG config directory. The loader merges theme appearance defaults under explicit settings, resolves color tokens, then validates strict Serde schemas. External Lua sources resolve from the config directory or its `plugins/` directory. Official sources have editable local overrides and embedded fallbacks. Startup and reload compile every plugin before running it.
2. All Lua plugins run inside the single Barbar process. Each has an isolated Lua 5.4 VM and Tokio task, sharing two worker threads. The 16 MiB limit per VM is a ceiling, not a reserved allocation. Pure Lua modules load through a restricted `require`; no C module loader is exposed. Instruction hooks yield from async coroutines so deadlines and cancellation can interrupt tight loops. `bar.async` runs bounded background jobs inside a VM without holding up its ordinary event callbacks. A plugin can explicitly launch subprocesses through the command/process SDK; Lua itself does not require them.
3. Commands receive argument arrays. Tokio drains stdout and stderr concurrently, with output limits, null stdin, process groups, and kill-on-drop cleanup. Persistent process detectors read lines and reconnect after failures.
4. Native notifications, input, process detectors, the CLI, and Lua publish to a bounded broadcast bus. Each plugin has its own receiver. Falling behind produces a `resync` event. Native sensor events also update a cache that Lua and the CLI can query.
5. Mutations validate a candidate snapshot before replacing state. Nested style patches merge, selectors can match multiple items, and a batch commits only if every operation succeeds. Identical mutations do not request a redraw. A watch channel and an 8ms collection window combine bursts.
6. The renderer receives the latest snapshot as owned JSON. AppKit applies it on the main queue, lays out items in points, excludes the notch, and draws through Core Graphics and AppKit. Panels join all desktop Spaces below the native menu bar and hide in fullscreen by default. AppKit presentation and Space changes refresh visibility without waiting for plugin updates. Per-display overrides adjust the shared bar config.

The core has no AeroSpace commands or workspace model. `plugins/aerospace.lua` uses the same item, event, and process APIs as a local plugin. Workspace names stay in argument arrays instead of passing through a shell.

## Native integrations

`native/bar.m` handles bar panels, overflow, text and image drawing, nested menus, popup panels, interpolation, and input. It exposes item labels and slider values to accessibility clients. Reduce Motion disables interpolation, content crossfades, and text scrolling.

`native/sensors.m` handles IOKit power notifications, CoreAudio volume, network changes, CoreWLAN events, distributed notifications, and directory watching. Detectors start when requested in config, through `bar.sensor`, or through a native sensor event subscription. Headless mode does not start native detectors.

`native/system.m` samples CPU and memory with Mach APIs on a GCD metrics queue. CPU samples establish a delta baseline and release Mach-allocated processor arrays after every sample. Input source changes use Carbon TIS notifications, without keyboard capture. Filesystem capacity and Wi-Fi/Bluetooth discovery and power control run through Tokio blocking workers behind a four-request limit, away from AppKit and plugin event callbacks. Power mutations are serialized per adapter and verified by readback. Wi-Fi uses public CoreWLAN control; Bluetooth uses optional, dynamically resolved IOBluetooth preference functions. Bluetooth discovery combines paired devices with named BLE advertisements during a bounded scan. Missing authorization returns a readable result without requesting access at startup.

`native/desktop.m` observes windows through Accessibility and window metadata, enumerates Mission Control Spaces, reads brightness, and captures aliases through ScreenCaptureKit. Space enumeration uses optional SkyLight functions; brightness uses optional DisplayServices functions. Alias capture needs Screen Recording permission, and forwarding a click needs Accessibility permission. These permissions are queried without prompting unless the user explicitly requests them through the CLI.

`native/media.m` loads optional MediaRemote functions for now-playing metadata and artwork. The bundled media plugin also listens for Music and Spotify distributed notifications. Space, brightness, and media integrations depend on private macOS APIs; callers must handle unavailable data and recheck support after macOS upgrades.

## Startup, reload, and shutdown

An advisory lock allows one daemon per user. Its socket lives in `/tmp/barbar-<uid>/`. Barbar checks that directory's owner, mode 0700, and absence of symlinks. IPC requests are limited to 64KiB, ten seconds, and sixteen simultaneous connections. The CLI can query and mutate items, update bar settings, animate, batch operations, read cached sensors, emit events, reload, and quit.

Startup waits for plugin top-level code and `init` callbacks to succeed. Reload first validates TOML, source files, and Lua syntax, then initializes replacement plugins against staged item state while the old plugins remain active. If initialization fails, it cancels the replacements and keeps the old state and tasks. On success, it aborts and awaits the old tasks, activates the staged state, resumes the new plugins, and updates file watches.

Staging protects item state, not external effects. An initialization command, emitted event, or volume change can take effect before a reload commits, and Barbar cannot roll it back. Plugin authors should keep initialization side effects small. Later callback errors are logged without stopping unrelated plugins.

With `auto_reload`, native file and directory watchers detect in-place writes and replacement saves for config, local plugins, helper modules, and themes. Watches include symlink targets and newly discovered files after failed saves. The loop debounces for 150ms and compares config/source/asset contents against the active bundle shared with the manual reload path. Invalid saves leave the current setup running. File watching also works in headless mode on macOS; other platforms need explicit reload.

Plugin cleanup clears Lua callbacks to break reference cycles and aborts process detectors and background jobs. An already-running native blocking call cannot be canceled; it retains its concurrency slot until it finishes, even after the Lua request times out. Legacy Bluetooth APIs run on the main thread of isolated helper processes because their coordinator can hang during initialization inside AppKit. Helpers have separate read/control limits and are killed on cancellation or a nine-second timeout, protecting the other native providers. SIGINT, SIGTERM, and `barbar quit` stop the native loop and runtime, then remove the socket. After a crash, a new daemon removes a stale socket only after obtaining the lock. The private directory and lock file may remain.

`src/service.rs` installs an optional per-user launchd agent with a fixed executable path and log destination. It restarts unsuccessful exits, while an ordinary `barbar quit` leaves it stopped until the next load or login.

## Performance limits and measurements

Async commands keep slow subprocesses off the render thread, and item mutations do not need shell processes. These choices alone do not establish that Barbar is faster than SketchyBar.

The main costs and limits are:

- State mutations clone the item list and render a full JSON snapshot. The model caps items at 512. Use deltas if profiling shows copying or serialization is expensive in real configs.
- Ordinary callbacks in one plugin run sequentially; slow hover scans use background jobs. A busy source can overrun the 128-event queue; its plugin must handle `resync` by rereading the source.
- AeroSpace queries spawn its CLI. A socket client would be worth adding if those queries dominate a measured workload.
- Changed snapshots rebuild native layout and drawing. Each item's width is measured once per layout pass, and only scrolling-enabled text needs overflow measurement. Evicting native caches reuse text attributes (256 entries) and configured symbol/app/local images (128 entries), with color, font, and alignment included where applicable so theme changes take effect.
- Scrolling text and interpolation use a frame timer while active. Hidden or static bars do not exercise the same drawing workload.

`tests/benchmark.py` compares hidden native bars with 20 static items, no plugins, and sequential one-shot CLI updates. It reports idle CPU, resident memory, daemon CPU during updates, and median/p95 CLI latency. It uses a separately named SketchyBar binary to keep its socket separate from an existing instance. The report records the platform, binary hashes, and scenario.

That benchmark does not measure visible redraw time, wakeups, real window-manager events, or plugin costs. A useful end-to-end comparison still needs equivalent visible configs, update frequencies, physical displays, and idle/update measurements on the same hardware.

Recorded results and their limits are in [benchmarks.md](benchmarks.md). The initial baseline uses more resident memory than SketchyBar and does not show an overall speed advantage.

`python3 tests/performance.py --seconds 20` measures a visible bar with 20 embedded Lua VMs: a static idle phase, then ten events per second updating all 20 items. It records CPU time, child CPU time, wakeups, resident memory, and physical footprint (including graphics allocations). Stop the normal bar before running it. It uses synthetic values and does not sample or change hardware. `make test` also checks native cache reuse/invalidation, layout measurement, scrolling timers, and explicit animation timers.
