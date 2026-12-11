mod config;
mod ipc;
mod native;
mod plugin;
mod plugin_manager;
mod process;
mod service;
mod settings;
mod state;
mod theme;
mod wm;

use anyhow::{Context, Result, ensure};
use clap::{Parser, Subcommand};
use serde_json::{Value, json};
use std::{fs::File, os::fd::AsRawFd, path::PathBuf, time::Duration};
use tokio::{sync::mpsc, task::JoinHandle};

type ActiveBundle = std::sync::Arc<std::sync::RwLock<ipc::Bundle>>;

#[derive(Parser)]
#[command(version, about)]
struct Cli {
    #[arg(short, long, global = true)]
    config: Option<PathBuf>,
    #[command(subcommand)]
    command: Option<Command>,
}

#[derive(Subcommand)]
enum Command {
    /// Install GitHub plugins and manage their updates.
    Plugin {
        #[command(subcommand)]
        action: plugin_manager::Action,
    },
    /// Open native settings for the default configuration.
    Settings,
    /// Control the optional built-in window manager; use simulate for a safe demo.
    Wm {
        #[arg(trailing_var_arg = true)]
        action: Vec<String>,
    },
    #[command(hide = true)]
    NativeWm {
        #[arg(long)]
        recover: bool,
    },
    #[command(hide = true)]
    NativeFanSession {
        socket: String,
    },
    #[command(hide = true)]
    NativeBluetooth {
        #[arg(value_parser=["status", "scan", "power:on", "power:off"])]
        operation: String,
    },
    /// Start the native bar (or run the same core without windows).
    Run {
        #[arg(long)]
        headless: bool,
    },
    /// Validate TOML and compile every plugin without executing it.
    Check,
    /// Print the starter configuration.
    Init,
    /// Manage starting Barbar at login using launchd.
    Service {
        #[command(subcommand)]
        action: service::Action,
    },
    /// Query permissions, or explicitly request accessibility / screen-capture access.
    Permissions {
        #[arg(value_parser=["accessibility", "screen-capture", "bluetooth", "location"])]
        request: Option<String>,
    },
    /// Query the live bar and its items as JSON.
    Query,
    /// Patch one item using a JSON object.
    Set {
        item: String,
        patch: String,
    },
    /// Add an item using a JSON object.
    Add {
        item: String,
    },
    Remove {
        item: String,
    },
    Push {
        item: String,
        value: f64,
    },
    /// Publish an event to plugins.
    Emit {
        name: String,
        #[arg(default_value = "{}")]
        data: String,
    },
    /// Validate and reload config, keeping the running config on validation failure.
    Reload,
    /// Stop the running daemon and close its windows.
    Quit,
    /// Animate numeric or color item properties using native interpolation.
    Animate {
        item: String,
        patch: String,
        #[arg(long, default_value_t = 200)]
        duration: u64,
        #[arg(long, default_value = "ease_in_out")]
        easing: String,
        #[arg(long)]
        queue: bool,
    },
    /// Patch live bar settings using JSON.
    Configure {
        patch: String,
    },
    /// Move an item to a one-based index.
    Move {
        item: String,
        index: usize,
    },
    /// Reorder all items (name every item exactly once).
    Sort {
        items: Vec<String>,
    },
    /// Apply a JSON array of operations atomically.
    Batch {
        operations: String,
    },
    /// Read the latest native sensor value (power, audio, network, media).
    Sensor {
        name: String,
    },
}

fn config_path(path: Option<PathBuf>) -> PathBuf {
    path.unwrap_or_else(|| {
        let root = std::env::var_os("XDG_CONFIG_HOME")
            .map(PathBuf::from)
            .filter(|path| path.is_absolute())
            .unwrap_or_else(|| {
                PathBuf::from(std::env::var_os("HOME").unwrap_or_default()).join(".config")
            });
        root.join("barbar/barbar.toml")
    })
}

struct PreparedPlugins {
    tasks: Vec<JoinHandle<()>>,
    resume: Vec<tokio::sync::oneshot::Sender<()>>,
}
impl PreparedPlugins {
    fn activate(self) -> Vec<JoinHandle<()>> {
        for resume in self.resume {
            let _ = resume.send(());
        }
        self.tasks
    }
}

async fn start_plugins(bundle: ipc::Bundle, state: &state::State) -> Result<PreparedPlugins> {
    let mut receivers = Vec::new();
    let mut tasks = Vec::new();
    for (index, (plugin, source)) in bundle.0.plugins.into_iter().zip(bundle.1).enumerate() {
        let state = state.clone().with_owner(index + 1);
        let (tx, rx) = tokio::sync::oneshot::channel();
        receivers.push(rx);
        tasks.push(tokio::spawn(async move {
            let name = plugin.name.clone();
            if let Err(e) = plugin::run(plugin, source, state, Some(tx)).await {
                eprintln!("plugin {name} stopped: {e:#}");
            }
        }));
    }
    let ready = tokio::time::timeout(Duration::from_secs(6), async {
        let mut activation = Vec::new();
        for receiver in receivers {
            activation.push(
                receiver
                    .await
                    .context("plugin failed before initialization completed")?
                    .map_err(anyhow::Error::msg)?,
            );
        }
        Ok::<_, anyhow::Error>(activation)
    })
    .await;
    let result = ready
        .context("plugin initialization deadline exceeded")
        .and_then(|r| r);
    let activation = match result {
        Ok(activation) => activation,
        Err(error) => {
            for task in &tasks {
                task.abort();
            }
            for task in tasks {
                let _ = task.await;
            }
            return Err(error);
        }
    };
    Ok(PreparedPlugins {
        tasks,
        resume: activation,
    })
}

async fn supervisor(
    mut plugins: Vec<JoinHandle<()>>,
    state: state::State,
    mut reload: mpsc::Receiver<ipc::Reload>,
    config_path: PathBuf,
    active: ActiveBundle,
) {
    while let Some((bundle, ack)) = reload.recv().await {
        let stage = state.staged(&bundle.0);
        let next = match start_plugins(bundle.clone(), &stage).await {
            Ok(tasks) => tasks,
            Err(e) => {
                let _ = ack.send(Err(format!("{e:#}")));
                continue;
            }
        };
        for task in &plugins {
            task.abort();
        }
        for task in plugins.drain(..) {
            let _ = task.await;
        }
        let result = state.activate(&stage).map_err(|e| e.to_string());
        plugins = next.activate();
        wm::configure(config_path.clone(), bundle.0.clone());
        *active.write().unwrap() = bundle.clone();
        native::watch_paths(&watched_paths(&config_path, &bundle));
        let _ = ack.send(result);
    }
    for task in plugins {
        task.abort();
    }
}

struct SocketGuard(PathBuf);
impl Drop for SocketGuard {
    fn drop(&mut self) {
        let _ = std::fs::remove_file(&self.0);
    }
}

fn main() -> Result<()> {
    let cli = Cli::parse();
    let explicit_config = cli.config.is_some();
    let service_config = cli.config.clone();
    let config_path = config_path(cli.config);
    let command = cli.command.unwrap_or(Command::Run { headless: false });
    if matches!(command, Command::Settings) {
        ensure!(
            !explicit_config,
            "settings edits the default config; omit --config"
        );
        return settings::run();
    }
    if let Command::NativeWm { recover } = command {
        return wm::run(&config_path, recover);
    }
    if let Command::Wm { ref action } = command {
        if action == &["doctor"] {
            let mut data = if ipc::socket_path()?.exists() {
                tokio::runtime::Builder::new_current_thread()
                    .enable_all()
                    .build()?
                    .block_on(ipc::request(json!({"command":"wm","action":"doctor"})))?
            } else {
                let mut value = wm::doctor()?;
                value["context"] = json!("cli-only; permission may differ from the running app");
                value
            };
            if data.get("context").is_none() {
                data["context"] = json!("running Barbar app");
            }
            println!("{}", serde_json::to_string_pretty(&data)?);
            return Ok(());
        }
        if action == &["recover"] {
            return wm::run(&config_path, true);
        }
        if action == &["simulate"] {
            println!("{}", serde_json::to_string_pretty(&wm::simulate()?)?);
            return Ok(());
        }
    }
    if let Command::NativeFanSession { socket } = command {
        return native::fan_session(&socket);
    }
    if let Command::NativeBluetooth { operation } = command {
        println!("{}", native::bluetooth_helper(&operation)?);
        return Ok(());
    }
    if let Command::Service { action } = command {
        return service::run(action, service_config);
    }
    if matches!(command, Command::Init) {
        print!("{}", include_str!("../examples/barbar.toml"));
        return Ok(());
    }
    if matches!(command, Command::Check) {
        let bundle = initial_bundle(&config_path, explicit_config)?;
        println!(
            "Valid: {} items, {} plugins",
            bundle.0.items.len(),
            bundle.0.plugins.len()
        );
        return Ok(());
    }
    if let Command::Permissions { request } = command {
        let data = if ipc::socket_path()?.exists() {
            tokio::runtime::Builder::new_current_thread()
                .enable_all()
                .build()?
                .block_on(ipc::request(
                    json!({"command":"permissions","request":request.as_deref().unwrap_or("")}),
                ))?
        } else {
            native::permissions(request.as_deref().unwrap_or(""))?
        };
        println!("{}", serde_json::to_string_pretty(&data)?);
        return Ok(());
    }
    let mut builder = if matches!(command, Command::Run { .. }) {
        let mut builder = tokio::runtime::Builder::new_multi_thread();
        builder.worker_threads(2);
        builder
    } else {
        tokio::runtime::Builder::new_current_thread()
    };
    let runtime = builder.enable_all().build()?;
    if let Command::Plugin { action } = command {
        initial_bundle(&config_path, explicit_config)?;
        let result = runtime.block_on(plugin_manager::handle(
            plugin_manager::request(action),
            &config_path,
        ))?;
        println!("{}", serde_json::to_string_pretty(&result)?);
        return Ok(());
    }
    if let Command::Run { headless } = command {
        settings::use_config(config_path.clone());
        let bundle = initial_bundle(&config_path, explicit_config)?;
        let state = state::State::new(&bundle.0);
        native::initialize(state.clone());
        let socket = ipc::socket_path()?;
        let lock = File::options()
            .read(true)
            .write(true)
            .create(true)
            .truncate(false)
            .open(socket.with_extension("lock"))?;
        ensure!(
            unsafe { libc::flock(lock.as_raw_fd(), libc::LOCK_EX | libc::LOCK_NB) } == 0,
            "Barbar is already running"
        );
        match std::fs::remove_file(&socket) {
            Ok(()) => (),
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => (),
            Err(e) => return Err(e.into()),
        }
        let _guard = SocketGuard(socket.clone());
        let _enter = runtime.enter();
        let listener = ipc::bind(&socket)?;
        let (tx, rx) = mpsc::channel(1);
        let plugins = runtime
            .block_on(start_plugins(bundle.clone(), &state))?
            .activate();
        native::watch_paths(&watched_paths(&config_path, &bundle));
        if !headless {
            wm::start(config_path.clone(), bundle.0.clone(), state.clone());
        }
        let active = std::sync::Arc::new(std::sync::RwLock::new(bundle));
        runtime.spawn(plugin_manager::background(
            config_path.clone(),
            state.clone(),
        ));
        runtime.spawn(watch_config(
            config_path.clone(),
            state.clone(),
            tx.clone(),
            active.clone(),
        ));
        runtime.spawn(supervisor(
            plugins,
            state.clone(),
            rx,
            config_path.clone(),
            active,
        ));
        let server_state = state.clone();
        let shutdown_on_failure = state.shutdown.clone();
        runtime.spawn(async move {
            if let Err(e) = ipc::serve(listener, server_state, config_path, tx).await {
                eprintln!("IPC server stopped: {e:#}");
                shutdown_on_failure.send_replace(true);
            }
        });
        let (quit_tx, quit_rx) = tokio::sync::oneshot::channel();
        let mut shutdown = state.shutdown.subscribe();
        runtime.spawn(async move {
            let mut term =
                tokio::signal::unix::signal(tokio::signal::unix::SignalKind::terminate())
                    .expect("SIGTERM handler");
            tokio::select! { _ = tokio::signal::ctrl_c() => (), _ = term.recv() => (), _ = shutdown.changed() => () }
            wm::stop().await;
            native::stop();
            let _ = quit_tx.send(());
        });
        if headless {
            println!(
                "Barbar running without windows; socket {}",
                socket.display()
            );
            runtime.block_on(async {
                let _ = quit_rx.await;
            });
        } else {
            let s = state.clone();
            let mut changed = state.changed.subscribe();
            runtime.spawn(async move {
                while changed.changed().await.is_ok() {
                    // Coalesce bursts of item mutations into one main-thread redraw.
                    tokio::time::sleep(Duration::from_millis(8)).await;
                    changed.borrow_and_update();
                    native::update(&s);
                }
            });
            native::run(state)?;
        }
        drop(_enter);
        runtime.shutdown_timeout(Duration::from_secs(2));
        return Ok(());
    }
    let value: Value = match command {
        Command::Query => json!({"command":"query"}),
        Command::Wm { action } => {
            json!({"command":"wm", "action":if action.is_empty() {"query".into()} else {action.join(" ")}})
        }
        Command::Set { item, patch } => {
            json!({"command":"set", "item":item, "patch":serde_json::from_str::<Value>(&patch).context("invalid JSON patch")?})
        }
        Command::Add { item } => {
            json!({"command":"add", "item":serde_json::from_str::<Value>(&item)?})
        }
        Command::Remove { item } => json!({"command":"remove", "item":item}),
        Command::Push { item, value } => json!({"command":"push", "item":item, "value":value}),
        Command::Emit { name, data } => {
            json!({"command":"emit", "name":name, "data":serde_json::from_str::<Value>(&data)?})
        }
        Command::Reload => json!({"command":"reload"}),
        Command::Quit => json!({"command":"quit"}),
        Command::Animate {
            item,
            patch,
            duration,
            easing,
            queue,
        } => {
            json!({"command":"animate", "item":item, "patch":serde_json::from_str::<Value>(&patch)?, "duration_ms":duration, "easing":easing, "queue":queue})
        }
        Command::Configure { patch } => {
            json!({"command":"configure", "patch":serde_json::from_str::<Value>(&patch)?})
        }
        Command::Move { item, index } => json!({"command":"move", "item":item, "index":index}),
        Command::Sort { items } => json!({"command":"sort", "items":items}),
        Command::Batch { operations } => {
            json!({"command":"batch", "operations":serde_json::from_str::<Value>(&operations)?})
        }
        Command::Sensor { name } => json!({"command":"sensor", "name":name}),
        _ => unreachable!(),
    };
    let response = runtime.block_on(ipc::request(value))?;
    println!("{}", serde_json::to_string_pretty(&response)?);
    Ok(())
}

fn initial_bundle(path: &std::path::Path, explicit: bool) -> Result<ipc::Bundle> {
    if !explicit && !path.try_exists()? {
        use std::io::Write;
        let dir = path.parent().context("config directory missing")?;
        std::fs::create_dir_all(dir.join("plugins"))?;
        std::fs::create_dir_all(dir.join("themes"))?;
        let mut files = vec![
            (dir.join("themes/default.toml"), theme::DEFAULT),
            (dir.join("themes/light.toml"), theme::LIGHT),
        ];
        for name in config::BUILTINS {
            files.push((
                dir.join("plugins").join(format!("{name}.lua")),
                config::builtin(name).unwrap(),
            ));
        }
        files.push((path.to_path_buf(), include_str!("../examples/barbar.toml")));
        for (path, contents) in files {
            match File::options().write(true).create_new(true).open(&path) {
                Ok(mut file) => file.write_all(contents.as_bytes())?,
                Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => (),
                Err(e) => return Err(e.into()),
            }
        }
    }
    ipc::load(path)
}

fn watched_paths(config: &std::path::Path, bundle: &ipc::Bundle) -> Vec<PathBuf> {
    if !bundle.0.auto_reload {
        return vec![];
    }
    let _ = config;
    bundle.2.iter().map(|(path, _)| path.clone()).collect()
}

async fn watch_config(
    path: PathBuf,
    state: state::State,
    reload: mpsc::Sender<ipc::Reload>,
    active: ActiveBundle,
) {
    let mut events = state.events.subscribe();
    loop {
        let Ok(event) = events.recv().await else {
            continue;
        };
        if event.name != "config.changed" {
            continue;
        }
        tokio::time::sleep(Duration::from_millis(150)).await;
        while events.try_recv().is_ok() {}
        let load_path = path.clone();
        let result = tokio::task::spawn_blocking(move || ipc::load(&load_path)).await;
        let mut next_paths = vec![];
        match result {
            Ok(Ok(bundle)) => {
                next_paths = watched_paths(&path, &bundle);
                let next = serde_json::to_string(&bundle).unwrap();
                let fingerprint = serde_json::to_string(&*active.read().unwrap()).unwrap();
                if next != fingerprint {
                    let (tx, rx) = tokio::sync::oneshot::channel();
                    if reload.send((bundle.clone(), tx)).await.is_err() {
                        return;
                    }
                    match rx.await {
                        Ok(Ok(())) => (),
                        result => eprintln!("automatic reload rejected: {result:?}"),
                    }
                }
            }
            result => eprintln!("automatic reload rejected: {result:?}"),
        }
        let previous = active.read().unwrap().clone();
        if previous.0.auto_reload {
            next_paths.extend(watched_paths(&path, &previous));
            // New helper files must remain watched even if their first save is invalid.
            if let Ok(paths) = ipc::asset_paths(&path, &previous.0) {
                next_paths.extend(paths);
            }
            next_paths.sort();
            next_paths.dedup();
            native::watch_paths(&next_paths);
        }
    }
}
