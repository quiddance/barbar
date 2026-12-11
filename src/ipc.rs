use crate::{config::Config, plugin, state::State};
use anyhow::{Context, Result, bail, ensure};
use serde::Deserialize;
use serde_json::{Value, json};
use std::{
    os::unix::fs::{MetadataExt, PermissionsExt},
    path::{Path, PathBuf},
    time::Duration,
};
use tokio::{
    io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader},
    net::{UnixListener, UnixStream},
    sync::{mpsc, oneshot},
};

pub type Bundle = (Config, Vec<String>, Vec<(PathBuf, u64)>);
pub type Reload = (Bundle, oneshot::Sender<std::result::Result<(), String>>);

pub fn load(path: &Path) -> Result<Bundle> {
    let mut config = Config::load(path)?;
    let dir = path.parent().unwrap_or(Path::new("."));
    let absolute = std::env::current_dir()?.join(dir);
    for plugin in &mut config.plugins {
        plugin.config_dir = absolute.clone();
    }
    let lua = mlua::Lua::new();
    let sources = config
        .plugins
        .iter()
        .map(|p| {
            let source = plugin::source(p, dir)?;
            lua.load(&source)
                .set_name(&p.name)
                .into_function()
                .with_context(|| format!("compiling {}", p.name))?;
            Ok(source)
        })
        .collect::<Result<Vec<_>>>()?;
    let assets = asset_paths(path, &config)?
        .into_iter()
        .map(|path| {
            use std::hash::{Hash, Hasher};
            let mut hash = std::collections::hash_map::DefaultHasher::new();
            if path.is_file() {
                ensure!(
                    std::fs::metadata(&path)?.len() <= 1024 * 1024,
                    "config asset exceeds 1 MiB: {}",
                    path.display()
                );
                std::fs::read(&path)?.hash(&mut hash);
            }
            Ok((path, hash.finish()))
        })
        .collect::<Result<Vec<_>>>()?;
    Ok((config, sources, assets))
}

pub fn asset_paths(path: &Path, config: &Config) -> Result<Vec<PathBuf>> {
    fn walk(
        path: PathBuf,
        seen: &mut std::collections::BTreeSet<PathBuf>,
        paths: &mut std::collections::BTreeSet<PathBuf>,
        depth: usize,
    ) -> Result<()> {
        ensure!(
            depth <= 16 && paths.len() < 4096,
            "plugin/theme tree exceeds watch limits"
        );
        if !path.exists() {
            paths.insert(path);
            return Ok(());
        }
        let canonical = path.canonicalize()?;
        paths.insert(path.clone());
        paths.insert(canonical.clone());
        if !canonical.is_dir() || !seen.insert(canonical) {
            return Ok(());
        }
        for entry in std::fs::read_dir(&path)? {
            let entry = entry?;
            let child = entry.path();
            let name = entry.file_name();
            if name.to_string_lossy().starts_with('.')
                || ["target", "node_modules"].contains(&name.to_string_lossy().as_ref())
            {
                continue;
            }
            if child.is_dir() || child.extension().is_some_and(|e| e == "lua" || e == "toml") {
                walk(child, seen, paths, depth + 1)?;
            }
        }
        Ok(())
    }
    let path = std::env::current_dir()?.join(path);
    let dir = path.parent().unwrap();
    let mut paths =
        std::collections::BTreeSet::from([path.clone(), crate::theme::path(dir, &config.theme)?]);
    let mut seen = Default::default();
    walk(dir.join("plugins"), &mut seen, &mut paths, 0)?;
    walk(dir.join("themes"), &mut seen, &mut paths, 0)?;
    for plugin in &config.plugins {
        if let Some(file) = plugin::file_path(plugin, dir) {
            walk(
                file.parent().unwrap().to_path_buf(),
                &mut seen,
                &mut paths,
                0,
            )?;
        }
    }
    Ok(paths.into_iter().collect())
}

pub fn socket_path() -> Result<PathBuf> {
    let uid = unsafe { libc::geteuid() };
    let dir = PathBuf::from(format!("/tmp/barbar-{uid}"));
    let mut builder = std::fs::DirBuilder::new();
    use std::os::unix::fs::DirBuilderExt;
    match builder.mode(0o700).create(&dir) {
        Ok(()) => (),
        Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => (),
        Err(e) => return Err(e.into()),
    }
    let meta = std::fs::symlink_metadata(&dir)?;
    ensure!(
        meta.is_dir()
            && !meta.file_type().is_symlink()
            && meta.uid() == uid
            && meta.permissions().mode() & 0o077 == 0,
        "unsafe runtime directory {}",
        dir.display()
    );
    Ok(dir.join("barbar.sock"))
}

pub fn bind(path: &Path) -> Result<UnixListener> {
    // The advisory lock prevents a second daemon from unlinking a live socket.
    UnixListener::bind(path)
        .with_context(|| format!("binding {} (is Barbar already running?)", path.display()))
}

#[derive(Deserialize)]
#[serde(tag = "command", rename_all = "snake_case", deny_unknown_fields)]
pub enum Request {
    Wm {
        action: String,
    },
    Query,
    SettingsWidgets {
        path: PathBuf,
    },
    SettingsPreview {
        path: PathBuf,
        session: String,
        #[serde(default)]
        revision: String,
        document: Option<Value>,
        theme: Option<Value>,
    },
    Permissions {
        request: String,
    },
    Set {
        item: String,
        patch: Value,
    },
    Add {
        item: Value,
    },
    Remove {
        item: String,
    },
    Push {
        item: String,
        value: f64,
    },
    Emit {
        name: String,
        #[serde(default)]
        data: Value,
    },
    Reload,
    ReloadConfig {
        path: PathBuf,
    },
    Quit,
    Animate {
        item: String,
        patch: Value,
        duration_ms: u64,
        easing: String,
        #[serde(default)]
        queue: bool,
    },
    Configure {
        patch: Value,
    },
    Move {
        item: String,
        index: usize,
    },
    Sort {
        items: Vec<String>,
    },
    Batch {
        operations: Vec<crate::state::Operation>,
    },
    Sensor {
        name: String,
    },
}

pub async fn serve(
    listener: UnixListener,
    state: State,
    config: PathBuf,
    reload: mpsc::Sender<Reload>,
) -> Result<()> {
    let slots = std::sync::Arc::new(tokio::sync::Semaphore::new(16));
    let mut maintenance = tokio::time::interval(Duration::from_secs(1));
    loop {
        let permit = slots.clone().acquire_owned().await?;
        let (stream, _) = tokio::select! {
            accepted = listener.accept() => accepted?,
            _ = maintenance.tick() => { state.expire_preview(); continue; }
        };
        let state = state.clone();
        let config = config.clone();
        let reload = reload.clone();
        tokio::spawn(async move {
            let _permit = permit;
            if let Err(e) = tokio::time::timeout(
                Duration::from_secs(10),
                handle(stream, state, config, reload),
            )
            .await
            {
                eprintln!("IPC request timed out: {e}");
            }
        });
    }
}

async fn handle(
    stream: UnixStream,
    state: State,
    config: PathBuf,
    reload: mpsc::Sender<Reload>,
) -> Result<()> {
    let (read, mut write) = stream.into_split();
    let mut bytes = Vec::new();
    BufReader::new(read)
        .take(65537)
        .read_until(b'\n', &mut bytes)
        .await?;
    let mut quit = false;
    let result = async {
        ensure!(bytes.len() <= 65536, "request exceeds 64KiB");
        let request: Request = serde_json::from_slice(&bytes)?;
        match request {
            Request::Wm { action } => return crate::wm::request(&action).await,
            Request::Query => return Ok(serde_json::to_value(state.snapshot())?),
            Request::SettingsWidgets { path } => {
                ensure!(
                    config.canonicalize()? == path.canonicalize()?,
                    "the running bar uses a different config"
                );
                let snapshot = state.snapshot();
                let owners: std::collections::BTreeMap<_, _> = snapshot
                    .items
                    .iter()
                    .filter_map(|item| {
                        item.owner_order
                            .checked_sub(1)
                            .and_then(|index| snapshot.plugin_names.get(index))
                            .map(|name| (item.name.clone(), name.clone()))
                    })
                    .collect();
                return Ok(json!({"items":snapshot.items,"owners":owners}));
            }
            Request::SettingsPreview {
                path,
                session,
                revision,
                document,
                theme,
            } => {
                ensure!(
                    config.canonicalize()? == path.canonicalize()?,
                    "The running bar uses a different config; preview is unavailable."
                );
                let candidate = document
                    .map(|document| {
                        crate::settings::preview_config(&path, &revision, document, theme)
                    })
                    .transpose()?;
                state.preview(&session, candidate)?;
            }
            Request::Set { item, patch } => state.set(&item, patch)?,
            Request::Permissions { request } => return crate::native::permissions(&request),
            Request::Add { item } => state.add_value(item)?,
            Request::Remove { item } => state.remove(&item)?,
            Request::Push { item, value } => state.push(&item, value)?,
            Request::Emit { name, data } => {
                ensure!(!name.is_empty() && name.len() <= 256, "invalid event name");
                state.emit(name, data);
            }
            Request::Reload | Request::ReloadConfig { .. } => {
                if let Request::ReloadConfig { ref path } = request {
                    ensure!(
                        config.canonicalize()? == path.canonicalize()?,
                        "the running bar uses a different config"
                    );
                }
                let bundle = load(&config)?;
                let (tx, rx) = oneshot::channel();
                reload.send((bundle, tx)).await?;
                rx.await?.map_err(anyhow::Error::msg)?;
            }
            Request::Quit => quit = true,
            Request::Animate {
                item,
                patch,
                duration_ms,
                easing,
                queue,
            } => state.animate(&item, patch, duration_ms, easing, queue)?,
            Request::Configure { patch } => state.configure(patch)?,
            Request::Move { item, index } => state.move_item(&item, index)?,
            Request::Sort { items } => state.sort(items)?,
            Request::Batch { operations } => state.batch(operations)?,
            Request::Sensor { name } => return Ok(state.sensor(&name).unwrap_or(Value::Null)),
        }
        Ok::<_, anyhow::Error>(json!({}))
    }
    .await;
    let response = match result {
        Ok(data) => json!({"ok":true, "data":data}),
        Err(e) => json!({"ok":false, "error":format!("{e:#}")}),
    };
    write
        .write_all(serde_json::to_string(&response)?.as_bytes())
        .await?;
    write.write_all(b"\n").await?;
    if quit {
        state.shutdown.send_replace(true);
    }
    Ok(())
}

pub async fn request(value: Value) -> Result<Value> {
    tokio::time::timeout(Duration::from_secs(10), async {
        let mut stream = UnixStream::connect(socket_path()?)
            .await
            .context("connecting to Barbar; start `barbar run` first")?;
        stream
            .write_all(serde_json::to_string(&value)?.as_bytes())
            .await?;
        stream.write_all(b"\n").await?;
        let mut response = String::new();
        BufReader::new(stream)
            .take(8 * 1024 * 1024)
            .read_line(&mut response)
            .await?;
        let value: Value = serde_json::from_str(&response)?;
        if value["ok"] != true {
            bail!("{}", value["error"].as_str().unwrap_or("IPC error"));
        }
        Ok(value["data"].clone())
    })
    .await
    .context("IPC timed out")?
}
