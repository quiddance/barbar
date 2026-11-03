# SketchyBar feature parity

The reference inventory was recorded on 2026-11-03 from SketchyBar's public repository and official configuration docs. The table tracks Barbar's code and the checks still needed on supported Macs. Barbar has its own CLI and config syntax. No upstream implementation has been copied into Barbar.

## Reference sources

- [SketchyBar repository and feature list](https://github.com/FelixKratz/SketchyBar)
- [`bar_manager.h`: windows, displays, items, animation, and notifications](https://github.com/FelixKratz/SketchyBar/blob/master/src/bar_manager.h)
- [`event.h`: native events](https://github.com/FelixKratz/SketchyBar/blob/master/src/event.h)
- [Item properties](https://felixkratz.github.io/SketchyBar/config/items)
- [Special components](https://felixkratz.github.io/SketchyBar/config/components)
- [Events and scripting](https://felixkratz.github.io/SketchyBar/config/events)
- [AeroSpace guide](https://nikitabobko.github.io/AeroSpace/guide)
- [AeroSpace commands and JSON interpolation](https://nikitabobko.github.io/AeroSpace/commands)

## Current coverage

Here, "implemented" means a code path exists. It does not imply that every related SketchyBar property or compatibility flag exists. The remaining-work column separates missing behavior from checks that still need hardware or user interaction.

| Capability | Barbar status | Remaining work |
| --- | --- | --- |
| Native top/bottom bar, dimensions, colors, rounded corners | Implemented, including blur, shadows, borders, and fullscreen visibility setting | More visibility policies and notch-specific styling |
| Multiple displays and per-item association | Implemented, including per-display bar overrides | Physical multi-monitor and hotplug checks; display indexes are not persistent IDs |
| All Spaces and fullscreen | Hidden in fullscreen by default; native fullscreen enter/exit and popup dismissal checked on macOS; bar and popups sit below the native menu bar | Mission Control and multi-display fullscreen need manual checks |
| Left/center/right and notch-side placement | Implemented, with shrink/hide overflow and separate icon/label styles | Check crowded layouts on notched and small displays |
| Item add/set/remove/query | Implemented through Lua and JSON IPC, with regex selectors, move/sort, and atomic batches | Broader interaction testing; no SketchyBar syntax compatibility |
| Text, icons, and images | Native app icons, local images, media artwork, clipping, and scrolling text implemented | Check image scaling and text scrolling across display scales |
| Graphs | Configurable history of 2..4096 samples, color, fill, and line width | Additional decorations and styles |
| Sliders | Drag values, accessible value/min/max, and increment/decrement actions implemented | VoiceOver and device-specific interaction checks |
| Brackets | Shared backgrounds with explicit names or regex members | More layout and styling checks |
| Popup menus and panels | Nested native menus and anchored panels containing items, graphs, or sliders | Dismissal behavior and multi-display/fullscreen checks |
| Animations | Content crossfades and numeric/color interpolation, easing, queues, completion events; honors Reduce Motion | Broader visual checks and any additional property coverage |
| Mouse input | Click, hover, exit, scroll, generic/slider drag, and modifier names exposed in SDK | Broader interaction and assistive technology checks |
| Front app, Space, display, sleep/wake events | Implemented | Physical sleep/wake and hotplug checks |
| Window lifecycle and title detection | Accessibility observers and window metadata implemented independently of a WM | Permission recovery and app-specific notification behavior |
| Power, audio, network, Wi-Fi | Native detectors implemented; battery and volume plugins bundled | Audio device changes, SSID access restrictions, and hardware checks |
| Official system widgets | CPU, memory, disc/disk, Wi-Fi, Bluetooth, input source, time/date, battery, volume, and media | Native CPU/memory/disc/input values checked on Apple Silicon; consent/recovery and more device checks remain |
| Wi-Fi/Bluetooth interactions | Async hover discovery and power toggles, guarded late results, click to settings; paired devices and nearby BLE advertisements | Real radio-off transitions and permission grant/recovery not exercised; Bluetooth control uses optional private APIs |
| Shared themes | XDG themes directory, inherited appearance defaults, palette tokens, alpha references, default/light themes | User-specific themes and more display/contrast testing |
| Brightness and media | Optional DisplayServices and MediaRemote integrations; Music/Spotify media fallbacks | Recheck private APIs on macOS releases and handle unavailable data |
| Distributed notifications | Generic Lua/config subscriptions implemented | Check notification payloads for each integration |
| Mission Control Spaces | Enumeration, visibility, display association, and optional app occupancy implemented | Uses private SkyLight APIs; no native Space-switch action; hardware/version checks remain |
| Menu-bar aliases | ScreenCaptureKit capture and permission-gated click forwarding implemented | Screen Recording/Accessibility flows and owner/title matching need live checks |
| Scripts, triggers, and timers | Embedded Lua plus a command plugin for scripts and line streams | Broader shell-plugin compatibility only if needed |
| Config/plugin/theme reload | XDG config/plugins/themes, Lua helper imports, atomic-save/symlink watches, staged replacement VMs, rollback on errors | Local Lua state restarts; initialization's external side effects cannot be rolled back; other platforms need explicit reload |
| AeroSpace plugin | Workspace apps, focus, display mapping, click-to-switch, stream probe, hooks, and reconciliation timer | Stream path has mocks; live version, click, and multi-monitor checks remain |
| Async commands and detectors | Independent plugin tasks, bounded queues/output, process cleanup, and stream reconnection implemented | Real-workload profiling and failure recovery checks |
| Packaging and login startup | CLI install, app target, Homebrew formula, launchd commands, and arm64/x86_64 CI archive builds configured | Validate published artifacts and upgrades; Developer ID/notarization needs release credentials |
| Performance comparison | Repeatable hidden-bar CPU/memory/CLI benchmark and [recorded baseline](benchmarks.md) | Baseline uses more RAM; visible/plugin workloads still need equivalent-config measurements |

## Next checks

1. Exercise the native integrations on physical Macs: multiple displays, hotplug, fullscreen, sleep/wake, audio device changes, crowded layouts, and assistive technology.
2. Check permission denial and recovery for windows and aliases. Verify graceful failure when private Space, brightness, or media APIs are unavailable.
3. Measure equivalent visible configurations before making performance claims. Include idle wakeups, resident memory, subprocess count, update latency, burst handling, and redraw time.
4. Validate app archives, signing, login startup, upgrades, and plugin failure recovery. Keep the config and Lua schemas stable enough for users to maintain their own setups.
