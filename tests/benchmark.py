"""Compare hidden bars with identical static items; never touch a user's SketchyBar instance."""
import argparse
from datetime import datetime, timezone
import json
import hashlib
import os
from pathlib import Path
import platform
import shutil
import subprocess
import tempfile
import time


def cpu_seconds(value):
    days = 0
    if "-" in value:
        days, value = value.split("-", 1)
    return int(days) * 86400 + sum(float(part) * 60**index for index, part in enumerate(reversed(value.split(":"))))


def metrics(pid):
    values = subprocess.check_output(["/bin/ps", "-p", str(pid), "-o", "time=", "-o", "rss="], text=True).split()
    return cpu_seconds(values[0]), int(values[1])


def command(argv):
    result = subprocess.run(argv, capture_output=True, text=True, timeout=10)
    if result.returncode:
        raise RuntimeError((argv, result.stderr))
    return result.stdout


def measure(binary, config, engine, idle, updates, env):
    with tempfile.TemporaryFile(mode="w+") as log:
        args = [str(binary), "--config", str(config)]
        daemon = subprocess.Popen(args, env=env, stdout=log, stderr=log)
        try:
            deadline = time.monotonic() + 10
            while True:
                if daemon.poll() is not None:
                    log.seek(0)
                    raise RuntimeError(log.read())
                try:
                    data = json.loads(command([str(binary), "query"] if engine == "barbar" else [str(binary), "--query", "item19"]))
                    if (len(data["items"]) == 20 if engine == "barbar" else "label" in data):
                        break
                except (RuntimeError, ValueError, KeyError):
                    pass
                if time.monotonic() >= deadline:
                    raise RuntimeError("daemon did not become ready")
                time.sleep(0.02)
            time.sleep(1)
            before, _ = metrics(daemon.pid)
            started = time.monotonic()
            time.sleep(idle)
            after, rss = metrics(daemon.pid)
            elapsed = time.monotonic() - started
            latencies = []
            for n in range(updates):
                args = [str(binary), "set", "item0", json.dumps({"label":str(n + 1)})] if engine == "barbar" else [str(binary), "--set", "item0", f"label={n + 1}"]
                started = time.perf_counter()
                command(args)
                latencies.append((time.perf_counter() - started) * 1000)
            latencies.sort()
            updated_cpu, updated_rss = metrics(daemon.pid)
            return {"idle_seconds":round(elapsed, 3), "idle_cpu_percent":round(100 * (after - before) / elapsed, 3),
                    "resident_kib":rss, "resident_after_updates_kib":updated_rss, "daemon_update_cpu_ms":round(1000 * (updated_cpu - after), 3),
                    "binary_sha256":hashlib.sha256(binary.read_bytes()).hexdigest(), "updates":updates, "cli_update_median_ms":round(latencies[len(latencies)//2], 3),
                    "cli_update_p95_ms":round(latencies[min(len(latencies)-1, int(len(latencies)*0.95))], 3)}
        finally:
            if daemon.poll() is None:
                daemon.terminate()
                try:
                    daemon.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    daemon.kill()
                    daemon.wait(timeout=5)


def main():
    assert cpu_seconds("1:02.50") == 62.5
    assert cpu_seconds("1-01:02:03") == 90123
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--barbar", type=Path, default=Path(__file__).resolve().parents[1] / "target/release/barbar")
    parser.add_argument("--sketchybar", type=Path, default=shutil.which("sketchybar"))
    parser.add_argument("--idle-seconds", type=float, default=5)
    parser.add_argument("--updates", type=int, default=100)
    args = parser.parse_args()
    assert 1 <= args.idle_seconds <= 60 and 1 <= args.updates <= 10000
    assert platform.system() == "Darwin", "native benchmark requires macOS"
    binary = args.barbar.resolve()
    existing = subprocess.run([str(binary), "query"], capture_output=True, text=True, timeout=5)
    assert existing.returncode != 0, "Stop the running Barbar instance before benchmarking"
    report = {"recorded_at_utc":datetime.now(timezone.utc).isoformat(), "platform":platform.platform(), "architecture":platform.machine(),
              "scenario":"20 static items, hidden native bars, no plugins; sequential one-shot CLI updates", "engines":{}}
    with tempfile.TemporaryDirectory(prefix="barbar-benchmark-") as directory:
        work = Path(directory)
        config = work / "barbar.toml"
        config.write_text("[bar]\nhidden=true\n" + "".join(f"[[items]]\nname='item{n}'\nlabel='0'\nwidth=40\n" for n in range(20)))
        env = dict(os.environ)
        report["engines"]["barbar"] = {"version":command([str(binary), "--version"]).strip(), **measure(binary, config, "barbar", args.idle_seconds, args.updates, env)}
        if args.sketchybar:
            # SketchyBar namespaces its IPC by executable basename; this isolates the benchmark.
            reference = work / ("sketchybar_bench_" + work.name.rsplit("-", 1)[-1])
            shutil.copy2(args.sketchybar, reference)
            env["BENCHMARK_BAR"] = str(reference)
            config = work / "sketchybarrc"
            config.write_text('#!/bin/sh\n"$BENCHMARK_BAR" --bar hidden=on\n' + "".join(f'"$BENCHMARK_BAR" --add item item{n} left --set item{n} label=0 width=40\n' for n in range(20)))
            config.chmod(0o700)
            report["engines"]["sketchybar"] = {"version":command([str(reference), "--version"]).strip(), **measure(reference, config, "sketchybar", args.idle_seconds, args.updates, env)}
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    main()
