use anyhow::{Context, Result, ensure};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::{
    collections::BTreeMap,
    fs::{self, File},
    io::Write,
    os::{fd::AsRawFd, unix::fs::OpenOptionsExt},
    path::{Path, PathBuf},
    time::{Duration, SystemTime, UNIX_EPOCH},
};

const CHECK_INTERVAL: u64 = 6 * 60 * 60;
pub const INDICATOR: &str = "__barbar_plugin_updates";

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq)]
#[serde(deny_unknown_fields)]
pub struct Manifest {
    pub name: String,
    pub version: String,
    pub description: String,
}

fn version(text: &str) -> Result<[u64; 3]> {
    let parts = text
        .split('.')
        .map(|part| {
            ensure!(
                !part.is_empty()
                    && part.bytes().all(|c| c.is_ascii_digit())
                    && (part.len() == 1 || !part.starts_with('0')),
                "version must be major.minor.patch"
            );
            Ok(part.parse::<u64>()?)
        })
        .collect::<Result<Vec<_>>>()?;
    parts
        .try_into()
        .map_err(|_| anyhow::anyhow!("version must be major.minor.patch"))
}

impl Manifest {
    fn parse(text: &str) -> Result<Self> {
        ensure!(text.len() <= 65536, "manifest exceeds 64 KiB");
        let manifest: Self = toml::from_str(text).context("invalid barbar-plugin.toml")?;
        manifest.validate()?;
        Ok(manifest)
    }
    fn validate(&self) -> Result<()> {
        ensure!(
            !self.name.trim().is_empty()
                && self.name.len() <= 128
                && !self.name.chars().any(char::is_control),
            "invalid plugin name"
        );
        ensure!(
            !self.description.trim().is_empty() && self.description.len() <= 4096,
            "invalid plugin description"
        );
        version(&self.version)?;
        Ok(())
    }
}

pub fn repository(input: &str) -> Result<String> {
    let input = input
        .trim()
        .strip_prefix("https://github.com/")
        .unwrap_or(input.trim())
        .trim_end_matches('/');
    let input = input.strip_suffix(".git").unwrap_or(input);
    let parts: Vec<_> = input.split('/').collect();
    ensure!(
        parts.len() == 2
            && parts.iter().all(|part| !part.is_empty()
                && part.len() <= 100
                && part.as_bytes()[0].is_ascii_alphanumeric()
                && part
                    .bytes()
                    .all(|c| c.is_ascii_alphanumeric() || b"._-".contains(&c))),
        "use owner/repo or https://github.com/owner/repo"
    );
    Ok(input.to_ascii_lowercase())
}

#[derive(Clone, Debug, Deserialize, Serialize)]
pub struct Installed {
    #[serde(flatten)]
    pub manifest: Manifest,
    pub commit: String,
    pub available: Option<Manifest>,
    pub checked_at: Option<u64>,
    pub error: Option<String>,
}

#[derive(Clone, Deserialize, Serialize)]
#[serde(default, deny_unknown_fields)]
pub struct Registry {
    pub automatic_checks: bool,
    pub plugins: BTreeMap<String, Installed>,
}
impl Default for Registry {
    fn default() -> Self {
        Self {
            automatic_checks: true,
            plugins: BTreeMap::new(),
        }
    }
}
fn root(dir: &Path) -> PathBuf {
    dir.join(".barbar-plugins")
}
fn now() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs()
}

pub fn read(dir: &Path) -> Result<Registry> {
    let path = root(dir).join("registry.json");
    let registry: Registry = match fs::read(&path) {
        Ok(bytes) => {
            ensure!(bytes.len() <= 1024 * 1024, "plugin registry exceeds 1 MiB");
            serde_json::from_slice(&bytes)?
        }
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Registry::default(),
        Err(e) => return Err(e.into()),
    };
    ensure!(registry.plugins.len() <= 64, "too many installed plugins");
    for (repo, plugin) in &registry.plugins {
        ensure!(repository(repo)? == *repo, "invalid repository in registry");
        ensure!(
            plugin.commit.len() == 40 && plugin.commit.bytes().all(|b| b.is_ascii_hexdigit()),
            "invalid installed commit"
        );
        plugin.manifest.validate()?;
        if let Some(available) = &plugin.available {
            available.validate()?;
        }
    }
    Ok(registry)
}

fn lock(dir: &Path) -> Result<File> {
    fs::create_dir_all(root(dir))?;
    let lock = File::options()
        .read(true)
        .write(true)
        .create(true)
        .truncate(false)
        .mode(0o600)
        .open(root(dir).join("lock"))?;
    ensure!(
        unsafe { libc::flock(lock.as_raw_fd(), libc::LOCK_EX | libc::LOCK_NB) } == 0,
        "another plugin operation is saving; try again"
    );
    Ok(lock)
}
fn save(dir: &Path, registry: &Registry) -> Result<()> {
    let bytes = serde_json::to_vec_pretty(registry)?;
    ensure!(bytes.len() <= 1024 * 1024, "plugin registry exceeds 1 MiB");
    let temporary = root(dir).join("registry.tmp");
    let mut file = File::options()
        .write(true)
        .create(true)
        .truncate(true)
        .mode(0o600)
        .open(&temporary)?;
    file.write_all(&bytes)?;
    file.sync_all()?;
    fs::rename(temporary, root(dir).join("registry.json"))?;
    Ok(())
}

pub fn source_path(dir: &Path, repo: &str) -> Result<PathBuf> {
    let repo = repository(repo)?;
    let registry = read(dir)?;
    let installed = registry
        .plugins
        .get(&repo)
        .context("GitHub plugin is not installed")?;
    Ok(root(dir)
        .join(repo)
        .join(&installed.commit)
        .join("init.lua"))
}

async fn remote_manifest(repo: &str) -> Result<Manifest> {
    let text = crate::process::exec(
        vec![
            "/usr/bin/curl".into(),
            "--disable".into(),
            "--fail".into(),
            "--silent".into(),
            "--show-error".into(),
            "--proto".into(),
            "=https".into(),
            "--max-time".into(),
            "15".into(),
            "--max-filesize".into(),
            "65536".into(),
            "--header".into(),
            "Accept: application/vnd.github.raw+json".into(),
            "--user-agent".into(),
            "Barbar".into(),
            format!("https://api.github.com/repos/{repo}/contents/barbar-plugin.toml"),
        ],
        16000,
    )
    .await?;
    Manifest::parse(&text)
}

fn record_check(installed: &mut Installed, result: Result<Manifest>) -> Result<()> {
    installed.checked_at = Some(now());
    match result {
        Ok(manifest) => {
            installed.available = (version(&manifest.version)?
                > version(&installed.manifest.version)?)
            .then_some(manifest);
            installed.error = None;
        }
        Err(e) => installed.error = Some(format!("{e:#}").chars().take(2048).collect()),
    }
    Ok(())
}

pub async fn check(dir: &Path, automatic: bool) -> Result<()> {
    let registry = read(dir)?;
    if automatic && !registry.automatic_checks {
        return Ok(());
    }
    for (repo, installed) in registry.plugins {
        if automatic
            && installed
                .checked_at
                .is_some_and(|at| now().saturating_sub(at) < CHECK_INTERVAL)
        {
            continue;
        }
        if automatic && !read(dir)?.automatic_checks {
            break;
        }
        let result = remote_manifest(&repo).await;
        let _lock = lock(dir)?;
        let mut current = read(dir)?;
        if automatic && !current.automatic_checks {
            break;
        }
        if let Some(plugin) = current.plugins.get_mut(&repo)
            && plugin.commit == installed.commit
        {
            record_check(plugin, result)?;
            save(dir, &current)?;
        }
    }
    Ok(())
}

struct Stage(PathBuf);
impl Drop for Stage {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

async fn git(args: Vec<String>) -> Result<String> {
    let mut command = vec![
        "/usr/bin/git".into(),
        "-c".into(),
        "core.hooksPath=/dev/null".into(),
        "-c".into(),
        "credential.helper=".into(),
        "-c".into(),
        "core.askPass=/usr/bin/false".into(),
    ];
    command.extend(args);
    crate::process::exec(command, 60000).await
}

fn validate_tree_listing(listing: &str) -> Result<()> {
    let mut total = 0u64;
    let mut count = 0;
    for entry in listing.split('\0').filter(|s| !s.is_empty()) {
        let (metadata, path) = entry.split_once('\t').context("invalid git tree")?;
        ensure!(
            path.split('/').count() <= 16 && path.len() <= 4096,
            "plugin path exceeds tree limits"
        );
        let fields: Vec<_> = metadata.split_whitespace().collect();
        ensure!(
            fields.len() == 4 && ["100644", "100755"].contains(&fields[0]) && fields[1] == "blob",
            "plugins cannot contain symlinks or submodules"
        );
        let size: u64 = fields[3].parse()?;
        ensure!(size <= 1024 * 1024, "plugin file exceeds 1 MiB");
        total += size;
        count += 1;
        ensure!(
            count <= 1024 && total <= 10 * 1024 * 1024,
            "plugin exceeds 1024 files or 10 MiB"
        );
    }
    Ok(())
}

fn compile_lua(dir: &Path) -> Result<()> {
    for entry in fs::read_dir(dir)? {
        let path = entry?.path();
        if path.file_name().is_some_and(|n| n == ".git") {
            continue;
        }
        ensure!(
            !fs::symlink_metadata(&path)?.file_type().is_symlink(),
            "plugin symlinks are not supported"
        );
        if path.is_dir() {
            compile_lua(&path)?;
        } else if path.extension().is_some_and(|e| e == "lua") {
            mlua::Lua::new()
                .load(fs::read(&path)?)
                .set_name(path.to_string_lossy())
                .into_function()?;
        }
    }
    Ok(())
}

async fn download(dir: &Path, url: &str) -> Result<(Stage, Manifest, String)> {
    fs::create_dir_all(root(dir))?;
    let stage = Stage(root(dir).join(format!(
        ".stage-{}-{}",
        std::process::id(),
        SystemTime::now().duration_since(UNIX_EPOCH)?.as_nanos()
    )));
    git(vec![
        "clone".into(),
        "--depth=1".into(),
        "--no-tags".into(),
        "--no-checkout".into(),
        "--".into(),
        url.to_owned(),
        stage.0.to_string_lossy().into_owned(),
    ])
    .await?;
    let prefix = vec!["-C".into(), stage.0.to_string_lossy().into_owned()];
    let mut args = prefix.clone();
    args.extend(["ls-tree".into(), "-rlz".into(), "HEAD".into()]);
    validate_tree_listing(&git(args).await?)?;
    let mut args = prefix.clone();
    args.extend(["checkout".into(), "--force".into(), "HEAD".into()]);
    git(args).await?;
    let mut args = prefix;
    args.extend(["rev-parse".into(), "HEAD".into()]);
    let commit = git(args).await?.trim().to_owned();
    ensure!(
        commit.len() == 40 && commit.bytes().all(|b| b.is_ascii_hexdigit()),
        "invalid commit"
    );
    let manifest = Manifest::parse(&fs::read_to_string(stage.0.join("barbar-plugin.toml"))?)?;
    ensure!(
        stage.0.join("init.lua").is_file(),
        "plugin must contain init.lua"
    );
    compile_lua(&stage.0)?;
    Ok((stage, manifest, commit))
}

async fn install(path: &Path, input: &str, update: bool) -> Result<()> {
    let dir = path.parent().context("missing config directory")?;
    let repo = repository(input)?;
    let before = read(dir)?;
    ensure!(
        before.plugins.contains_key(&repo) == update,
        if update {
            "plugin is not installed"
        } else {
            "plugin is already installed"
        }
    );
    let revision = fs::read_to_string(path)?;
    let package = download(dir, &format!("https://github.com/{repo}.git")).await?;
    publish(path, &repo, &before, &revision, package, update)
}

fn publish(
    path: &Path,
    repo: &str,
    before: &Registry,
    revision: &str,
    package: (Stage, Manifest, String),
    update: bool,
) -> Result<()> {
    let dir = path.parent().context("missing config directory")?;
    let (stage, manifest, commit) = package;
    let _lock = lock(dir)?;
    let mut registry = read(dir)?;
    ensure!(
        registry.plugins.get(repo).map(|p| &p.commit)
            == before.plugins.get(repo).map(|p| &p.commit),
        "plugin changed during download; try again"
    );
    if let Some(old) = registry.plugins.get(repo) {
        ensure!(
            version(&manifest.version)? > version(&old.manifest.version)?,
            "repository does not contain a newer version"
        );
    }
    ensure!(
        registry.plugins.len() < 64 || update,
        "too many installed plugins"
    );
    let destination = root(dir).join(repo).join(&commit);
    ensure!(
        !destination.exists(),
        "this commit is already stored; refusing to overwrite it"
    );
    fs::create_dir_all(destination.parent().unwrap())?;
    fs::rename(&stage.0, &destination)?;
    let previous = registry.clone();
    registry.plugins.insert(
        repo.to_owned(),
        Installed {
            manifest,
            commit,
            available: None,
            checked_at: None,
            error: None,
        },
    );
    if let Err(error) = save(dir, &registry) {
        let _ = fs::remove_dir_all(&destination);
        return Err(error);
    }
    if !update {
        let result = (|| -> Result<()> {
            let mut document: toml::Table = toml::from_str(revision)?;
            let plugins = document
                .entry("plugins")
                .or_insert_with(|| toml::Value::Array(vec![]))
                .as_array_mut()
                .context("plugins must be an array")?;
            let source = format!("github:{repo}");
            if !plugins
                .iter()
                .any(|p| p.get("source").and_then(|v| v.as_str()) == Some(&source))
            {
                plugins.push(toml::Value::try_from(
                    json!({"name":repo,"source":source,"interval_ms":60000}),
                )?);
            }
            let text = toml::to_string_pretty(&document)?;
            crate::config::Config::parse_in(&text, Some(dir))?;
            crate::settings::replace(path, revision, &text)
        })();
        if let Err(e) = result {
            save(dir, &previous)?;
            let _ = fs::remove_dir_all(&destination);
            return Err(e);
        }
    }
    Ok(())
}

pub async fn handle(request: Value, path: &Path) -> Result<Value> {
    let dir = path.parent().context("missing config directory")?;
    let action = request["action"].as_str().context("missing action")?;
    let mut message = None;
    match action {
        "plugin_status" => (),
        "plugin_check" => check(dir, false).await?,
        "plugin_auto_check" => {
            let enabled = request["enabled"]
                .as_bool()
                .context("enabled must be a boolean")?;
            let _lock = lock(dir)?;
            let mut registry = read(dir)?;
            registry.automatic_checks = enabled;
            save(dir, &registry)?;
        }
        "plugin_install" | "plugin_update" => {
            install(
                path,
                request["repository"]
                    .as_str()
                    .context("missing repository")?,
                action == "plugin_update",
            )
            .await?;
            if crate::ipc::socket_path()?.exists() {
                let result = crate::ipc::request(
                    json!({"command":"reload_config", "path":path.canonicalize()?}),
                )
                .await;
                if let Err(e) = result {
                    message = Some(format!("Saved to disk; running bar was not updated: {e:#}"));
                }
            }
        }
        _ => anyhow::bail!("unknown plugin action"),
    }
    let mut status = serde_json::to_value(read(dir)?)?;
    status["message"] = json!(message);
    Ok(status)
}

pub async fn background(path: PathBuf, state: crate::state::State) {
    let dir = path.parent().unwrap();
    let mut timer = tokio::time::interval(Duration::from_secs(5));
    let mut checking: Option<tokio::task::JoinHandle<()>> = None;
    loop {
        timer.tick().await;
        if let Ok(registry) = read(dir) {
            let count = registry
                .plugins
                .values()
                .filter(|p| p.available.is_some())
                .count();
            let _ = state.update(|s| {
                s.plugin_updates = count;
                Ok(())
            });
            if registry.automatic_checks
                && checking.as_ref().is_none_or(|task| task.is_finished())
                && registry.plugins.values().any(|p| {
                    p.checked_at
                        .is_none_or(|at| now().saturating_sub(at) >= CHECK_INTERVAL)
                })
            {
                let dir = dir.to_path_buf();
                checking = Some(tokio::spawn(async move {
                    if let Err(e) = check(&dir, true).await {
                        eprintln!("plugin update check: {e:#}");
                    }
                }));
            }
        }
    }
}

#[derive(clap::Subcommand)]
pub enum Action {
    Install {
        repository: String,
    },
    Update {
        repository: String,
    },
    List,
    Check,
    AutoCheck {
        #[arg(action = clap::ArgAction::Set)]
        enabled: bool,
    },
}
pub fn request(action: Action) -> Value {
    match action {
        Action::Install { repository } => {
            json!({"action":"plugin_install","repository":repository})
        }
        Action::Update { repository } => json!({"action":"plugin_update","repository":repository}),
        Action::List => json!({"action":"plugin_status"}),
        Action::Check => json!({"action":"plugin_check"}),
        Action::AutoCheck { enabled } => json!({"action":"plugin_auto_check","enabled":enabled}),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    fn manifest(version: &str) -> Manifest {
        Manifest {
            name: "Weather".into(),
            version: version.into(),
            description: "Weather in your bar".into(),
        }
    }
    fn installed() -> Installed {
        Installed {
            manifest: manifest("1.9.0"),
            commit: "a".repeat(40),
            available: None,
            checked_at: None,
            error: None,
        }
    }
    fn temp() -> PathBuf {
        let dir = std::env::temp_dir().join(format!(
            "barbar-plugins-test-{}-{}",
            std::process::id(),
            SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        fs::create_dir_all(&dir).unwrap();
        dir
    }
    #[test]
    fn validates_repository_manifest_and_numeric_versions() {
        assert_eq!(
            repository("https://github.com/Owner/Repo.git/").unwrap(),
            "owner/repo"
        );
        for bad in [
            "../repo",
            "owner/..",
            "owner/repo/branch",
            "http://github.com/a/b",
            "https://evil.test/a/b",
            "a/b?x",
            "a/b#x",
            "-a/b",
            "a/b;echo",
        ] {
            assert!(repository(bad).is_err(), "{bad}");
        }
        for bad in ["", "1.0", "1.2.3.4", "01.0.0", "-1.2.3", "1.0.0;exit"] {
            assert!(version(bad).is_err(), "{bad}");
        }
        assert!(version("1.10.0").unwrap() > version("1.9.0").unwrap());
        assert!(Manifest::parse("name='weather'\nversion='1.0.0'").is_err());
        assert!(Manifest::parse("name=''\nversion='1.0.0'\ndescription='Weather'").is_err());
    }
    #[test]
    fn checks_preserve_known_updates_on_network_failure_and_never_install() {
        let mut plugin = installed();
        record_check(&mut plugin, Ok(manifest("1.10.0"))).unwrap();
        assert_eq!(plugin.available.as_ref().unwrap().version, "1.10.0");
        record_check(&mut plugin, Err(anyhow::anyhow!("offline"))).unwrap();
        assert_eq!(plugin.available.as_ref().unwrap().version, "1.10.0");
        assert!(plugin.error.is_some());
        record_check(&mut plugin, Err(anyhow::anyhow!("x".repeat(4096)))).unwrap();
        assert_eq!(plugin.error.as_ref().unwrap().len(), 2048);
        assert_eq!(plugin.manifest.version, "1.9.0");
        assert_eq!(plugin.commit, "a".repeat(40));
        for v in ["1.9.0", "1.8.9"] {
            record_check(&mut plugin, Ok(manifest(v))).unwrap();
            assert!(plugin.available.is_none());
            assert!(plugin.error.is_none());
        }
    }
    #[tokio::test]
    async fn registry_roundtrip_preferences_locking_and_disabled_checks() {
        let dir = temp();
        assert!(read(&dir).unwrap().automatic_checks);
        let mut registry = Registry::default();
        registry.plugins.insert("owner/repo".into(), installed());
        {
            let _lock = lock(&dir).unwrap();
            assert!(lock(&dir).is_err());
            save(&dir, &registry).unwrap();
        }
        assert_eq!(
            source_path(&dir, "owner/repo").unwrap(),
            root(&dir)
                .join("owner/repo")
                .join("a".repeat(40))
                .join("init.lua")
        );
        let path = dir.join("barbar.toml");
        handle(json!({"action":"plugin_auto_check","enabled":false}), &path)
            .await
            .unwrap();
        check(&dir, true).await.unwrap();
        let registry = read(&dir).unwrap();
        assert!(!registry.automatic_checks);
        assert!(registry.plugins["owner/repo"].checked_at.is_none());
        assert!(
            handle(
                json!({"action":"plugin_auto_check","enabled":"false"}),
                &path
            )
            .await
            .is_err()
        );
        let mut registry = registry;
        registry.plugins.get_mut("owner/repo").unwrap().commit = "../../escape".into();
        save(&dir, &registry).unwrap();
        assert!(read(&dir).is_err());
        fs::remove_dir_all(dir).unwrap();
    }
    #[tokio::test]
    async fn downloads_and_validates_a_real_git_checkout_without_executing_lua() {
        let dir = temp();
        let origin = dir.join("origin");
        fs::create_dir(&origin).unwrap();
        let run = |args: Vec<&str>| {
            let mut command = vec!["-C".to_string(), origin.to_string_lossy().into_owned()];
            command.extend(args.into_iter().map(str::to_owned));
            git(command)
        };
        run(vec!["init", "--quiet"]).await.unwrap();
        fs::write(
            origin.join("barbar-plugin.toml"),
            "name='Test'\nversion='1.0.0'\ndescription='Test package'",
        )
        .unwrap();
        fs::write(
            origin.join("init.lua"),
            "error('must not execute during installation')",
        )
        .unwrap();
        run(vec!["add", "."]).await.unwrap();
        run(vec![
            "-c",
            "user.name=Test",
            "-c",
            "user.email=test@example.invalid",
            "-c",
            "commit.gpgsign=false",
            "commit",
            "--quiet",
            "-m",
            "fixture",
        ])
        .await
        .unwrap();
        let url = format!("file://{}", origin.display());
        let (stage, manifest, commit) = download(&dir, &url).await.unwrap();
        assert_eq!(manifest.version, "1.0.0");
        assert_eq!(commit.len(), 40);
        assert!(stage.0.join("init.lua").is_file());
        drop(stage);
        std::os::unix::fs::symlink("/etc/passwd", origin.join("escape")).unwrap();
        run(vec!["add", "."]).await.unwrap();
        run(vec![
            "-c",
            "user.name=Test",
            "-c",
            "user.email=test@example.invalid",
            "-c",
            "commit.gpgsign=false",
            "commit",
            "--quiet",
            "-m",
            "unsafe",
        ])
        .await
        .unwrap();
        assert!(download(&dir, &url).await.is_err());
        assert!(fs::read_dir(root(&dir)).unwrap().all(|e| {
            !e.unwrap()
                .file_name()
                .to_string_lossy()
                .starts_with(".stage-")
        }));
        fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn publishes_one_plugin_preserves_old_versions_and_rolls_back_conflicts() {
        let dir = temp();
        let path = dir.join("barbar.toml");
        fs::write(&path, "theme='default'\n").unwrap();
        let package = |v: &str, hash: char| {
            let stage = Stage(dir.join(format!("stage-{hash}")));
            fs::create_dir(&stage.0).unwrap();
            fs::write(stage.0.join("init.lua"), "local bar = require('barbar')").unwrap();
            (stage, manifest(v), hash.to_string().repeat(40))
        };
        let empty = read(&dir).unwrap();
        publish(
            &path,
            "owner/repo",
            &empty,
            &fs::read_to_string(&path).unwrap(),
            package("1.0.0", 'a'),
            false,
        )
        .unwrap();
        let old_path = source_path(&dir, "owner/repo").unwrap();
        let config = crate::ipc::load(&path).unwrap().0;
        assert_eq!(config.plugins[0].source, "github:owner/repo");
        assert_eq!(config.plugins[0].name, "owner/repo");
        let original = fs::read_to_string(&path).unwrap();
        let before = read(&dir).unwrap();
        publish(
            &path,
            "owner/repo",
            &before,
            &original,
            package("1.1.0", 'b'),
            true,
        )
        .unwrap();
        assert!(old_path.exists());
        assert_ne!(source_path(&dir, "owner/repo").unwrap(), old_path);
        assert_eq!(fs::read_to_string(&path).unwrap(), original);
        assert!(
            publish(
                &path,
                "owner/repo",
                &before,
                &original,
                package("2.0.0", 'c'),
                true
            )
            .is_err()
        );
        let before = read(&dir).unwrap();
        assert!(
            publish(
                &path,
                "owner/repo",
                &before,
                &original,
                package("1.0.0", 'd'),
                true
            )
            .is_err()
        );
        // A failed install must preserve both external config edits and newer registry preferences.
        let mut changed = before.clone();
        changed.automatic_checks = false;
        save(&dir, &changed).unwrap();
        fs::write(&path, format!("{original}\n# edited externally")).unwrap();
        assert!(
            publish(
                &path,
                "owner/other",
                &before,
                &original,
                package("1.0.0", 'e'),
                false
            )
            .is_err()
        );
        let after = read(&dir).unwrap();
        assert!(!after.automatic_checks);
        assert_eq!(after.plugins.len(), 1);
        assert_eq!(after.plugins["owner/repo"].manifest.version, "1.1.0");
        assert!(
            fs::read_to_string(&path)
                .unwrap()
                .ends_with("# edited externally")
        );
        assert!(!root(&dir).join("owner/other").join("e".repeat(40)).exists());
        fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn rejects_unsafe_trees_and_invalid_lua() {
        assert!(validate_tree_listing("100644 blob abc 20\tinit.lua\0").is_ok());
        for bad in [
            "120000 blob abc 20\tlink\0",
            "160000 commit abc -\tmodule\0",
            "100644 blob abc 1048577\tbig\0",
        ] {
            assert!(validate_tree_listing(bad).is_err());
        }
        let dir = temp();
        fs::write(dir.join("init.lua"), "local x = 1").unwrap();
        compile_lua(&dir).unwrap();
        fs::write(dir.join("init.lua"), "this is not lua!").unwrap();
        assert!(compile_lua(&dir).is_err());
        fs::write(dir.join("init.lua"), "").unwrap();
        std::os::unix::fs::symlink("/etc/passwd", dir.join("escape")).unwrap();
        assert!(compile_lua(&dir).is_err());
        fs::remove_dir_all(dir).unwrap();
    }
}
