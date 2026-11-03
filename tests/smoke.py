"""Exercise the actual daemon, IPC, and reload lifecycle. Run after cargo build."""
import json
from pathlib import Path
import signal
import subprocess
import tempfile
import time

binary = Path(__file__).resolve().parents[1] / "target/debug/barbar"


def cli(*args, ok=True):
    result = subprocess.run([str(binary), *args], capture_output=True, text=True, timeout=15)
    assert (result.returncode == 0) == ok, (args, result.stdout, result.stderr)
    return json.loads(result.stdout) if ok else result.stderr


with tempfile.TemporaryDirectory(prefix="barbar-test-") as directory:
    config = Path(directory) / "barbar.toml"
    script = Path(directory) / "sensor.lua"
    script.write_text("""
bar.add({name='sensor', label='ready'})
bar.on('test', function(e) bar.set('sensor', {label=e.text}) end)
""")
    valid = """
[[items]]
name='base'
label='original'
[[plugins]]
name='sensor'
source='sensor.lua'
"""
    config.write_text(valid)
    log = tempfile.TemporaryFile(mode="w+")
    daemon = subprocess.Popen([str(binary), "-c", str(config), "run", "--headless"], stdout=log, stderr=log)
    try:
        deadline = time.monotonic() + 5
        while True:
            assert daemon.poll() is None, "daemon exited"
            result = subprocess.run([str(binary), "query"], capture_output=True, text=True)
            if result.returncode == 0 and len(json.loads(result.stdout)["items"]) == 2:
                break
            assert time.monotonic() < deadline, "startup timed out"
            time.sleep(0.02)
        cli("-c", str(config), "run", "--headless", ok=False)
        cli("set", "base", '{"label":"updated"}')
        cli("set", "base", '{"label":"lost","width":-1}', ok=False)
        assert cli("query")["items"][0]["label"] == "updated"
        cli("emit", "test", '{"text":"event received"}')
        time.sleep(0.05)
        assert cli("query")["items"][1]["label"] == "event received"
        config.write_text("[bar]\nheight=-1")
        cli("reload", ok=False)
        assert cli("query")["items"][0]["label"] == "updated"
        config.write_text(valid)
        script.write_text("syntax ? error")
        cli("reload", ok=False)
        assert cli("query")["items"][1]["label"] == "event received"
        script.write_text("bar.add({name='sensor', label='reloaded'})")
        cli("reload")
        deadline = time.monotonic() + 2
        while True:
            items = cli("query")["items"]
            if len(items) == 2 and items[1]["label"] == "reloaded":
                break
            assert time.monotonic() < deadline
            time.sleep(0.01)
        assert items[0]["label"] == "original"
        cli("add", '{"name":"graph","kind":"graph"}')
        cli("push", "graph", "0.5")
        assert cli("query")["items"][-1]["samples"] == [0.5]
        cli("remove", "graph")
        cli("quit")
        daemon.wait(timeout=5)
        print("Smoke checks passed: startup, singleton, IPC, events, validation, reload, graph, shutdown")
    finally:
        if daemon.poll() is None:
            daemon.send_signal(signal.SIGTERM)
        daemon.wait(timeout=5)
        log.seek(0)
        output = log.read()
        assert daemon.returncode == 0, output
        log.close()
