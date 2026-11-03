# Architecture

The Rust executable owns config, state, plugin lifetimes, process supervision, and a private Unix socket. A small Objective-C bridge owns AppKit windows, drawing, accessibility elements, mouse input, and workspace notifications. AppKit always runs on the process's main thread. There is no webview, JavaScript runtime, polling render loop, or per-item shell invocation for text changes.

## Data flow

1. Config is parsed with strict Serde schemas. External Lua is read relative to that config; official Lua plugins are embedded in the binary. Syntax validation precedes startup/reload.
2. Each plugin runs an independent Lua 5.4 VM in a Tokio task. The runtime has two worker threads. Lua instruction hooks apply globally to the async coroutines and yield cooperatively, allowing deadlines and cancellation to take effect even for tight loops.
3. Sensors await argument-array commands. Detectors keep long-lived line readers. Tokio drains stdout/stderr concurrently. Commands use process groups, null stdin, output bounds, and kill-on-drop supervision.
4. Native notifications, mouse events, detectors, CLI commands, and Lua publish to a bounded broadcast bus. Plugins receive independent cursors; lag triggers reconciliation rather than unbounded allocation.
5. Item changes validate a candidate before replacing state. Identical mutations do not notify the renderer. A watch channel coalesces pending redraw requests; a short 8ms collection window combines bursts.
6. Only the latest snapshot crosses the FFI boundary as owned JSON. AppKit dispatches updates to its main queue. Items are laid out in logical points, excluding the notch, then drawn with Core Graphics/AppKit. Native panels join Spaces and support fullscreen auxiliary windows.

The core has no references to AeroSpace commands or workspace models. `plugins/aerospace.lua` uses the same APIs available to a local plugin. Its only assumptions are upstream CLI capabilities and JSON fields. The command argument vector keeps workspace names out of a shell.

## Lifecycle

An advisory lock enforces one daemon per user. A socket lives under `/tmp/barbar-<uid>/`, in a directory checked for ownership, symlinks, and mode 0700. IPC requests are at most 64KiB, have a ten-second deadline, and at most sixteen simultaneous connections. The interface supports querying, item mutations, graph samples, custom events, reload, and quit.

Reload validates the TOML, external files, and Lua syntax before replacing the current config. It aborts and awaits old plugin tasks before resetting model state, and explicitly clears Lua callbacks to avoid reference cycles. Detectors are aborted by the plugin's resource guard. Runtime plugin errors are isolated and logged; plugin initialization is not rollback-safe for external side effects.

SIGINT, SIGTERM, and `barbar quit` close the native event loop, stop the runtime, and remove the socket. A stale socket from a crash is removed only after obtaining the daemon lock. The lock file and private directory can remain safely.

## Performance boundaries

This design removes process startup from normal item mutations and keeps slow commands off the render thread. It does not establish that Barbar is faster than SketchyBar. A comparison must include the same items, update frequencies, WM events, physical displays, and steady-state memory/CPU measurements.

Current deliberate limits:

- The state model clones the item list for transactional updates and serializes a full snapshot for rendering. This is simple and bounded at 512 items, but should be replaced with validated deltas if profiling shows it dominates realistic workloads.
- Lua callbacks within a plugin run sequentially. High-volume sources may overrun the 128-event queue; plugins must handle `resync` and re-read their source of truth.
- AeroSpace queries currently spawn its CLI. This avoids binding the plugin to an undocumented/older socket protocol. A generic async framed-socket Lua API would be the next step if equivalent CLI work dominates a measured workload.
- Battery uses asynchronous `pmset` polling once per minute. Native IOKit power notifications would eliminate that process and improve freshness.
- Native layout and item drawing are rebuilt on each changed snapshot. Text/image measurement caching beyond app icons should follow native profiling.

The next performance step is a repeatable native idle/update benchmark against SketchyBar, followed by changes justified by those measurements.
