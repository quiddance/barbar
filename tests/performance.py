"""Profile a visible bar with 20 isolated, embedded Lua plugins. Stop Barbar first."""
import argparse
import ctypes
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import platform
import socket
import statistics
import struct
import subprocess
import tempfile
import time


def request(value):
    with socket.socket(socket.AF_UNIX) as stream:
        stream.settimeout(5)
        stream.connect(f"/tmp/barbar-{os.getuid()}/barbar.sock")
        stream.sendall(json.dumps(value).encode() + b"\n")
        with stream.makefile("rb") as response:
            result = json.loads(response.readline())
        if result.get("ok") is not True:
            raise RuntimeError(result)
        return result["data"]


proc = ctypes.CDLL("/usr/lib/libproc.dylib", use_errno=True)
system = ctypes.CDLL(None)
timebase = (ctypes.c_uint32 * 2)()
assert system.mach_timebase_info(timebase) == 0
# proc_pid_rusage time fields use Mach ticks, including on Apple Silicon.
seconds_per_tick = timebase[0] / timebase[1] / 1e9


def usage(pid):
    data = ctypes.create_string_buffer(160)  # rusage_info_v2: UUID + 18 uint64_t fields.
    if proc.proc_pid_rusage(pid, 2, data) != 0:
        raise OSError(ctypes.get_errno(), "proc_pid_rusage")
    values = struct.unpack_from("=16x18Q", data)
    return {
        "cpu": (values[0] + values[1]) * seconds_per_tick,
        "child_cpu": (values[10] + values[11]) * seconds_per_tick,
        "wakeups": values[3], "rss": values[6], "footprint": values[7],
    }


def measure(pid, seconds, updating):
    before = usage(pid)
    started = time.monotonic()
    samples, updates = [], 0
    while time.monotonic() - started < seconds:
        if updating:
            request({"command": "emit", "name": "performance.update", "data": {"value": updates % 100}})
            updates += 1
        samples.append(usage(pid))
        time.sleep(max(0, started + len(samples) / 10 - time.monotonic()))
    after = usage(pid)
    elapsed = time.monotonic() - started
    return {
        "seconds": round(elapsed, 3), "events": updates,
        "cpu_percent_one_core": round(100 * (after["cpu"] - before["cpu"]) / elapsed, 3),
        "child_cpu_ms": round(1000 * (after["child_cpu"] - before["child_cpu"]), 3),
        "interrupt_wakeups_per_second": round((after["wakeups"] - before["wakeups"]) / elapsed, 2),
        "resident_mib_median": round(statistics.median(s["rss"] for s in samples) / 2**20, 2),
        "footprint_mib_median": round(statistics.median(s["footprint"] for s in samples) / 2**20, 2),
        "footprint_mib_peak_sampled": round(max(s["footprint"] for s in samples) / 2**20, 2),
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--binary", type=Path, default=Path(__file__).resolve().parents[1] / "target/release/barbar")
    parser.add_argument("--seconds", type=int, default=30)
    args = parser.parse_args()
    assert 5 <= args.seconds <= 60
    try:
        request({"command": "query"})
    except (FileNotFoundError, ConnectionRefusedError):
        pass
    else:
        raise RuntimeError("Stop the running Barbar instance before profiling")
    binary = args.binary.resolve()
    report = {"recorded_at_utc": datetime.now(timezone.utc).isoformat(), "platform": platform.platform(),
              "binary_sha256": hashlib.sha256(binary.read_bytes()).hexdigest(),
              "scenario": "Visible 32pt bar, 20 Lua VMs in one process, 20 fixed-width SF Symbol items; idle then 10 events/sec updating all items"}
    with tempfile.TemporaryDirectory(prefix="barbar-performance-") as directory, tempfile.TemporaryFile(mode="w+") as log:
        work = Path(directory)
        (work / "plugin.lua").write_text("""
bar.add({name=bar.name, position=bar.settings.position, width=68, icon='symbol:'..bar.settings.symbol, label='0%'})
bar.on('performance.update', function(event) bar.set(bar.name,{label=event.value..'%'}) end)
""")
        symbols = ["cpu", "memorychip", "internaldrive", "wifi", "keyboard", "calendar", "clock"]
        config = work / "barbar.toml"
        config.write_text("auto_reload=false\n[bar]\nheight=32\n" + "".join(
            f"[[plugins]]\nname='item{n}'\nsource='plugin.lua'\n[plugins.settings]\nposition='{'left' if n < 10 else 'right'}'\nsymbol='{symbols[n % len(symbols)]}'\n" for n in range(20)))
        daemon = subprocess.Popen([str(binary), "--config", str(config)], stdout=log, stderr=log)
        try:
            deadline = time.monotonic() + 10
            while True:
                if daemon.poll() is not None:
                    log.seek(0)
                    raise RuntimeError(log.read())
                try:
                    if len(request({"command": "query"})["items"]) == 20:
                        break
                except (OSError, ValueError):
                    pass
                assert time.monotonic() < deadline, "startup timed out"
                time.sleep(.02)
            time.sleep(3)
            report["idle"] = measure(daemon.pid, args.seconds, False)
            report["updates"] = measure(daemon.pid, args.seconds, True)
            expected = f'{(report["updates"]["events"] - 1) % 100}%'
            assert {i["label"] for i in request({"command": "query"})["items"]} == {expected}, "plugins fell behind"
        finally:
            daemon.terminate()
            try:
                daemon.wait(timeout=5)
            except subprocess.TimeoutExpired:
                daemon.kill()
                daemon.wait(timeout=5)
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    main()
