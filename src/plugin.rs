use crate::{
    config::{self, Plugin},
    process,
    state::{Event, State},
};
use anyhow::{Context, Result};
use mlua::{Function, HookTriggers, Lua, LuaOptions, LuaSerdeExt, StdLib, Table, Value, VmState};
use std::{
    collections::HashMap,
    path::Path,
    sync::{
        Arc, Mutex,
        atomic::{AtomicU64, Ordering},
    },
    time::Duration,
};
use tokio::{
    sync::broadcast,
    task::JoinHandle,
    time::{MissedTickBehavior, timeout},
};

#[derive(Default)]
struct Tasks(Vec<JoinHandle<()>>);
impl Drop for Tasks {
    fn drop(&mut self) {
        for task in &self.0 {
            task.abort();
        }
    }
}

struct Resources {
    handlers: Arc<Mutex<HashMap<String, Vec<Function>>>>,
    tasks: Arc<Mutex<Tasks>>,
    jobs: Arc<Mutex<Tasks>>,
}

impl Drop for Resources {
    fn drop(&mut self) {
        // Lua functions reference their VM; clear them explicitly to break the cycle.
        self.handlers.lock().unwrap().clear();
        for task in self.tasks.lock().unwrap().0.drain(..) {
            task.abort();
        }
        for task in self.jobs.lock().unwrap().0.drain(..) {
            task.abort();
        }
    }
}

pub fn file_path(plugin: &Plugin, dir: &Path) -> Option<std::path::PathBuf> {
    if let Some(repo) = plugin.source.strip_prefix("github:") {
        return crate::plugin_manager::source_path(dir, repo).ok();
    }
    if let Some(name) = plugin.source.strip_prefix("builtin:") {
        return [
            dir.join("plugins").join(format!("{name}.lua")),
            dir.join("plugins").join(name).join("init.lua"),
        ]
        .into_iter()
        .find(|p| p.is_file());
    }
    let path = dir.join(&plugin.source);
    if path.is_file() {
        Some(path)
    } else {
        Some(dir.join("plugins").join(&plugin.source))
    }
}

pub fn source(plugin: &Plugin, dir: &Path) -> Result<String> {
    if let Some(repo) = plugin.source.strip_prefix("github:") {
        return std::fs::read_to_string(crate::plugin_manager::source_path(dir, repo)?)
            .with_context(|| format!("reading GitHub plugin {repo}"));
    }
    if let Some(path) = file_path(plugin, dir) {
        return std::fs::read_to_string(path)
            .with_context(|| format!("reading plugin {}", plugin.name));
    }
    if let Some(name) = plugin.source.strip_prefix("builtin:") {
        return config::builtin(name)
            .map(str::to_owned)
            .context("unknown builtin plugin");
    }
    anyhow::bail!("plugin source not found: {}", plugin.source)
}

fn normalize_arrays(value: &mut serde_json::Value) {
    if let Some(map) = value.as_object_mut() {
        for (key, value) in map {
            if ["samples", "popup", "popup_items", "members", "children"].contains(&key.as_str())
                && value.as_object().is_some_and(|m| m.is_empty())
            {
                *value = serde_json::json!([]);
            }
            normalize_arrays(value);
        }
    } else if let Some(array) = value.as_array_mut() {
        for value in array {
            normalize_arrays(value);
        }
    }
}

pub async fn run(
    plugin: Plugin,
    source: String,
    state: State,
    mut ready: Option<
        tokio::sync::oneshot::Sender<std::result::Result<tokio::sync::oneshot::Sender<()>, String>>,
    >,
) -> Result<()> {
    let lua = Lua::new_with(
        StdLib::TABLE | StdLib::STRING | StdLib::MATH | StdLib::UTF8 | StdLib::OS,
        LuaOptions::default(),
    )?;
    lua.set_memory_limit(16 * 1024 * 1024)?;
    let os: Table = lua.globals().get("os")?;
    for key in [
        "execute",
        "exit",
        "remove",
        "rename",
        "setlocale",
        "tmpname",
    ] {
        os.set(key, Value::Nil)?;
    }
    let budget = Arc::new(AtomicU64::new(0));
    let hook_budget = budget.clone();
    lua.set_global_hook(
        HookTriggers::new().every_nth_instruction(10_000),
        move |_, _| {
            if hook_budget.fetch_add(10_000, Ordering::Relaxed) >= 1_000_000 {
                hook_budget.store(0, Ordering::Relaxed);
                return Err(mlua::Error::runtime("Lua instruction budget exceeded"));
            }
            Ok(VmState::Yield)
        },
    )?;

    let bar = lua.create_table()?;
    bar.set("name", plugin.name.clone())?;
    bar.set("theme", lua.to_value(&state.snapshot().theme)?)?;
    bar.set("calendar_app", state.snapshot().calendar_app)?;
    let mut roots = vec![plugin.config_dir.join("plugins")];
    if let Some(file) =
        file_path(&plugin, &plugin.config_dir).and_then(|p| p.parent().map(Path::to_path_buf))
    {
        roots.insert(0, file);
    }
    bar.set(
        "_module",
        lua.create_function(move |_, name: String| {
            if name.is_empty()
                || name.len() > 256
                || !name.split('.').all(|part| {
                    !part.is_empty() && part.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'_')
                })
            {
                return Err(mlua::Error::runtime("invalid module name"));
            }
            let relative = name.replace('.', "/");
            for root in &roots {
                for path in [
                    root.join(format!("{relative}.lua")),
                    root.join(&relative).join("init.lua"),
                ] {
                    if path.is_file() {
                        let data = std::fs::read(&path).map_err(mlua::Error::external)?;
                        if data.len() > 1024 * 1024 {
                            return Err(mlua::Error::runtime("module exceeds 1 MiB"));
                        }
                        return String::from_utf8(data).map_err(mlua::Error::external);
                    }
                }
            }
            if name == "radio" {
                return Ok(include_str!("../plugins/radio.lua").into());
            }
            Err(mlua::Error::runtime(format!(
                "module {name} not found under plugins/"
            )))
        })?,
    )?;
    bar.set(
        "config_dir",
        plugin.config_dir.to_string_lossy().to_string(),
    )?;
    bar.set("null", lua.null())?;
    bar.set(
        "encode",
        lua.create_function(|lua, value: Value| {
            let value: serde_json::Value = lua.from_value(value)?;
            serde_json::to_string(&value).map_err(mlua::Error::external)
        })?,
    )?;
    let handlers: Arc<Mutex<HashMap<String, Vec<Function>>>> = Arc::default();
    let tasks = Arc::new(Mutex::new(Tasks::default()));
    let jobs = Arc::new(Mutex::new(Tasks::default()));
    let _resources = Resources {
        handlers: handlers.clone(),
        tasks: tasks.clone(),
        jobs: jobs.clone(),
    };
    bar.set(
        "async",
        lua.create_function(move |_, callback: Function| {
            let mut jobs = jobs.lock().unwrap();
            jobs.0.retain(|task| !task.is_finished());
            if jobs.0.len() >= 32 {
                return Err(mlua::Error::runtime("async job limit reached"));
            }
            jobs.0.push(tokio::spawn(async move {
                let result = timeout(Duration::from_secs(15), callback.call_async::<()>(())).await;
                if !matches!(result, Ok(Ok(()))) {
                    eprintln!("plugin async job: {result:?}");
                }
            }));
            Ok(())
        })?,
    )?;
    bar.set(
        "sample",
        lua.create_async_function(
            |lua, (kind, argument): (String, Option<String>)| async move {
                let value = crate::native::sample(kind, argument.unwrap_or_default())
                    .await
                    .map_err(mlua::Error::external)?;
                lua.to_value_with(
                    &value,
                    mlua::SerializeOptions::new()
                        .serialize_none_to_null(false)
                        .serialize_unit_to_null(false),
                )
            },
        )?,
    )?;
    bar.set(
        "set_radio_power",
        lua.create_async_function(|lua, (kind, enabled): (String, Value)| async move {
            let Value::Boolean(enabled) = enabled else {
                return Err(mlua::Error::runtime("enabled must be a boolean"));
            };
            let value = crate::native::set_radio_power(kind, enabled)
                .await
                .map_err(mlua::Error::external)?;
            lua.to_value_with(
                &value,
                mlua::SerializeOptions::new()
                    .serialize_none_to_null(false)
                    .serialize_unit_to_null(false),
            )
        })?,
    )?;
    bar.set(
        "sleep",
        lua.create_async_function(|_, milliseconds: u64| async move {
            if milliseconds > 60_000 {
                return Err(mlua::Error::runtime("sleep must be 0..60000ms"));
            }
            tokio::time::sleep(Duration::from_millis(milliseconds)).await;
            Ok(())
        })?,
    )?;
    bar.set(
        "open_settings",
        lua.create_async_function(|_, name: String| async move {
            let url = match name.as_str() {
                "wifi" => "x-apple.systempreferences:com.apple.wifi-settings-extension",
                "bluetooth" => "x-apple.systempreferences:com.apple.BluetoothSettings",
                _ => return Err(mlua::Error::runtime("unknown settings page")),
            };
            process::exec(vec!["/usr/bin/open".into(), url.into()], 3000)
                .await
                .map(|_| ())
                .map_err(mlua::Error::external)
        })?,
    )?;
    bar.set(
        "open_app",
        lua.create_async_function(|_, name: String| async move {
            if name.is_empty() || name.len() > 256 || name.contains('\0') {
                return Err(mlua::Error::runtime("invalid app"));
            }
            let flag = if name.contains('.') && !name.ends_with(".app") && !name.contains('/') {
                "-b"
            } else {
                "-a"
            };
            process::exec(vec!["/usr/bin/open".into(), flag.into(), name], 3000)
                .await
                .map(|_| ())
                .map_err(mlua::Error::external)
        })?,
    )?;
    let h = handlers.clone();
    let subscriptions = state.clone();
    bar.set(
        "on",
        lua.create_function(move |_, (event, callback): (String, Function)| {
            if let Some(name) = event.strip_suffix(".changed")
                && config::DETECTORS.contains(&name)
            {
                subscriptions
                    .enable_detector(name)
                    .map_err(mlua::Error::external)?;
            }
            let mut h = h.lock().unwrap();
            if h.values().map(Vec::len).sum::<usize>() >= 128 {
                return Err(mlua::Error::runtime("subscription limit reached"));
            }
            h.entry(event).or_default().push(callback);
            Ok(())
        })?,
    )?;
    let s = state.clone();
    bar.set(
        "add",
        lua.create_function(move |lua, value: Value| {
            let mut value: serde_json::Value = lua.from_value(value)?;
            normalize_arrays(&mut value);
            s.add_value(value).map_err(mlua::Error::external)
        })?,
    )?;
    let s = state.clone();
    bar.set(
        "set",
        lua.create_function(move |lua, (name, patch): (String, Value)| {
            let mut patch = match &patch {
                Value::Table(t) if t.is_empty() => serde_json::json!({}),
                _ => lua.from_value(patch)?,
            };
            normalize_arrays(&mut patch);
            s.set(&name, patch).map_err(mlua::Error::external)
        })?,
    )?;
    let s = state.clone();
    bar.set(
        "remove",
        lua.create_function(move |_, name: String| s.remove(&name).map_err(mlua::Error::external))?,
    )?;
    let s = state.clone();
    bar.set(
        "push",
        lua.create_function(move |_, (name, value): (String, f64)| {
            s.push(&name, value).map_err(mlua::Error::external)
        })?,
    )?;
    let s = state.clone();
    bar.set(
        "configure",
        lua.create_function(move |lua, patch: Value| {
            s.configure(lua.from_value(patch)?)
                .map_err(mlua::Error::external)
        })?,
    )?;
    let s = state.clone();
    bar.set(
        "animate",
        lua.create_function(
            move |lua,
                  (name, patch, duration, easing, queue): (
                String,
                Value,
                Option<u64>,
                Option<String>,
                Option<bool>,
            )| {
                s.animate(
                    &name,
                    lua.from_value(patch)?,
                    duration.unwrap_or(200),
                    easing.unwrap_or_else(|| "ease_in_out".into()),
                    queue.unwrap_or(false),
                )
                .map_err(mlua::Error::external)
            },
        )?,
    )?;
    let s = state.clone();
    bar.set(
        "move",
        lua.create_function(move |_, (name, index): (String, usize)| {
            s.move_item(&name, index).map_err(mlua::Error::external)
        })?,
    )?;
    let s = state.clone();
    bar.set(
        "sort",
        lua.create_function(move |_, names: Vec<String>| {
            s.sort(names).map_err(mlua::Error::external)
        })?,
    )?;
    let s = state.clone();
    bar.set(
        "batch",
        lua.create_function(move |lua, operations: Value| {
            let mut value: serde_json::Value = lua.from_value(operations)?;
            normalize_arrays(&mut value);
            let operations = if value.as_object().is_some_and(|m| m.is_empty()) {
                vec![]
            } else {
                serde_json::from_value(value).map_err(mlua::Error::external)?
            };
            s.batch(operations).map_err(mlua::Error::external)
        })?,
    )?;
    let s = state.clone();
    bar.set(
        "sensor",
        lua.create_function(move |lua, name: String| {
            s.enable_detector(&name).map_err(mlua::Error::external)?;
            match s.sensor(&name) {
                Some(value) => lua.to_value_with(
                    &value,
                    mlua::SerializeOptions::new()
                        .serialize_none_to_null(false)
                        .serialize_unit_to_null(false),
                ),
                None => Ok(Value::Nil),
            }
        })?,
    )?;
    let s = state.clone();
    bar.set(
        "observe",
        lua.create_function(move |_, (name, event): (String, String)| {
            s.observe(config::Notification { name, event })
                .map_err(mlua::Error::external)
        })?,
    )?;
    bar.set(
        "wm",
        lua.create_async_function(|lua, command: String| async move {
            let value = crate::wm::request(&command)
                .await
                .map_err(mlua::Error::external)?;
            lua.to_value(&value)
        })?,
    )?;
    bar.set(
        "utility_status",
        lua.create_async_function(|lua, (kind, options): (String, Value)| async move {
            let options: serde_json::Value = lua.from_value(options)?;
            let data = serde_json::json!({"kind":kind,"options":options});
            let value = crate::native::sample("utility".into(), data.to_string())
                .await
                .map_err(mlua::Error::external)?;
            lua.to_value(&value)
        })?,
    )?;
    bar.set(
        "show_utility",
        lua.create_function(|lua, (kind, options): (String, Value)| {
            let mut options: serde_json::Value = lua.from_value(options)?;
            if options.is_null() {
                options = serde_json::json!({});
            }
            crate::native::show_utility(&kind, &options).map_err(mlua::Error::external)
        })?,
    )?;
    bar.set(
        "set_volume",
        lua.create_function(move |_, volume: f64| {
            crate::native::set_volume(volume).map_err(mlua::Error::external)
        })?,
    )?;
    bar.set(
        "permissions",
        lua.create_function(|lua, ()| {
            lua.to_value(&crate::native::permissions("").map_err(mlua::Error::external)?)
        })?,
    )?;
    bar.set(
        "request_permission",
        lua.create_function(|lua, kind: String| {
            if !["bluetooth", "location"].contains(&kind.as_str()) {
                return Err(mlua::Error::runtime(
                    "permission must be bluetooth or location",
                ));
            }
            lua.to_value(&crate::native::permissions(&kind).map_err(mlua::Error::external)?)
        })?,
    )?;
    let s = state.clone();
    bar.set(
        "query",
        lua.create_function(move |lua, ()| lua.to_value(&s.snapshot()))?,
    )?;
    let s = state.clone();
    bar.set(
        "emit",
        lua.create_function(move |lua, (name, data): (String, Value)| {
            let data: serde_json::Value = lua.from_value(data)?;
            s.emit(name, data);
            Ok(())
        })?,
    )?;
    bar.set(
        "exec",
        lua.create_async_function(
            |_, (args, timeout): (Vec<String>, Option<u64>)| async move {
                process::exec(args, timeout.unwrap_or(3000))
                    .await
                    .map_err(mlua::Error::external)
            },
        )?,
    )?;
    let s = state.clone();
    let owned = tasks.clone();
    bar.set(
        "watch",
        lua.create_function(move |_, (args, event): (Vec<String>, String)| {
            let mut tasks = owned.lock().unwrap();
            if tasks.0.len() >= 8 {
                return Err(mlua::Error::runtime("watch limit reached"));
            }
            if args.is_empty() {
                return Err(mlua::Error::runtime("watch requires an executable"));
            }
            tasks
                .0
                .push(tokio::spawn(process::watch(args, event, s.clone())));
            Ok(())
        })?,
    )?;
    bar.set(
        "json",
        lua.create_function(|lua, s: String| {
            let value: serde_json::Value =
                serde_json::from_str(&s).map_err(mlua::Error::external)?;
            lua.to_value(&value)
        })?,
    )?;
    let name = plugin.name.clone();
    bar.set(
        "log",
        lua.create_function(move |_, message: String| {
            eprintln!("plugin {name}: {message}");
            Ok(())
        })?,
    )?;
    bar.set("settings", lua.to_value(&plugin.settings)?)?;
    lua.globals().set("bar", bar)?;
    lua.load(
        r#"
        local cache, loading = { barbar = bar }, {}
        function require(name)
            if cache[name] ~= nil then return cache[name] end
            assert(not loading[name], 'cyclic module: ' .. name)
            loading[name] = true
            local ok, result = pcall(function()
                return assert(load(bar._module(name), '@' .. name, 't', _ENV))()
            end)
            loading[name] = nil
            if not ok then error(result) end
            if result == nil then result = true end
            cache[name] = result
            return result
        end
    "#,
    )
    .exec()?;

    let mut events = state.events.subscribe();
    timeout(
        Duration::from_secs(5),
        lua.load(&source).set_name(&plugin.name).exec_async(),
    )
    .await??;
    let mut tick = tokio::time::interval(Duration::from_millis(plugin.interval_ms.max(100)));
    tick.set_missed_tick_behavior(MissedTickBehavior::Skip);
    tick.tick().await;
    let mut next = Event {
        name: "init".into(),
        data: serde_json::json!({}),
    };
    loop {
        let callbacks = handlers
            .lock()
            .unwrap()
            .get(&next.name)
            .cloned()
            .unwrap_or_default();
        for callback in callbacks {
            budget.store(0, Ordering::Relaxed);
            let result = timeout(
                Duration::from_secs(5),
                callback.call_async::<()>(
                    lua.to_value_with(
                        &next.data,
                        mlua::SerializeOptions::new()
                            .serialize_none_to_null(false)
                            .serialize_unit_to_null(false),
                    )?,
                ),
            )
            .await;
            if !matches!(result, Ok(Ok(()))) {
                if next.name == "init" {
                    let error = format!("plugin {} initialization failed: {result:?}", plugin.name);
                    if let Some(ready) = ready.take() {
                        let _ = ready.send(Err(error.clone()));
                    }
                    anyhow::bail!(error);
                }
                eprintln!("plugin {} / {}: {result:?}", plugin.name, next.name);
            }
        }
        if next.name == "init"
            && let Some(ready) = ready.take()
        {
            let (resume, activation) = tokio::sync::oneshot::channel();
            ready
                .send(Ok(resume))
                .map_err(|_| anyhow::anyhow!("initialization coordinator stopped"))?;
            activation
                .await
                .context("plugin initialization was discarded")?;
        }
        next = tokio::select! {
            _ = tick.tick(), if plugin.interval_ms > 0 => Event { name: "tick".into(), data: serde_json::json!({}) },
            event = events.recv() => match event {
                Ok(e) => e,
                Err(broadcast::error::RecvError::Lagged(_)) => Event { name: "resync".into(), data: serde_json::json!({}) },
                Err(broadcast::error::RecvError::Closed) => return Ok(()),
            },
        };
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::config::Config;

    #[tokio::test]
    async fn radio_controls_require_booleans_and_sleep_rejects_excessive_delays() {
        let state = State::new(&Config::default());
        let mut changes = state.changed.subscribe();
        let source = r#"
            assert(not pcall(bar.set_radio_power, 'wifi', 'off'))
            assert(not pcall(bar.set_radio_power, 'bluetooth', 0))
            assert(not pcall(bar.set_radio_power, 'ethernet', false))
            assert(not pcall(bar.sleep, 60001))
            assert(not pcall(bar.request_permission, 'camera'))
            bar.sleep(1)
            bar.add({name='checked',label='ok'})
        "#;
        let task = tokio::spawn(run(plugin(), source.into(), state.clone(), None));
        timeout(Duration::from_secs(1), changes.changed())
            .await
            .unwrap()
            .unwrap();
        assert_eq!(state.snapshot().items[0].label, "ok");
        task.abort();
        let _ = task.await;
    }

    #[test]
    fn official_plugins_handle_metrics_input_clicks_hover_and_late_scans() {
        let lua = Lua::new();
        let sources = lua.create_table().unwrap();
        for name in config::BUILTINS {
            sources.set(*name, config::builtin(name).unwrap()).unwrap();
        }
        lua.globals().set("SOURCES", sources).unwrap();
        lua.load(include_str!("../tests/official.lua"))
            .exec()
            .unwrap();
    }

    #[tokio::test]
    async fn background_jobs_leave_click_handlers_responsive() {
        let state = State::new(&Config::default());
        let source = r#"
            local sdk = require('barbar')
            sdk.add({name='button', label='ready', clickable=true})
            sdk.on('mouse.entered', function()
                sdk.async(function() sdk.exec({'/bin/sleep','0.2'}); sdk.set('button',{label='finished'}) end)
            end)
            sdk.on('mouse.clicked', function() sdk.set('button',{label='clicked'}) end)
        "#;
        let task = tokio::spawn(run(plugin(), source.into(), state.clone(), None));
        let mut changes = state.changed.subscribe();
        timeout(Duration::from_secs(1), changes.changed())
            .await
            .unwrap()
            .unwrap();
        state.emit("mouse.entered", serde_json::json!({"item":"button"}));
        tokio::time::sleep(Duration::from_millis(20)).await;
        state.emit("mouse.clicked", serde_json::json!({"item":"button"}));
        timeout(Duration::from_millis(100), async {
            loop {
                if state.snapshot().items[0].label == "clicked" {
                    break;
                }
                changes.changed().await.unwrap();
            }
        })
        .await
        .unwrap();
        task.abort();
        let _ = task.await;
    }

    fn plugin() -> Plugin {
        Plugin {
            name: "test".into(),
            source: "test.lua".into(),
            interval_ms: 0,
            settings: Default::default(),
            config_dir: Default::default(),
        }
    }

    #[tokio::test]
    async fn embedded_lua_can_create_items_and_await_commands() {
        let state = State::new(&Config::default());
        let s = state.clone();
        let task = tokio::spawn(run(plugin(), "bar.on('init', function() bar.add({name='test', label=bar.exec({'/usr/bin/printf','ok'})}) end)".into(), s, None));
        let mut changed = state.changed.subscribe();
        timeout(Duration::from_secs(2), changed.changed())
            .await
            .unwrap()
            .unwrap();
        assert_eq!(state.snapshot().items[0].label, "ok");
        task.abort();
    }

    #[tokio::test]
    async fn runaway_lua_is_stopped() {
        let result = timeout(
            Duration::from_secs(2),
            run(
                plugin(),
                "while true do end".into(),
                State::new(&Config::default()),
                None,
            ),
        )
        .await
        .unwrap();
        assert!(
            result
                .unwrap_err()
                .to_string()
                .contains("instruction budget")
        );
    }

    #[tokio::test]
    async fn lua_cannot_starve_cancellation_by_catching_instruction_errors() {
        let result = timeout(
            Duration::from_millis(100),
            run(
                plugin(),
                "while true do pcall(function() while true do end end) end".into(),
                State::new(&Config::default()),
                None,
            ),
        )
        .await;
        assert!(result.is_err());
    }

    #[test]
    fn aerospace_handles_monitors_apps_clicks_empty_spaces_and_reconnects() {
        let lua = Lua::new();
        lua.globals()
            .set("AEROSPACE_SOURCE", config::builtin("aerospace").unwrap())
            .unwrap();
        lua.load(include_str!("../tests/aerospace.lua"))
            .exec()
            .unwrap();
    }

    #[tokio::test]
    async fn lua_can_clear_arrays_and_slow_plugins_do_not_block_fast_ones() {
        let state = State::new(&Config::default());
        let slow = tokio::spawn(run(
            plugin(),
            "bar.on('init', function() bar.exec({'/bin/sleep','2'}) end)".into(),
            state.clone(),
            None,
        ));
        let fast = tokio::spawn(run(plugin(), "bar.add({name='test', popup={'old'}}); bar.on('init', function() bar.set('test', {popup={}, label='done'}) end)".into(), state.clone(), None));
        timeout(Duration::from_secs(1), async {
            loop {
                if let Some(item) = state.snapshot().items.first()
                    && item.label == "done"
                {
                    assert!(item.popup.is_empty());
                    break;
                }
                tokio::time::sleep(Duration::from_millis(5)).await;
            }
        })
        .await
        .unwrap();
        assert!(!slow.is_finished());
        slow.abort();
        fast.abort();
    }

    #[tokio::test]
    async fn aborting_plugin_terminates_its_stream_process() {
        let state = State::new(&Config::default());
        let mut events = state.events.subscribe();
        let task = tokio::spawn(run(
            plugin(),
            "bar.watch({'/bin/sh','-c','echo $$; exec sleep 60'}, 'pid')".into(),
            state,
            None,
        ));
        let pid: i32 = timeout(Duration::from_secs(1), async {
            loop {
                let event = events.recv().await.unwrap();
                if event.name == "pid" {
                    break event.data["line"].as_str().unwrap().parse().unwrap();
                }
            }
        })
        .await
        .unwrap();
        task.abort();
        let _ = task.await;
        timeout(Duration::from_secs(1), async {
            while unsafe { libc::kill(pid, 0) } == 0 {
                tokio::time::sleep(Duration::from_millis(10)).await;
            }
        })
        .await
        .unwrap();
    }

    #[tokio::test]
    async fn absent_and_null_sensor_values_are_lua_nil() {
        let state = State::new(&Config::default());
        let source = "assert(bar.sensor('power') == nil); bar.on('power.changed', function(e) assert(e.percent == nil); bar.add({name='no battery',label='ok'}) end)";
        let (ready, initialized) = tokio::sync::oneshot::channel();
        let task = tokio::spawn(run(plugin(), source.into(), state.clone(), Some(ready)));
        let resume = timeout(Duration::from_secs(1), initialized)
            .await
            .unwrap()
            .unwrap()
            .unwrap();
        let mut updates = state.changed.subscribe();
        updates.borrow_and_update();
        resume.send(()).unwrap();
        state.emit(
            "power.changed",
            serde_json::json!({"percent":null,"present":false}),
        );
        timeout(Duration::from_secs(1), updates.changed())
            .await
            .unwrap()
            .unwrap();
        assert_eq!(state.snapshot().items[0].label, "ok");
        task.abort();
    }

    #[tokio::test]
    async fn command_plugin_receives_item_event_and_config_environment() {
        let state = State::new(&Config::default());
        let mut config = plugin();
        config.config_dir = "/tmp".into();
        config.settings.insert(
            "command".into(),
            toml::Value::Array(
                [
                    "/bin/sh",
                    "-c",
                    r#"printf '%s|%s|%s' "$NAME" "$SENDER" "$CONFIG_DIR""#,
                ]
                .map(|s| toml::Value::String(s.into()))
                .into(),
            ),
        );
        let (ready, initialized) = tokio::sync::oneshot::channel();
        let task = tokio::spawn(run(
            config,
            config::builtin("command").unwrap().into(),
            state.clone(),
            Some(ready),
        ));
        let resume = timeout(Duration::from_secs(2), initialized)
            .await
            .unwrap()
            .unwrap()
            .unwrap();
        assert_eq!(state.snapshot().items[0].label, "test|forced|/tmp");
        resume.send(()).unwrap();
        task.abort();
    }

    #[tokio::test]
    async fn command_plugin_consumes_json_lines_from_a_detector() {
        let state = State::new(&Config::default());
        let mut config = plugin();
        config.settings.insert(
            "command".into(),
            toml::Value::Array(
                ["/usr/bin/printf", "%s\n", "{\"label\":\"stream\"}"]
                    .map(|s| toml::Value::String(s.into()))
                    .into(),
            ),
        );
        config
            .settings
            .insert("stream".into(), toml::Value::Boolean(true));
        config
            .settings
            .insert("json".into(), toml::Value::Boolean(true));
        let task = tokio::spawn(run(
            config,
            config::builtin("command").unwrap().into(),
            state.clone(),
            None,
        ));
        timeout(Duration::from_secs(2), async {
            loop {
                if state
                    .snapshot()
                    .items
                    .first()
                    .is_some_and(|i| i.label == "stream")
                {
                    break;
                }
                tokio::time::sleep(Duration::from_millis(5)).await;
            }
        })
        .await
        .unwrap();
        task.abort();
    }
}
