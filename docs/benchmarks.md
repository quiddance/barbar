# Baseline measurements

[Raw report, 2026-11-03](benchmarks/2026-11-03-arm64.json) records the platform, scenario, binary hashes, and results. Run `make build` followed by `python3 tests/benchmark.py` to reproduce it. Stop Barbar first. The script copies the installed SketchyBar executable under a distinct name to isolate its IPC from any existing instance.

Measured on one Apple Silicon Mac running macOS 26.5, with 20 static items, hidden native bars, no plugins, a five-second idle window, and 100 sequential one-shot CLI updates:

| Measurement | Barbar 0.1.0 | SketchyBar 2.23.0 |
| --- | ---: | ---: |
| Resident memory | 38.6 MiB | 25.9 MiB |
| Idle CPU, average of one core | Below sampling precision | Below sampling precision |
| CLI update, median | 5.626 ms | 4.946 ms |
| CLI update, p95 | 6.550 ms | 7.132 ms |
| Daemon CPU for 100 updates | 40 ms | 10 ms |

This baseline does **not** establish an overall performance advantage for Barbar. Resident memory and median CLI latency are higher here; p95 latency is lower in this run. Earlier local runs also showed higher resident memory; timing varied with the host workload. CPU accounting has approximately 10ms precision. Zero measured CPU means below that precision, rather than zero instructions or wakeups.

These are end-to-end CLI process timings, including process startup and IPC, and do not measure the in-process Lua update path. Hidden bars do not measure visible rendering, window-manager bursts, hover scanning, or equivalent plugin configurations. Native metrics avoid recurring shell processes, but their relative benefit still needs a matched workload measurement. Further profiling should focus on snapshot copying/serialization, layout work, framework loading, and the cost of real plugins before making performance claims.

## Visible Lua and renderer measurements, 2026-11-04

[Raw report](benchmarks/2026-11-04-renderer-arm64.json). Reproduce with `make build`, stop the normal bar, then run `python3 tests/performance.py --seconds 20`. The test shows 20 SF Symbol items driven by 20 isolated Lua VMs in one process. After three seconds of warmup, it measures 20 seconds of static idle followed by 20 seconds of ten events per second, each updating all 20 items (200 item mutations per second). No hardware is sampled or changed, and no command subprocesses are used.

| Measurement | Before | Renderer caches |
| --- | ---: | ---: |
| Static idle CPU, % of one core | 0.024 | 0.002 |
| Update CPU, % of one core | 2.925 | 2.414 |
| Update interrupt wakeups/sec | 16.39 | 16.34 |
| Update resident memory, median | 61.19 MiB | 60.55 MiB |
| Update physical footprint, median | 222.17 MiB | 221.55 MiB |
| Child CPU during updates | 0 ms | 0 ms |

The retained changes cache text attributes and configured symbols, bound image-cache growth, measure each item width once per layout pass, and skip overflow measurement for text without scrolling enabled. Update CPU was about 17% lower in this run. Static idle CPU was very low in both versions; the difference at that level should not be treated as a useful speedup. Total memory was essentially unchanged.

The running default plugin configuration separately averaged 0.93% of one core over 30 seconds before these changes. That includes native CPU/memory sensors and plugin updates, unlike the static-idle fixture. Its resident memory was about 74 MiB. Native profiling attributed most of its roughly 223 MiB physical footprint to graphics allocations, with about 8.4 MiB of allocated malloc data across Rust, Lua, and native code. Per-plugin Lua states are not separate processes, and their 16 MiB limits do not reserve 16 MiB each.

Two additional experiments were rejected: disabling automatic whole-bar fades did not materially reduce the graphics footprint, and removing the view's backing layer increased measured CPU and memory. The default fades and rendering path are retained. These are short runs on one Mac, not proof of long-term memory stability or an overall advantage over SketchyBar. Physical footprint includes attributed graphics memory that RSS omits; inspect both when profiling.

After installing the cache build, a separate 30-second read-only measurement of the user's visible configuration recorded **0.674% daemon CPU**, plus **143.741 ms of child CPU** (about 0.479% of one core, for about 1.15% combined). Resident memory was 72.66 MiB and median physical footprint 220.58 MiB. This confirms modest CPU use with the actual plugins; it is not a controlled memory comparison across restarts, and parallel settings work could generate UI events.
