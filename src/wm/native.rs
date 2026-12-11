use super::*;
use std::{
    ffi::{CStr, CString, c_char},
    sync::{Arc, mpsc},
};
unsafe extern "C" {
    fn bb_wm_run(settings: *const c_char, callback: extern "C" fn(*const c_char) -> bool) -> i32;
    fn bb_wm_apply(plan: *const c_char);
    fn bb_wm_stop();
    fn bb_wm_environment() -> *mut c_char;
}
enum Input {
    Native(Value),
    Command(
        String,
        tokio::sync::oneshot::Sender<std::result::Result<Value, String>>,
    ),
}
// Bounded in-memory diagnostics: never retain titles, URLs, documents or command text.
#[derive(Default)]
struct FocusTrace {
    events: std::collections::VecDeque<Value>,
    sequence: u64,
}
impl FocusTrace {
    fn record(&mut self, mut entry: Value) {
        self.sequence += 1;
        entry["sequence"] = self.sequence.into();
        let time_ms = std::time::SystemTime::now()
            .duration_since(std::time::SystemTime::UNIX_EPOCH)
            .unwrap_or_default()
            .as_millis()
            .min(u128::from(u64::MAX)) as u64;
        entry["time_ms"] = time_ms.into();
        if self.events.len() == 64 {
            self.events.pop_front();
        }
        self.events.push_back(entry);
    }
}
fn focus_trace_entry(event: &Value) -> Option<Value> {
    let kind = event["type"].as_str()?;
    if !matches!(kind, "focus" | "activated" | "app")
        || (kind == "app" && event["focused"].is_null() && event["after_close"] != true)
    {
        return None;
    }
    let mut entry = json!({"type": kind});
    for key in [
        "pid",
        "focused",
        "focus_epoch",
        "previous_focus",
        "input",
        "selection_input",
        "pending_focus",
    ] {
        if let Some(value) = event[key].as_u64() {
            entry[key] = value.into();
        }
    }
    for key in ["after_close", "after_quit"] {
        entry[key] = (event[key] == true).into();
    }
    if let Some(reason) = event["reason"].as_str()
        && matches!(
            reason,
            "activation"
                | "focused-window"
                | "main-window"
                | "destroyed"
                | "minimized"
                | "query"
                | "availability"
                | "scan"
                | "discovery"
        )
    {
        entry["reason"] = reason.into();
    }
    Some(entry)
}
static INPUT: OnceLock<mpsc::SyncSender<Input>> = OnceLock::new();
extern "C" fn event(data: *const c_char) -> bool {
    if data.is_null() {
        return false;
    }
    let bytes = unsafe { CStr::from_ptr(data) }.to_bytes();
    if bytes.len() > 2 * 1024 * 1024 {
        return false;
    }
    let Ok(event) = serde_json::from_slice(bytes) else {
        return false;
    };
    INPUT
        .get()
        .is_some_and(|tx| tx.try_send(Input::Native(event)).is_ok())
}
fn apply(plan: Value) {
    if let Ok(text) = CString::new(plan.to_string()) {
        unsafe { bb_wm_apply(text.as_ptr()) };
    }
}
pub fn doctor() -> Result<Value> {
    let pointer = unsafe { bb_wm_environment() };
    ensure!(!pointer.is_null(), "could not inspect WM environment");
    let value = serde_json::from_slice(unsafe { CStr::from_ptr(pointer) }.to_bytes());
    unsafe { libc::free(pointer.cast()) };
    Ok(value?)
}
pub fn run(path: &Path, recovery: bool) -> Result<()> {
    use std::os::fd::AsRawFd;
    let config = crate::config::Config::load(path)?;
    ensure!(
        config.wm.enabled || recovery,
        "WM is disabled in this configuration"
    );
    let socket = super::socket()?;
    let lock = std::fs::OpenOptions::new()
        .read(true)
        .write(true)
        .create(true)
        .truncate(false)
        .open(socket.with_extension("lock"))?;
    ensure!(
        unsafe { libc::flock(lock.as_raw_fd(), libc::LOCK_EX | libc::LOCK_NB) } == 0,
        "A Barbar WM helper is already running"
    );
    let memory_path = state_path(path)?;
    let memory = load_memory(&memory_path)?;
    let (memory_tx, memory_worker) = memory_writer(memory_path.clone(), memory.clone())?;
    let (tx, rx) = mpsc::sync_channel(128);
    let _ = INPUT.set(tx.clone());
    let mut engine = model::Engine::new(config.wm.clone(), memory);
    engine.set_bar(&config.bar)?;
    let native_settings=CString::new(json!({"recover_only":recovery,"recovery":memory_path.with_extension("recovery.json"),"bindings":config.wm.bindings("main"),"parent":unsafe{libc::getppid()}}).to_string())?;
    let listener = std::os::unix::net::UnixListener::bind(&socket).or_else(|_| {
        let _ = std::fs::remove_file(&socket);
        std::os::unix::net::UnixListener::bind(&socket)
    })?;
    listener.set_nonblocking(true)?;
    let stop = Arc::new(std::sync::atomic::AtomicBool::new(false));
    let shutdown = stop.clone();
    let path_for_reload = path.to_owned();
    let worker = std::thread::Builder::new()
        .name("barbar-wm-model".into())
        .spawn(move || {
            let mut last_plan = Value::Null;
            let mut focus_epoch = 0u64;
            let mut focus_trace = FocusTrace::default();
            let shell_slots = Arc::new(tokio::sync::Semaphore::new(8));
            while !shutdown.load(std::sync::atomic::Ordering::Relaxed) {
                let input = match rx.recv_timeout(Duration::from_millis(100)) {
                    Ok(i) => i,
                    Err(mpsc::RecvTimeoutError::Timeout) => continue,
                    Err(_) => break,
                };
                if let Input::Command(command, _) = &input
                    && command == "focus-trace"
                {
                    if let Input::Command(_, reply) = input {
                        let _ = reply.send(Ok(json!({"events": focus_trace.events})));
                    }
                    continue;
                }
                let prior_visible = engine.visible.clone();
                let mut trace_entry = match &input {
                    Input::Native(event) => focus_trace_entry(event),
                    _ => None,
                };
                if let Some(entry) = &mut trace_entry {
                    entry["epoch_accepted"] =
                        (entry["focus_epoch"].as_u64() == Some(focus_epoch)).into();
                    entry["before_focus"] = engine.focused.into();
                    entry["target_visible"] = entry["focused"]
                        .as_u64()
                        .and_then(|id| engine.windows.get(&id))
                        .is_some_and(|window| {
                            engine
                                .visible
                                .values()
                                .any(|workspace| workspace == &window.workspace)
                        })
                        .into();
                }
                let prior_focus = engine.focused;
                let mut focus = false;
                let mut close = None;
                let mut minimize = None;
                let mut response = None;
                let mut failure = None;
                let mut reconcile_pid = None;
                let previous = engine.memory.clone();
                let commands = match input {
                    Input::Command(command, reply) => {
                        response = Some(reply);
                        vec![command]
                    }
                    Input::Native(v) => match v["type"].as_str().unwrap_or("") {
                        "screens" => {
                            match serde_json::from_value(v["displays"].clone()) {
                                Ok(screens) => {
                                    engine.screens(screens);
                                    focus = true;
                                }
                                Err(error) => {
                                    eprintln!("WM: invalid native display data: {error}");
                                    unsafe { bb_wm_stop() };
                                }
                            }
                            vec![]
                        }
                        "app" => {
                            if let Ok(windows) = serde_json::from_value(v["windows"].clone()) {
                                let pid = v["pid"].as_i64().unwrap_or(0) as i32;
                                reconcile_pid = Some(pid);
                                let focused = engine.native_focus_target(
                                    (v["focus_epoch"].as_u64() == Some(focus_epoch))
                                        .then(|| v["focused"].as_u64())
                                        .flatten(),
                                    v["after_quit"] == true || v["after_close"] == true,
                                );
                                engine.app(pid, windows, v["complete"] == true, focused);
                            }
                            vec![]
                        }
                        "availability" => {
                            let windows: Vec<_> = v["windows"]
                                .as_array()
                                .into_iter()
                                .flatten()
                                .filter_map(|w| {
                                    Some((w["id"].as_u64()?, w["unavailable"].as_bool()?))
                                })
                                .collect();
                            engine.availability(v["pid"].as_i64().unwrap_or(0) as i32, &windows);
                            vec![]
                        }
                        "window-action" => {
                            if v["id"]
                                .as_u64()
                                .and_then(|id| engine.windows.get(&id))
                                .is_some_and(|w| Some(i64::from(w.pid)) == v["pid"].as_i64())
                            {
                                engine.window_error = v["error"].as_str().map(str::to_owned);
                            }
                            vec![]
                        }
                        "focus" => {
                            if v["focus_epoch"].as_u64() == Some(focus_epoch) {
                                engine.observe_focus(
                                    v["pid"].as_i64().unwrap_or(0) as i32,
                                    engine.native_focus_target(
                                        v["focused"].as_u64(),
                                        v["after_quit"] == true || v["after_close"] == true,
                                    ),
                                );
                            }
                            vec![]
                        }
                        "activated" => {
                            if v["focus_epoch"].as_u64() == Some(focus_epoch) {
                                engine.app_activated();
                            }
                            vec![]
                        }
                        "terminated" => {
                            engine.terminated(v["pid"].as_i64().unwrap_or(0) as i32);
                            vec![]
                        }
                        "commands" => v["commands"]
                            .as_array()
                            .into_iter()
                            .flatten()
                            .filter_map(|v| v.as_str().map(str::to_owned))
                            .collect(),
                        _ => vec![],
                    },
                };
                for command in commands {
                    match engine.command(&command) {
                        Ok(result) => {
                            if command == "reload-config" {
                                let path = path_for_reload.clone();
                                std::thread::spawn(move || {
                                    let result = std::env::current_exe().and_then(|exe| {
                                        std::process::Command::new(exe)
                                            .arg("--config")
                                            .arg(path)
                                            .arg("reload")
                                            .status()
                                    });
                                    if !matches!(result, Ok(status) if status.success()) {
                                        eprintln!("WM: config reload failed");
                                    }
                                });
                            } else if command == "stop" {
                                unsafe { bb_wm_stop() };
                            } else if let Some(shell) = command.strip_prefix("exec ") {
                                let Ok(permit) = shell_slots.clone().try_acquire_owned() else {
                                    failure =
                                        Some("Eight WM shell commands are already running".into());
                                    break;
                                };
                                let path = match crate::process::search_path() {
                                    Ok(path) => path,
                                    Err(error) => {
                                        failure = Some(error.to_string());
                                        break;
                                    }
                                };
                                let shell = shell.to_owned();
                                std::thread::spawn(move || {
                                    let _permit = permit;
                                    if let Ok(mut child) = std::process::Command::new("/bin/sh")
                                        .arg("-c")
                                        .arg(shell)
                                        .env("PATH", path)
                                        .stdin(std::process::Stdio::null())
                                        .spawn()
                                    {
                                        let _ = child.wait();
                                    }
                                });
                            } else if command != "query" {
                                focus |= matches!(
                                    command.split_whitespace().next(),
                                    Some(
                                        "focus"
                                            | "workspace"
                                            | "focus-monitor"
                                            | "move-to-workspace"
                                            | "move-to-monitor"
                                            | "fullscreen"
                                            | "layout"
                                    )
                                );
                                close = result["close"].as_u64();
                                minimize = result.get("minimize").cloned();
                            }
                        }
                        Err(e) => {
                            failure = Some(e.to_string());
                            break;
                        }
                    }
                }
                if let Some(mut entry) = trace_entry {
                    entry["after_focus"] = engine.focused.into();
                    entry["workspace_changed"] = (prior_visible != engine.visible).into();
                    focus_trace.record(entry);
                }
                if previous != engine.memory {
                    memory_tx.send_replace(engine.memory.clone());
                }
                if prior_focus.is_some_and(|id| {
                    engine
                        .windows
                        .get(&id)
                        .is_none_or(|w| w.minimized || w.unavailable)
                }) && engine.focused != prior_focus
                {
                    focus = true;
                }
                let mut plan = engine.plan(false);
                let changed = plan != last_plan;
                if changed {
                    last_plan = plan.clone();
                } else if !focus
                    && close.is_none()
                    && minimize.is_none()
                    && let Some(pid) = reconcile_pid
                {
                    plan["reconcile_pid"] = pid.into();
                }
                if focus {
                    focus_epoch += 1;
                    plan["focus_epoch"] = focus_epoch.into();
                    plan["focus"] = serde_json::to_value(engine.focused).unwrap_or(Value::Null);
                }
                if let Some(id) = close {
                    plan["close"] = id.into();
                }
                if let Some(action) = minimize {
                    plan["minimize"] = action;
                }
                if changed
                    || focus
                    || close.is_some()
                    || plan.get("minimize").is_some()
                    || reconcile_pid.is_some()
                {
                    apply(plan);
                }
                if let Some(reply) = response {
                    let _ = reply.send(match failure {
                        Some(e) => Err(e),
                        None => Ok(engine.snapshot()),
                    });
                } else if let Some(e) = failure {
                    eprintln!("WM: {e}");
                }
            }
        })?;
    let server_stop = stop.clone();
    let server = std::thread::Builder::new()
        .name("barbar-wm-ipc".into())
        .spawn(move || {
            let runtime = tokio::runtime::Builder::new_current_thread()
                .enable_all()
                .build()
                .unwrap();
            runtime.block_on(async move {
                let listener = tokio::net::UnixListener::from_std(listener).unwrap();
                let slots = Arc::new(tokio::sync::Semaphore::new(8));
                while !server_stop.load(std::sync::atomic::Ordering::Relaxed) {
                    let accepted =
                        tokio::time::timeout(Duration::from_millis(100), listener.accept()).await;
                    let Ok(Ok((stream, _))) = accepted else {
                        continue;
                    };
                    let Ok(permit) = slots.clone().try_acquire_owned() else {
                        continue;
                    };
                    let tx = tx.clone();
                    tokio::spawn(async move {
                        let _permit = permit;
                        let _ = tokio::time::timeout(Duration::from_secs(3), async move {
                            let (read, mut write) = stream.into_split();
                            let mut bytes = vec![];
                            BufReader::new(read)
                                .take(8193)
                                .read_until(b'\n', &mut bytes)
                                .await?;
                            let result = async {
                                ensure!(bytes.len() <= 8192, "WM request too long");
                                let v: Value = serde_json::from_slice(&bytes)?;
                                let action = v["action"].as_str().context("missing action")?;
                                let (reply, result) = tokio::sync::oneshot::channel();
                                tx.try_send(Input::Command(action.into(), reply))
                                    .context("WM command queue is full")?;
                                result.await?.map_err(anyhow::Error::msg)
                            }
                            .await;
                            let response = match result {
                                Ok(data) => json!({"ok":true,"data":data}),
                                Err(e) => json!({"ok":false,"error":e.to_string()}),
                            };
                            write.write_all(format!("{response}\n").as_bytes()).await?;
                            Ok::<_, anyhow::Error>(())
                        })
                        .await;
                    });
                }
            });
        })?;
    let result = unsafe { bb_wm_run(native_settings.as_ptr(), event) };
    stop.store(true, std::sync::atomic::Ordering::Relaxed);
    let _ = worker.join();
    let _ = memory_worker.join();
    let _ = server.join();
    let _ = std::fs::remove_file(socket);
    ensure!(
        result == 0,
        "WM refused to start (code {result}); see the service log"
    );
    Ok(())
}

#[cfg(test)]
mod focus_trace_tests {
    use super::*;

    #[test]
    fn diagnostics_are_bounded_and_exclude_content() {
        let event = json!({"type": "focus", "pid": 10, "focused": 42,
            "reason": "secret", "title": "secret", "url": "secret", "document": "secret",
            "windows": [{"title": "secret"}], "after_close": true});
        let mut trace = FocusTrace::default();
        for _ in 0..100 {
            trace.record(focus_trace_entry(&event).unwrap());
        }
        assert_eq!(trace.events.len(), 64);
        assert_eq!(trace.events.front().unwrap()["sequence"], 37);
        assert_eq!(trace.events.back().unwrap()["sequence"], 100);
        assert!(
            !serde_json::to_string(&trace.events)
                .unwrap()
                .contains("secret")
        );
        assert!(focus_trace_entry(&json!({"type": "commands", "commands": ["secret"]})).is_none());
    }
}
