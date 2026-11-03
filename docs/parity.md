# SketchyBar feature inventory and parity

Research date: 2026-11-03. The reference is SketchyBar's public repository and its official configuration docs. No upstream implementation has been copied into Barbar.

Sources inspected:

- [SketchyBar repository and feature list](https://github.com/FelixKratz/SketchyBar)
- [`bar_manager.h`: windows, displays, item lifecycle, animation, notification handlers](https://github.com/FelixKratz/SketchyBar/blob/master/src/bar_manager.h)
- [`event.h`: native event inventory](https://github.com/FelixKratz/SketchyBar/blob/master/src/event.h)
- [Item properties](https://felixkratz.github.io/SketchyBar/config/items)
- [Special components](https://felixkratz.github.io/SketchyBar/config/components)
- [Events and scripting](https://felixkratz.github.io/SketchyBar/config/events)
- [AeroSpace guide and socket/subscription docs](https://nikitabobko.github.io/AeroSpace/guide)
- [AeroSpace commands and JSON interpolation](https://nikitabobko.github.io/AeroSpace/commands)

“Implemented” means there is a working path in this repository; it does not mean all of SketchyBar's associated properties or compatibility flags exist. Nothing here provides SketchyBar CLI/config compatibility.

| Capability | Barbar status | Remaining work |
| --- | --- | --- |
| Native top/bottom bar, dimensions, margin, colors, rounded corners | Implemented | Blur, shadows, borders, notch-specific styling, visibility policies |
| Multiple displays, per-item association, monitor changes | Implemented | Physical multi-monitor/hotplug QA; per-display bar settings |
| All Spaces/fullscreen | Public AppKit panel behavior implemented | Validate Mission Control/fullscreen edge cases |
| Left/center/right and notch-side placement | Implemented | More overflow policies and independent icon/label geometry |
| Dynamic add/set/remove and query | Implemented through Lua and JSON IPC | Sorting/moving, regex selectors, bulk transactions, per-property animations |
| Text and native app icons | Implemented | Arbitrary images, media artwork, image masks, scrolling text, independent icon/label styles |
| Graphs | Implemented, bounded 256 samples | Fill styles, configurable history lengths, graph decorations |
| Sliders | Implemented, emits values while dragging | Rich slider styles and native value-control accessibility semantics |
| Brackets/group backgrounds | Implemented with explicit member names | Regex members and all background properties |
| Popup menus | Native right-click menus and selection events | Nested/custom-layout popups, inline controls and item anchoring |
| Animations | Native content crossfades, respects Reduce Motion | SketchyBar-style per-property interpolation, easing, queues, duration controls |
| Mouse click/hover/exit/scroll/drag | Implemented | Modifier naming conveniences and richer drag payloads |
| Front app, Space, display, sleep/wake notifications | Implemented | Window lifecycle/title detectors independent of WM |
| System power, audio, brightness, Wi-Fi, media events | Battery polling only | Native IOKit, CoreAudio, brightness, network, media detectors |
| Distributed notification subscriptions | Not implemented | Generic native notification bridge for Lua |
| Mission Control Space components | Active-space change event only | Native space enumeration/association and app occupancy component |
| macOS menu-bar aliases | Not implemented | Modern capture API, permissions, forwarding interaction; keep capture isolated |
| Event scripts/custom triggers/timers | Embedded Lua implemented | Shell-script adapter and compatibility environment, only if needed |
| Config reload | Validates TOML/files/Lua syntax before replacement | File watching and runtime initialization rollback |
| AeroSpace official plugin | Implemented separately from core | Stream branch verified by mocks; installed CLI lacks `subscribe`; live click/multi-monitor QA |
| Async sensors/detectors | Independent tasks, bounded queues/commands, reconnecting streams | More native built-in sensors and profiling |
| Packaging | CLI install and ad-hoc signed `.app` target | Notarization, release artifacts, Homebrew formula, login service |

## Next milestones

1. Complete the replacement-critical macOS integrations: native sensors, display/fullscreen validation, screen-space policy, reliable overflow, item styling and interactions.
2. Complete advanced components: full popups, per-property animation, image handling, Mission Control spaces, and menu-bar aliases using current macOS APIs.
3. Establish equivalent-config performance baselines before describing the core as faster. Measure idle wakeups, resident memory, command count, update latency, burst handling, and redraw time on physical hardware.
4. Stabilize the Lua/config schemas, add release packaging, and validate upgrades and plugin failure recovery.
