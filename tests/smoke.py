"""Exercise the actual daemon, IPC, and reload lifecycle. Run after cargo build."""
import json
import os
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
bar.on('bluetooth.probe', function()
    local value=bar.sample('bluetooth','status')
    assert(type(value.can_toggle)=='boolean')
    assert(type(value.powered)=='boolean' or value.permission=='bluetooth')
    bar.set('sensor',{label='Bluetooth helper ready'})
end)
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
        cli("emit", "bluetooth.probe")
        deadline = time.monotonic() + 10
        while cli("query")["items"][1]["label"] != "Bluetooth helper ready":
            assert time.monotonic() < deadline, "Bluetooth helper did not return to the daemon"
            time.sleep(0.03)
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
        script.write_text("bar.add({name='sensor',label='broken'}); bar.on('init', function() error('broken initialization') end)")
        cli("reload", ok=False)
        assert cli("query")["items"][1]["label"] == "event received"
        cli("emit", "test", '{"text":"old plugin survives"}')
        time.sleep(0.05)
        assert cli("query")["items"][1]["label"] == "old plugin survives"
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
        cli("batch", '[{"command":"set","item":"base","patch":{"label":"atomic"}},{"command":"move","item":"sensor","index":1}]')
        assert cli("query")["items"][0]["name"] == "sensor"
        cli("batch", '[{"command":"set","item":"base","patch":{"label":"lost"}},{"command":"set","item":"missing","patch":{}}]', ok=False)
        assert cli("query")["items"][1]["label"] == "atomic"
        cli("configure", '{"border_width":1,"blur":true}')
        cli("animate", "base", '{"opacity":0.5}', "--duration", "100")
        assert cli("query")["items"][1]["opacity"] == 0.5
        config.write_text("auto_reload=true\n" + valid)
        cli("reload")
        script.write_text("bar.add({name='sensor',label='auto reloaded'})")
        deadline = time.monotonic() + 5
        while True:
            items = cli("query")["items"]
            if len(items) == 2 and items[1]["label"] == "auto reloaded":
                break
            assert time.monotonic() < deadline, "file watch did not reload plugin"
            time.sleep(0.02)
        script.write_text("bar.add({name='sensor',label='manual reload'})")
        cli("reload")
        script.write_text("bar.add({name='sensor',label='auto reloaded'})")
        deadline = time.monotonic() + 5
        while cli("query")["items"][1]["label"] != "auto reloaded":
            assert time.monotonic() < deadline, "manual reload left a stale automatic-reload fingerprint"
            time.sleep(0.03)
        plugins = Path(directory) / "plugins"
        plugins.mkdir()
        helper = plugins / "helper.lua"
        helper.write_text("return {label='module loaded'}")
        themes = Path(directory) / "themes"
        themes.mkdir()
        theme = themes / "custom.toml"
        theme.write_text("[palette]\naccent='#123456'\n")
        config.write_text("auto_reload=true\ntheme='custom'\n" + valid)
        script.write_text("local helper=require('helper'); bar.add({name='sensor',label=helper.label,color='@accent'})")
        def await_item(label, color):
            deadline = time.monotonic() + 5
            while True:
                data = cli("query")
                item = next(i for i in data["items"] if i["name"] == "sensor")
                if item["label"] == label and item["color"] == color:
                    return data
                assert time.monotonic() < deadline, (label, color, item)
                time.sleep(0.03)
        await_item("module loaded", "#123456")
        helper.write_text("return {label='module reloaded'}")
        await_item("module reloaded", "#123456")
        replacement = themes / "saved.toml"
        replacement.write_text("[palette]\naccent='#abcdef'\n")
        replacement.replace(theme)
        data = await_item("module reloaded", "#abcdef")
        assert data["bar"]["accent"] == "#abcdef"
        assert data["items"][0]["hover_color"] == data["theme"]["palette"]["hover"]
        helper.write_text("invalid ? Lua")
        cli("reload", ok=False)
        await_item("module reloaded", "#abcdef")
        helper.write_text("return {label='recovered'}")
        await_item("recovered", "#abcdef")
        theme.write_text("[palette]\naccent='@accent'\n")
        cli("reload", ok=False)
        await_item("recovered", "#abcdef")
        cli("quit")
        daemon.wait(timeout=5)
        print("Smoke checks passed: startup, IPC, atomic updates, plugin/module/theme reload, rollback, shutdown")
    finally:
        if daemon.poll() is None:
            daemon.send_signal(signal.SIGTERM)
        daemon.wait(timeout=5)
        log.seek(0)
        output = log.read()
        assert daemon.returncode == 0, output
        log.close()

with tempfile.TemporaryDirectory(prefix="barbar-xdg-") as directory:
    root = Path(directory) / "barbar"
    (root / "plugins").mkdir(parents=True)
    custom = root / "plugins/cpu.lua"
    custom.write_text("-- preserve my custom plugin\n")
    result = subprocess.run([str(binary), "check"], env={**os.environ, "XDG_CONFIG_HOME":directory}, capture_output=True, text=True, timeout=10)
    assert result.returncode == 0, result.stderr
    assert (root / "barbar.toml").is_file()
    assert (root / "themes/default.toml").is_file()
    assert (root / "plugins/time.lua").is_file()
    assert custom.read_text() == "-- preserve my custom plugin\n"
    print("XDG first-run setup preserves existing plugins")
