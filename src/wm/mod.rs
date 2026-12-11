pub mod config;
mod memory;
pub mod model;
#[cfg(target_os = "macos")]
mod native;
mod tree;
use anyhow::{Context, Result, ensure};
use serde_json::{Value, json};
use std::{
    path::{Path, PathBuf},
    sync::{OnceLock, RwLock},
    time::Duration,
};
use tokio::{
    io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader},
    net::UnixStream,
    sync::watch,
};

static CONFIG: OnceLock<watch::Sender<Option<(PathBuf, crate::config::Config)>>> = OnceLock::new();
static STATUS: OnceLock<RwLock<Value>> = OnceLock::new();
fn status() -> &'static RwLock<Value> {
    STATUS.get_or_init(|| RwLock::new(json!({"enabled":false})))
}
fn socket() -> Result<PathBuf> {
    Ok(crate::ipc::socket_path()?.with_file_name("wm.sock"))
}
pub fn configure(path: PathBuf, config: crate::config::Config) {
    if let Some(tx) = CONFIG.get() {
        let same = tx
            .borrow()
            .as_ref()
            .is_some_and(|(_, old)| old.wm == config.wm && old.bar == config.bar);
        if !same {
            tx.send_replace(Some((path, config)));
        }
    }
}
pub fn start(path: PathBuf, config: crate::config::Config, state: crate::state::State) {
    let (tx, mut rx) = watch::channel(Some((path, config)));
    let _ = CONFIG.set(tx);
    tokio::spawn(async move {
        loop {
            let current = rx.borrow_and_update().clone();
            let Some((path, config)) = current else { break };
            if !config.wm.enabled {
                *status().write().unwrap() = json!({"enabled":false});
                state.emit("wm.changed", json!({"enabled":false}));
                if rx.changed().await.is_err() {
                    break;
                }
                continue;
            }
            let executable = match std::env::current_exe() {
                Ok(p) => p,
                Err(e) => {
                    *status().write().unwrap() = json!({"enabled":false,"error":e.to_string()});
                    break;
                }
            };
            let child = tokio::process::Command::new(executable)
                .arg("--config")
                .arg(path)
                .arg("native-wm")
                .stdin(std::process::Stdio::null())
                .stdout(std::process::Stdio::null())
                .spawn();
            let mut child = match child {
                Ok(child) => child,
                Err(e) => {
                    *status().write().unwrap() = json!({"enabled":false,"error":e.to_string()});
                    if rx.changed().await.is_err() {
                        break;
                    }
                    continue;
                }
            };
            *status().write().unwrap() = json!({"enabled":true,"starting":true});
            let mut interval = tokio::time::interval(Duration::from_millis(250));
            let mut previous = Value::Null;
            loop {
                tokio::select! {
                    _=rx.changed()=>{if let Some(pid)=child.id(){unsafe{libc::kill(pid as i32,libc::SIGTERM);}}
                    if tokio::time::timeout(Duration::from_secs(8),child.wait()).await.is_err(){let _=child.kill().await;}break;},
                    result=child.wait()=>{*status().write().unwrap()=if result.as_ref().is_ok_and(|exit|exit.success()){json!({"enabled":false,"stopped":true})}else{json!({"enabled":false,"error":format!("WM helper stopped ({result:?}). Check Accessibility access and stop other window managers before enabling WM.")})};state.emit("wm.changed",status().read().unwrap().clone());let _=rx.changed().await;break;},
                    _=interval.tick()=>{if let Ok(snapshot)=request_direct("query").await && snapshot!=previous {previous=snapshot.clone();*status().write().unwrap()=snapshot.clone();state.emit("wm.changed",snapshot);}},
                }
            }
        }
        *status().write().unwrap() = json!({"enabled":false});
    });
}
pub async fn stop() {
    if let Some(tx) = CONFIG.get() {
        tx.send_replace(None);
        let _ = tokio::time::timeout(Duration::from_secs(9), async {
            while status().read().unwrap()["enabled"] == true {
                tokio::time::sleep(Duration::from_millis(20)).await;
            }
        })
        .await;
    }
}
pub async fn request(command: &str) -> Result<Value> {
    if command == "doctor" {
        return doctor();
    }
    if status().read().unwrap()["enabled"] != true {
        ensure!(
            command == "query",
            "Window management is disabled or unavailable"
        );
        return Ok(status().read().unwrap().clone());
    }
    request_direct(command).await
}
async fn request_direct(command: &str) -> Result<Value> {
    tokio::time::timeout(Duration::from_secs(2), async {
        ensure!(command.len() <= 4096, "WM command too long");
        let stream = UnixStream::connect(socket()?).await?;
        let (read, mut write) = stream.into_split();
        write
            .write_all(format!("{}\n", json!({"action":command})).as_bytes())
            .await?;
        let mut bytes = vec![];
        BufReader::new(read)
            .take(2 * 1024 * 1024 + 1)
            .read_until(b'\n', &mut bytes)
            .await?;
        ensure!(bytes.len() <= 2 * 1024 * 1024, "WM response too large");
        let response: Value = serde_json::from_slice(&bytes)?;
        ensure!(
            response["ok"] == true,
            "{}",
            response["error"].as_str().unwrap_or("WM request failed")
        );
        Ok(response["data"].clone())
    })
    .await
    .context("WM request timed out")?
}
pub fn state_path(path: &Path) -> Result<PathBuf> {
    let canonical = path.canonicalize()?;
    let mut hash = 0xcbf29ce484222325u64;
    for byte in canonical.as_os_str().as_encoded_bytes() {
        hash = (hash ^ u64::from(*byte)).wrapping_mul(0x100000001b3);
    }
    let root = PathBuf::from(std::env::var_os("HOME").context("HOME missing")?)
        .join("Library/Application Support/Barbar/WindowManager");
    std::fs::create_dir_all(&root)?;
    Ok(root.join(format!("{hash:016x}.json")))
}
pub fn save_memory(path: &Path, memory: &model::Memory) -> Result<()> {
    use std::{io::Write, os::unix::fs::OpenOptionsExt};
    memory.validate()?;
    let bytes = serde_json::to_vec(memory)?;
    ensure!(bytes.len() <= 4 * 1024 * 1024, "WM memory exceeds 4 MiB");
    let temporary = path.with_extension(format!("{}.tmp", std::process::id()));
    let result = (|| {
        let mut file = std::fs::OpenOptions::new()
            .create_new(true)
            .write(true)
            .mode(0o600)
            .open(&temporary)?;
        file.write_all(&bytes)?;
        file.sync_all()?;
        std::fs::rename(&temporary, path)?;
        Ok(())
    })();
    let _ = std::fs::remove_file(temporary);
    result
}
pub fn load_memory(path: &Path) -> Result<model::Memory> {
    if !path.exists() {
        return Ok(model::Memory::default());
    }
    ensure!(
        std::fs::metadata(path)?.len() <= 4 * 1024 * 1024,
        "WM memory exceeds 4 MiB"
    );
    let memory: model::Memory = serde_json::from_slice(&std::fs::read(path)?)?;
    memory.validate()?;
    Ok(memory)
}
// A latest-value mailbox keeps fsync off the focus/layout thread and drains on shutdown.
#[cfg(any(target_os = "macos", test))]
fn memory_writer(
    path: PathBuf,
    initial: model::Memory,
) -> Result<(watch::Sender<model::Memory>, std::thread::JoinHandle<()>)> {
    let (tx, mut rx) = watch::channel(initial);
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_time()
        .build()?;
    let worker = std::thread::Builder::new()
        .name("barbar-wm-memory".into())
        .spawn(move || {
            runtime.block_on(async move {
                while rx.changed().await.is_ok() {
                    tokio::time::sleep(Duration::from_millis(100)).await;
                    let memory = rx.borrow_and_update().clone();
                    if let Err(error) = save_memory(&path, &memory) {
                        eprintln!("WM: could not save workspace layout: {error}");
                    }
                }
            });
        })?;
    Ok((tx, worker))
}
pub fn run(path: &Path, recovery: bool) -> Result<()> {
    #[cfg(target_os = "macos")]
    {
        native::run(path, recovery)
    }
    #[cfg(not(target_os = "macos"))]
    {
        let _ = (path, recovery);
        anyhow::bail!("Window management requires macOS")
    }
}
pub fn doctor() -> Result<Value> {
    #[cfg(target_os = "macos")]
    {
        native::doctor()
    }
    #[cfg(not(target_os = "macos"))]
    {
        Ok(json!({"supported":false}))
    }
}
// This demonstration has no native calls and can run alongside another window manager.
pub fn simulate() -> Result<Value> {
    use model::*;
    use tree::Rect;
    let mut engine = Engine::new(config::Config::default(), Memory::default());
    engine.screens(vec![Display {
        id: "demo".into(),
        index: 1,
        name: "Demo".into(),
        built_in: false,
        frame: Rect {
            x: 0.,
            y: 0.,
            width: 1440.,
            height: 900.,
        },
        visible: Rect {
            x: 0.,
            y: 30.,
            width: 1440.,
            height: 870.,
        },
    }]);
    let windows = (1..=3)
        .map(|id| Window {
            id,
            pid: 1,
            app_id: format!("demo.app{id}"),
            app_name: format!("Demo {id}"),
            title: format!("Window {id}"),
            document: String::new(),
            frame: Rect {
                x: 0.,
                y: 0.,
                width: 400.,
                height: 400.,
            },
            minimized: false,
            unavailable: false,
            fullscreen: false,
            floating: false,
            workspace: String::new(),
        })
        .collect();
    engine.app(1, windows, true, Some(2));
    let initial = engine.snapshot();
    engine.command("join right")?;
    let grouped = engine.snapshot();
    engine.command("detach right")?;
    let detached = engine.snapshot();
    engine.command("move-to-workspace 2")?;
    engine.remove(2);
    engine.app(
        2,
        vec![Window {
            id: 4,
            pid: 2,
            app_id: "demo.app2".into(),
            app_name: "Demo 2".into(),
            title: "Relaunched".into(),
            document: String::new(),
            frame: Rect::default(),
            minimized: false,
            unavailable: false,
            fullscreen: false,
            floating: false,
            workspace: String::new(),
        }],
        false,
        None,
    );
    ensure!(
        engine.windows[&4].workspace == "2",
        "remembered workspace was lost"
    );
    Ok(
        json!({"simulation":true,"initial":initial,"grouped":grouped,"detached":detached,"relaunch_workspace":engine.windows[&4].workspace}),
    )
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn simulation_does_not_require_native_wm() {
        assert_eq!(simulate().unwrap()["relaunch_workspace"], "2");
    }
    #[test]
    fn memory_writer_flushes_latest_layout_on_shutdown() {
        let path =
            std::env::temp_dir().join(format!("barbar-wm-writer-{}.json", std::process::id()));
        let (tx, worker) = memory_writer(path.clone(), model::Memory::default()).unwrap();
        for n in 1..=100 {
            let mut memory = model::Memory::default();
            memory.apps.insert("test.app".into(), n.to_string());
            tx.send_replace(memory);
        }
        drop(tx);
        worker.join().unwrap();
        assert_eq!(load_memory(&path).unwrap().apps["test.app"], "100");
        use std::os::unix::fs::PermissionsExt;
        assert_eq!(
            std::fs::metadata(&path).unwrap().permissions().mode() & 0o777,
            0o600
        );
        std::fs::remove_file(path).unwrap();
    }
    #[test]
    fn memory_round_trip_and_corruption_are_not_silently_overwritten() {
        let path =
            std::env::temp_dir().join(format!("barbar-wm-memory-{}.json", std::process::id()));
        let mut memory = model::Memory::default();
        memory.apps.insert("test.app".into(), "4".into());
        save_memory(&path, &memory).unwrap();
        assert_eq!(load_memory(&path).unwrap(), memory);
        std::fs::write(&path, b"broken").unwrap();
        assert!(load_memory(&path).is_err());
        std::fs::remove_file(path).unwrap();
    }
}

#[cfg(test)]
mod scenarios;
