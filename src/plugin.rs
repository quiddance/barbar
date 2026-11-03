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
}

impl Drop for Resources {
    fn drop(&mut self) {
        // Lua functions reference their VM; clear them explicitly to break the cycle.
        self.handlers.lock().unwrap().clear();
        for task in self.tasks.lock().unwrap().0.drain(..) {
            task.abort();
        }
    }
}

pub fn source(plugin: &Plugin, dir: &Path) -> Result<String> {
    if let Some(name) = plugin.source.strip_prefix("builtin:") {
        return config::builtin(name)
            .map(str::to_owned)
            .context("unknown builtin plugin");
    }
    std::fs::read_to_string(dir.join(&plugin.source))
        .with_context(|| format!("reading plugin {}", plugin.name))
}

pub async fn run(plugin: Plugin, source: String, state: State) -> Result<()> {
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
    let handlers: Arc<Mutex<HashMap<String, Vec<Function>>>> = Arc::default();
    let tasks = Arc::new(Mutex::new(Tasks::default()));
    let _resources = Resources {
        handlers: handlers.clone(),
        tasks: tasks.clone(),
    };
    let h = handlers.clone();
    bar.set(
        "on",
        lua.create_function(move |_, (event, callback): (String, Function)| {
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
            s.add(lua.from_value(value)?).map_err(mlua::Error::external)
        })?,
    )?;
    let s = state.clone();
    bar.set(
        "set",
        lua.create_function(move |lua, (name, patch): (String, Value)| {
            let patch = match &patch {
                Value::Table(t) if t.is_empty() => serde_json::json!({}),
                _ => lua.from_value_with(
                    patch,
                    mlua::DeserializeOptions::new().encode_empty_tables_as_array(true),
                )?,
            };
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
                callback.call_async::<()>(lua.to_value(&next.data)?),
            )
            .await;
            if !matches!(result, Ok(Ok(()))) {
                eprintln!("plugin {} / {}: {result:?}", plugin.name, next.name);
            }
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

    fn plugin() -> Plugin {
        Plugin {
            name: "test".into(),
            source: "test.lua".into(),
            interval_ms: 0,
            settings: Default::default(),
        }
    }

    #[tokio::test]
    async fn embedded_lua_can_create_items_and_await_commands() {
        let state = State::new(&Config::default());
        let s = state.clone();
        let task = tokio::spawn(run(plugin(), "bar.on('init', function() bar.add({name='test', label=bar.exec({'/usr/bin/printf','ok'})}) end)".into(), s));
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
        ));
        let fast = tokio::spawn(run(plugin(), "bar.add({name='test', popup={'old'}}); bar.on('init', function() bar.set('test', {popup={}, label='done'}) end)".into(), state.clone()));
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
}
