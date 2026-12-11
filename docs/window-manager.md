# Built-in window management

Barbar includes its own optional window manager, virtual workspaces, and window borders. It does not run AeroSpace or JankyBorders. It is disabled by default. This is experimental. Tests cover the layout model and mocked macOS backend, and single-display desktop trials cover shortcuts, tiling, grouping, detaching, floating zoom, minimize/restore, native fullscreen, app placement, and helper-crash recovery. Multi-display hardware and stalled-WindowServer testing are still outstanding.

## Safe testing while another manager runs

```sh
barbar wm simulate  # Pure model: three windows, join, detach, remembered relaunch
barbar wm doctor    # Read-only permission, API availability, and competing-process checks
barbar wm query     # Disabled status, or the running WM's layout
barbar check        # Validate config, rules, shortcuts, and theme colors
```

Neither simulation nor diagnostics installs keyboard hooks or moves windows. An absent `[wm]` table is equivalent to `enabled = false`. With WM disabled there is no helper process, Accessibility observation, event tap, or border overlay. Settings can be edited while disabled.

Before an actual desktop test: grant Barbar Accessibility access, stop other window managers/border tools, then enable WM. Barbar refuses to start alongside `AeroSpace`, `yabai`, or `borders`; it never stops them for you. Do not enable WM merely to inspect Settings.

## Configuration

Everything user-configurable stays in `barbar.toml`. **Settings → Windows** provides autosaving controls for enabling WM, placement memory, gaps, borders, workspaces and monitor assignments, shortcut modes, key aliases, and window rules. **Add Common Shortcuts** adds bindings without replacing existing ones or enabling WM.

```toml
[wm]
enabled = false
remember_app_workspaces = true
workspaces = ["1", "2", "3", "4", "5", "6", "7", "8", "9"]

[wm.gaps]
inner = 8
outer = 8

[wm.borders]
enabled = true
width = 2
radius = 10 # fallback when macOS cannot report the window’s corner radius
active_color = "@accent"
inactive_color = "@muted"

[wm.key_mapping]
preset = "qwerty" # or dvorak; these mappings apply to WM shortcuts only

[wm.key_mapping.aliases]
leader = "alt"

[wm.mode.main.binding]
leader-h = "focus left"
leader-j = "focus down"
leader-k = "focus up"
leader-l = "focus right"
alt-shift-h = "move left"
alt-shift-l = "move right"
alt-ctrl-l = "join right"
alt-shift-u = "detach right"
alt-1 = "workspace 1"
alt-2 = "workspace 2"
alt-shift-2 = "move-to-workspace 2"
alt-r = "mode resize"
alt-f = "fullscreen"
alt-space = "layout toggle"
alt-shift-space = "layout floating"
alt-ctrl-space = "layout tiling"
alt-enter = "exec open -a Terminal"
alt-shift-enter = ["move-to-workspace 2", "workspace 2"]

[wm.mode.resize.binding]
h = "resize width -40"
l = "resize width 40"
j = "resize height 40"
k = "resize height -40"
esc = "mode main"
enter = "mode main"

[[wm.rules]]
app_id = "com.apple.Safari"
workspace = "2"

[[wm.rules]]
app_id = "com.apple.finder"
title = "^(Copy|Move)" # optional regular expression
floating = true
```

Key names are physical QWERTY positions (or the selected Dvorak mapping), not the currently selected macOS input language. Supported modifiers are `alt`/`option`, `ctrl`/`control`, `shift`, and `cmd`/`command`. Keys include letters, digits, arrows, `space`, `enter`, `esc`, `tab`, `backspace`, `delete`, `home`, `end`, `pageup`, `pagedown`, and named punctuation (`minus`, `equal`, `comma`, `period`, `slash`, `semicolon`, `quote`, `backslash`, `leftbracket`, `rightbracket`, `backtick`). Aliases substitute a single key or modifier in a WM shortcut; they do not globally rewrite typing in applications. Duplicate physical chords and invalid commands are rejected before applying config.

An empty binding array (for example `cmd-h = []`) consumes the shortcut without forwarding it to macOS. Each other binding is one command or an ordered array. `exec` explicitly invokes `/bin/sh -c` on user-provided configuration. Unbound keystrokes pass through. Keep an `esc = "mode main"` binding in custom modes. No keyboard bindings are installed until WM is enabled.

## Commands

Commands work in bindings or through `barbar wm`, for example `barbar wm detach right`.

| Command | Behavior |
|---|---|
| `workspace NAME` | Reveal a configured virtual workspace and focus its remembered window. |
| `move-to-workspace NAME` | Move the focused window; learn the app/document destination. Stay on the source workspace. |
| `focus left/right/up/down` | Focus a directional neighbor in the workspace. |
| `move left/right/up/down` | Swap the focused window with a directional neighbor. |
| `join left/right/up/down` | Group with that neighbor along the perpendicular axis. |
| `detach left/right/up/down` | Promote the window out of its current group, including a root group; collapse redundant nested containers. |
| `layout horizontal/vertical/toggle` | Change the focused window's parent split orientation. |
| `layout h_accordion/v_accordion` | Overlapping horizontal/vertical stacks; directional focus raises the selected window. |
| `layout tiles vertical horizontal` | Return to tiles, or toggle orientation when already tiled. |
| `layout floating tiling` | Toggle floating/tiling. More generally, the first supplied layout that differs from the current layout is applied. |
| `layout floating/tiling` | Remove the focused window from tiling or return it. |
| `resize width/height/smart DELTA` | Adjust the nearest matching split, in approximate pixels; smart uses the parent orientation. |
| `balance` | Equalize the current workspace's split proportions. |
| `flatten` | Make its tiled windows horizontal siblings. |
| `fullscreen` | Toggle workspace-sized tiling zoom; this is not native macOS fullscreen. |
| `focus-monitor SELECTOR` | Focus a connected display's active workspace. |
| `move-workspace-to-monitor SELECTOR` | Move the current workspace, swapping visible workspaces when necessary. |
| `move-to-monitor SELECTOR` | Move the focused window to that monitor's visible workspace, retaining focus on the source. |
| `reload-config` | Validate and reload Barbar's config. |
| `mode NAME` | Change the active shortcut mode. |
| `close` | Ask the focused window to close normally; app save dialogs remain in control. |
| `forget-app BUNDLE_ID` | Clear that app's learned app and document destinations. Rules remain. |
| `query` | Inspect current workspaces, layout trees, windows, displays, focus and mode. |
| `stop` | Stop the current WM session and restore managed windows. Does not edit config. |
| `recover` | Explicitly restore journaled windows without enabling WM. Other managers must be stopped. |

Built-in window classification follows [AeroSpace’s app/window exceptions](https://github.com/nikitabobko/AeroSpace/blob/0921fb810de260b89f7c53abc00b249e47e1fc1d/Sources/AppBundle/model/AxUiElementWindowType.swift). Windows without an enabled fullscreen control normally float: System Settings, Calculator, utility/preferences dialogs, and similar small windows. Simulator and Photo Booth float explicitly. Buttonless terminal/editor exceptions remain tileable; Firefox/Zen picture-in-picture windows float; transient overlays such as Ghostty Quick Terminal and Xcode Open Quickly are left unmanaged. Classification runs when a window is first discovered, not on each layout update.

Use Settings → Windows → Floating windows to configure the defaults and app exceptions. Choose an `.app` from any folder; Barbar reads its identifier for you. “Identifier…” is available for apps you cannot locate. Window rules and calendar settings use the same chooser.

```toml
[wm.floating]
automatic = true # Detect utility windows and dialogs (enabled by default)
apps = ["com.apple.systempreferences"] # Always float these apps
tiled_apps = [] # Always tile these apps, overriding automatic detection
```

An app may appear in only one list. Changes save automatically and reapply the window-manager configuration. Transient popups remain unmanaged even when automatic floating is disabled. These preferences affect managed windows; they do not make overlays or menus into tiles.

A matching window rule with `floating = true` or `floating = false` in `[[wm.rules]]` has priority over these defaults and app exceptions. A workspace-only rule retains the configured floating preference. Use `layout floating tiling` to change the current window. Later observations preserve the chosen layout. The regression fixture contains 118 sanitized upstream window cases; attribution and the MIT notice are in `licenses/AeroSpace.txt` and bundled with the app.

The first matching rule wins. Workspace names are arbitrary strings declared in `wm.workspaces`; commands can contain names with spaces. Monitor assignments use stable display UUIDs (Settings records these automatically), a current numeric index, `main`, `built-in`, or a case-insensitive `name:REGEX` selector. Monitor commands also accept `next` and `prev`, ordered left-to-right then top-to-bottom, without wrapping:

```toml
[wm.workspace_monitors]
"2" = "DISPLAY-UUID"
```

Disconnected assignments fall back to a connected display and return when the assigned display reconnects. At most one workspace is visible on each display. Native fullscreen and minimized windows are excluded from tiling. Recognized dialogs float by default; transient popups are left to macOS. The WM preserves application minimum-size constraints; windows may not fit a layout when an app refuses the requested size. Borders automatically follow each window’s reported corner radius, including square windows. The radius is refreshed with window observations; rendering uses cached values. Borders track the actual window bounds independently of tiling and Accessibility scans, including while dragging or resizing. A single background query samples only visible managed window IDs at up to 60 Hz. Closed, hidden, and minimized windows lose their borders even if an app stops delivering Accessibility notifications; stale queries cannot restore borders removed by a workspace change. A stalled query hides outlines after 250 ms until tracking recovers. Unchanged borders are not redrawn. Focus notifications use a separate, bounded Accessibility connection per app; they recolor existing borders and notify the model without waiting for window enumeration or geometry writes. Late results from older focus requests or inactive apps are discarded. App activation alone does not select a window or switch workspaces. Barbar waits for the bounded native focused-window query; a newly focused window that is not yet known triggers discovery on the currently selected workspace. This keeps auxiliary windows such as Aven Glance on the workspace where they are opened. An exact focus observation for an existing window still reveals its assigned workspace, including Dock selection. When the previously focused window has closed, automatic focus falling back to a window on another workspace does not reveal that workspace. This applies to the close button and Command-W, and to delayed focus snapshots. A subsequent mouse selection, Command-Tab/window-cycle, or explicit WM focus/workspace command clears the fallback guard. A surviving window on the current workspace can still receive focus; no delay or animation is added. Dock/app activation of a known window does not queue a full scan ahead of its workspace layout; unknown windows still trigger discovery. Layouts deferred during a mouse press retain only the newest request and apply on release. On macOS versions without the optional SkyLight radius query, or if the query fails, `wm.borders.radius` supplies the fallback.

## Placement memory and recovery

With `wm.remember_app_workspaces = true` (the default), Barbar automatically saves each workspace's complete tiling tree: window order, nested groups, split directions, tile/accordion styles, and split weights. It also remembers floating-window bounds, workspace focus, zoomed tiles, and the visible workspaces. **Settings → Windows → Remember workspaces & layouts** controls this behavior. Layouts retain the same tile sizes on the same display and their proportions when display dimensions or gaps change. App minimum sizes still apply.

At initial app discovery, returning windows reclaim their saved positions. Missing apps leave no empty tiles, and closing apps does not erase their saved layout. An explicit rearrangement replaces the layout for the participating windows in that workspace. Barbar restores windows opened by macOS or the apps; it does not launch apps or reopen documents itself.

Initial discovery ends after the first complete, nonempty window snapshot for a process. During discovery, placement uses the existing window/process identity, an app-provided document URL, the window title, or an unused slot for the same app, in that order. Document matches are reserved before fallbacks. Identical windows without document identities can exchange positions after an app relaunch. Workspace rules override saved launch destinations; without a saved slot, document/app workspace memory supplies the launch destination. Additional windows in an already-running app join the active workspace, even if their title or document matches an old saved slot. Closing all windows does not reset this behavior; terminating and relaunching the app does. Existing window identities can still reclaim their slots after partial discovery during a Barbar restart. Apps that restore new windows in later batches after relaunch currently place those later windows on the active workspace. Floating/tiling rules apply to every new window. `barbar wm forget-app APP_ID` clears that app's saved layout slots as well as learned workspace destinations.

Learned state is stored per canonical config path under `~/Library/Application Support/Barbar/WindowManager/`, separate from TOML and dotfiles. Files include app IDs, document identifiers, window titles, workspace names, and layout geometry. Writes are atomic and private to the current user. A background writer coalesces changes over 100 ms and flushes the latest state on normal shutdown, keeping disk writes off the focus/layout thread. Abrupt termination can lose the most recent unsaved change. Invalid state is reported and preserved instead of silently overwritten. Existing files containing only app/document placement remain compatible.

Before the first managed geometry change, a durable recovery journal records the window's original frame. Normal shutdown/disable and parent-process loss trigger restoration. A later startup recovers an interrupted session before applying new layouts. `barbar wm recover` also restores without enabling WM. Recovery matches both window ID and owning process/app; failed restorations remain journaled. If a monitor disappeared, recovered windows are brought onto a connected screen.

Hover or right-click a workspace in the bar to inspect its windows by app and title. Click a row marked **Minimize** to minimize that specific window without changing workspace. Minimized, invisible, and native-fullscreen windows are labeled; longer lists have previous/next pages. The CLI equivalent is `barbar wm minimize-window WINDOW_ID` using an ID from `barbar wm query`.

WindowServer availability is checked independently of whether an app's Accessibility enumeration completes successfully. Missing or fully transparent windows and hidden apps do not reserve tiles or receive geometry/focus requests. Their saved layout slots remain intact. Offscreen parking and ordinary occlusion do not count as missing windows, and a failed WindowServer query leaves the previous state intact. Checks run with window observations and app hide/unhide events, with the five-second reconciliation pass as a fallback. Apps that render blank content in an otherwise valid, opaque window cannot be identified automatically; the window list provides a manual minimize action.

Virtual workspaces use offscreen parking, rather than native Spaces. macOS may leave a narrow strip of parked windows visible. WindowServer and individual apps can constrain placement.

## Isolation and responsiveness

The built-in helper runs separately from the bar and Settings. Its model/command worker has a bounded input queue; a separate keyboard thread never waits for Accessibility work. Each app has a serial work queue with 30 ms AX messaging timeouts and one-second backoff after failure. New layouts supersede queued old layouts, successful unchanged geometry is skipped, and native AX notifications drive discovery with a five-second reconciliation pass. Recovery is written before moving windows; failure to persist it prevents that move.

These choices limit Barbar's own work and isolate hung applications. They cannot force timely rendering or frame changes from a stalled WindowServer. There is no claim of a hard latency guarantee under arbitrary system load.

Config changes restart the helper safely: windows are restored, then re-adopted into their saved layout. Group structure, ordering, split weights, and floating positions survive the restart.

## Workspace widget

Add **Window Manager Workspaces** from Widgets, or configure:

```toml
[[plugins]]
name = "workspaces"
source = "builtin:wm"
settings = { position = "left" }
```

The whole workspace strip is one rearrangeable group. Entries follow display assignments, show focus, list window titles on hover, and switch workspaces on click. It stays hidden while WM is disabled. Lua plugins can call `bar.wm("query")`, execute commands with `bar.wm(...)`, and subscribe to `wm.changed`.

## Display spacing

`wm.gaps.inner` controls tile spacing; `outer` supplies the default screen-edge gaps. Optional `top`, `bottom`, `left`, and `right` override individual edges. Ordered `[[wm.gaps.monitors]]` entries with `monitor` (the same selector syntax) and `top` preserve display-specific top gaps; the first match wins. Edge gaps are measured from the display's usable bounds. Barbar also keeps windows below/above its own bar, so these gaps cannot put tiled windows under the bar. `wm.accordion_padding` defaults to 30 points. Accordion windows share the available space with fixed edge strips; adding windows does not progressively shrink the selected window. Directional navigation follows tree order even where windows overlap.

Layout command compatibility follows [AeroSpace's documented layout selection and smart-resize semantics](https://nikitabobko.github.io/AeroSpace/commands#layout). The migration fixture exercises the command forms used by the existing config; this is not an unrestricted AeroSpace config importer.

## Regression coverage

`cargo test --locked wm:: -- --test-threads=1` runs the model scenarios, including 40,000 deterministic mixed operations. Checks cover layout transitions with 1/2/3/8 windows, directional grouping and extraction, nested resize distances, floating zoom restoration, focused-window removal/minimization, invalid-command atomicity, placement memory, and simulated monitor disconnect/reconnect. `tests/native_render.py` includes native WM checks for geometry retries, independent app queues, recovery-journal write failure, failed Accessibility-mode restoration, minimized-window enumeration, and border rendering.

The opt-in desktop suite uses disposable apps from `tests/wm_fixture.m`. Build them with `python3 tests/wm_live.py --prepare`, launch both on an otherwise empty test workspace, then run `tests/wm_live.py` with `--binary`, `--workspace`, `--other-workspace`, `--restore-workspace`, and `--area X Y WIDTH HEIGHT`. The secondary workspace must also be empty; the fixture suite assumes 8-point inner gaps. The script refuses to rearrange non-fixture windows, restores the requested workspace on exit, resumes a suspended fixture in `finally`, and stops its bounded CPU-load workers. Quit both fixture apps afterward and clear their remembered placement with `barbar wm forget-app io.barbar.wm-test-a` and `barbar wm forget-app io.barbar.wm-test-b`.

A macOS desktop run on 2026-11-06 passed the live layout suite, including all four join/detach directions, top-level extraction, nested resize, both accordions, floating zoom/restore, cross-app focus, workspace movement, 120 rapid commands, a suspended app, and four-worker CPU load. Separate desktop checks passed minimize/restore with group retention, close-and-refocus, native fullscreen entry/exit, remembered app relaunch, and forced-helper-exit/restart with all 12 tracked windows retaining their workspace assignments. The final layout run measured CLI round trips of 10.2 ms median, 15.2 ms p95, and 44.4 ms maximum, including process startup. These are command-response measurements, not rendering latency guarantees.

A separate layout-memory desktop check on 2026-11-06 preserved all 14 live windows across a helper restart, including a four-window nested layout with unequal column widths and row heights. The test windows restored within one point of their measured bounds; quitting and relaunching one test app restored the same layout and bounds with new process/window IDs.

No test run proves every macOS app flawless. Physical multi-display combinations, sleep/wake, long-duration operation, older macOS releases, and a stalled WindowServer remain unverified on hardware. Applications may still impose minimum sizes that make a requested tile geometry impossible.

### Auxiliary-window activation regression — 11 December 2026

Source: Nick’s Aven Glance report and explicit authorization to fix Barbar, plus Barbar’s own native activation/focus pipeline. The model previously guessed an existing app window before the asynchronous Accessibility focus query completed. The regression reproduces a workspace 2 → 1 switch before the new Glance is discovered. App activation now invalidates the old observed focus without guessing a replacement; the existing exact-window query and discovery paths choose the destination. Tests cover late discovery, existing-window/Dock focus, apps spanning workspaces, and the existing quit-fallback protection. Native macOS Spaces behavior is outside this correction. No Aven activation workaround is introduced.

Verification: the new regression failed before the correction and passed afterward; all 54 headless window-manager tests passed. The release app passed stable-signature verification and was installed on 11 December 2026. The restarted helper reported enabled with 10 workspaces; the configuration hash and personal Aven PID were unchanged. The old bar deadlocked during shutdown after its WM helper retired, so its exact remaining process was stopped before replacement. The actual link/hotkey interaction with Glance remains for user confirmation. Local receipts: Aven checkout `.local/macos-glance-activation/{barbar-before.log,barbar-build-retirement.json,barbar-install.json}`.

### Auxiliary-window close fallback — 11 December 2026

Source: Nick confirmed Glance opening stays on the intended workspace, then reported a switch when closing it by its close button or Command-W. Barbar’s own native focus pipeline and public WindowServer description API were used; no third-party implementation research. `native/wm.m` checks the previous focused window’s existence when focus changes, before accepting either the fast focus notification or app-scan snapshot. It marks close fallback until a later explicit selection. The Rust bridge applies the existing local-workspace fallback admission to both close and application-quit observations. Unknown/failed WindowServer reads are not treated as proof of closure.

`tests/native_wm_close.m` exercises actual focus delivery with mocked AX/WindowServer results and no visible windows: close notification ordering, mouse/keyboard close, repeated fallback, new user/WM intent, live-window changes and failed reads. Its close assertion failed before the fix. `close_fallback_stays_local_until_an_explicit_selection` covers focus-first and scan-first delivery, same-workspace fallback and intentional cross-workspace selection. The live Glance close behavior and native macOS Spaces remain unverified pending user confirmation.

Verification: 55 headless Rust WM tests and the headless native close-focus fixture pass. The signed release was installed with a normal Barbar shutdown/restart; parent/helper PIDs 93976/93984 reported enabled with all 10 workspaces. The configuration hash and personal Aven PID 66476 were preserved. The immediately previous working Barbar build remains the rollback. Receipts: Aven checkout `.local/macos-glance-close/{before.log,after.log,barbar-build-retirement.json,barbar-install.json}`.

### Late focus observations and diagnostics — 11 December 2026

Nick reported another unexplained Glance workspace jump after the opening and closing fixes. Source review found a reproducible gap: any mouse click cleared the close guard, allowing a later scan of the same fallback window to reveal its workspace. Repeated observations of that same window now retain the guard; an actual change of focused window after input, app selection, Command-Tab/window cycling, or targeted WM focus command still supersedes it. The headless native regression fails on the previous implementation. This does not identify the user's unexplained event conclusively.

`barbar wm focus-trace` returns the most recent 64 focus/activation observations from the running helper. The bounded buffer is memory-only and resets when the helper restarts. It contains timestamps, sequence numbers, process/window IDs, event category, input-generation counters, pending focus, guard flags, and whether the observation changed workspace. It excludes titles, URLs, documents, workspace names, keystrokes and command text. No diagnostics are uploaded or written automatically. A whitelist/bounds test covers that contract. This diagnostic command does not change focus or layout.

Verification: all 56 headless Rust WM/trace tests and the headless native regression passed; scoped Rust formatting and signed release checks passed. Normal installation/restart yielded parent/helper 18187/18192 with 10 workspaces and unchanged configuration; Aven PID 66476 was preserved. The installed `focus-trace` read succeeded and exposed only the allowlisted metadata fields. Local evidence: Aven checkout `.local/macos-glance-focus-trace/`. Further unexplained live switches remain under investigation; no claim is made that this reproduced Nick’s exact last action.
