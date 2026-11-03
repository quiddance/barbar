mod config;
mod ipc;
mod native;
mod plugin;
mod process;
mod state;

use anyhow::{Context, Result, ensure};
use clap::{Parser, Subcommand};
use serde_json::{Value, json};
use std::{fs::File, os::fd::AsRawFd, path::PathBuf, time::Duration};
use tokio::{sync::mpsc, task::JoinHandle};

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
    /// Start the native bar (or run the same core without windows).
    Run {
        #[arg(long)]
        headless: bool,
    },
    /// Validate TOML and compile every plugin without executing it.
    Check,
    /// Print the starter configuration.
    Init,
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
}

fn config_path(path: Option<PathBuf>) -> PathBuf {
    path.unwrap_or_else(|| {
        let root = std::env::var_os("XDG_CONFIG_HOME")
            .map(PathBuf::from)
            .unwrap_or_else(|| {
                PathBuf::from(std::env::var_os("HOME").unwrap_or_default()).join(".config")
            });
        root.join("barbar/barbar.toml")
    })
}

fn start_plugins(bundle: ipc::Bundle, state: &state::State) -> Vec<JoinHandle<()>> {
    bundle
        .0
        .plugins
        .into_iter()
        .zip(bundle.1)
        .map(|(plugin, source)| {
            let state = state.clone();
            tokio::spawn(async move {
                let name = plugin.name.clone();
                if let Err(e) = plugin::run(plugin, source, state).await {
                    eprintln!("plugin {name} stopped: {e:#}");
                }
            })
        })
        .collect()
}

async fn supervisor(
    initial: ipc::Bundle,
    state: state::State,
    mut reload: mpsc::Receiver<ipc::Reload>,
) {
    let mut plugins = start_plugins(initial, &state);
    while let Some((bundle, ack)) = reload.recv().await {
        for task in &plugins {
            task.abort();
        }
        for task in plugins.drain(..) {
            let _ = task.await;
        }
        let _ = state.update(|s| {
            s.bar = bundle.0.bar.clone();
            s.items = bundle.0.items.clone();
            Ok(())
        });
        plugins = start_plugins(bundle, &state);
        let _ = ack.send(());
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
    let config_path = config_path(cli.config);
    let command = cli.command.unwrap_or(Command::Run { headless: false });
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
    let runtime = tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .enable_all()
        .build()?;
    if let Command::Run { headless } = command {
        let bundle = initial_bundle(&config_path, explicit_config)?;
        let state = state::State::new(&bundle.0);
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
        runtime.spawn(supervisor(bundle, state.clone(), rx));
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
        _ => unreachable!(),
    };
    let response = runtime.block_on(ipc::request(value))?;
    println!("{}", serde_json::to_string_pretty(&response)?);
    Ok(())
}

fn initial_bundle(path: &std::path::Path, explicit: bool) -> Result<ipc::Bundle> {
    if !explicit && !path.try_exists()? {
        let config = config::Config::parse(include_str!("../examples/barbar.toml"))?;
        let sources = config
            .plugins
            .iter()
            .map(|p| plugin::source(p, std::path::Path::new(".")))
            .collect::<Result<_>>()?;
        Ok((config, sources))
    } else {
        ipc::load(path)
    }
}
