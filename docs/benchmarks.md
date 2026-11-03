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
