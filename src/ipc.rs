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

pub type Bundle = (Config, Vec<String>);
pub type Reload = (Bundle, oneshot::Sender<()>);

pub fn load(path: &Path) -> Result<Bundle> {
    let config = Config::load(path)?;
    let dir = path.parent().unwrap_or(Path::new("."));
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
    Ok((config, sources))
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
    Query,
    Set {
        item: String,
        patch: Value,
    },
    Add {
        item: Box<crate::config::Item>,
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
    Quit,
}

pub async fn serve(
    listener: UnixListener,
    state: State,
    config: PathBuf,
    reload: mpsc::Sender<Reload>,
) -> Result<()> {
    let slots = std::sync::Arc::new(tokio::sync::Semaphore::new(16));
    loop {
        let permit = slots.clone().acquire_owned().await?;
        let (stream, _) = listener.accept().await?;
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
            Request::Query => return Ok(serde_json::to_value(state.snapshot())?),
            Request::Set { item, patch } => state.set(&item, patch)?,
            Request::Add { item } => state.add(*item)?,
            Request::Remove { item } => state.remove(&item)?,
            Request::Push { item, value } => state.push(&item, value)?,
            Request::Emit { name, data } => {
                ensure!(!name.is_empty() && name.len() <= 256, "invalid event name");
                state.emit(name, data);
            }
            Request::Reload => {
                let bundle = load(&config)?;
                let (tx, rx) = oneshot::channel();
                reload.send((bundle, tx)).await?;
                rx.await?;
            }
            Request::Quit => quit = true,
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
