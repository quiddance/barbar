use anyhow::{Context, Result, ensure};
use serde_json::{Value, json};
use std::{
    fs::{self, File},
    io::Write,
    os::{fd::AsRawFd, unix::fs::OpenOptionsExt},
    path::Path,
};

static CONFIG_PATH: std::sync::OnceLock<std::path::PathBuf> = std::sync::OnceLock::new();

#[unsafe(no_mangle)]
pub static BARBAR_APP_ICON: [u8; include_bytes!("../native/assets/Barbar.icns").len()] =
    *include_bytes!("../native/assets/Barbar.icns");
#[unsafe(no_mangle)]
pub static BARBAR_APP_ICON_LEN: usize = BARBAR_APP_ICON.len();

pub fn use_config(path: std::path::PathBuf) {
    let _ = CONFIG_PATH.set(path);
}

pub fn run() -> Result<()> {
    #[cfg(target_os = "macos")]
    unsafe {
        unsafe extern "C" {
            fn barbar_settings_run();
        }
        barbar_settings_run();
        Ok(())
    }
    #[cfg(not(target_os = "macos"))]
    anyhow::bail!("settings requires macOS")
}

fn document(source: &str) -> Result<Value> {
    Ok(serde_json::to_value(toml::from_str::<toml::Table>(
        source,
    )?)?)
}

fn serialize(value: &Value) -> Result<String> {
    let table: toml::Table = serde_json::from_value(value.clone())?;
    Ok(toml::to_string_pretty(&table)?)
}

fn read(path: &Path) -> Result<String> {
    match fs::read_to_string(path) {
        Ok(text) => {
            ensure!(text.len() <= 1024 * 1024, "settings file exceeds 1 MiB");
            Ok(text)
        }
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(String::new()),
        Err(e) => Err(e.into()),
    }
}

// Keep the exact previous file, and never expose a partially written config to the watcher.
pub(crate) fn replace(path: &Path, expected: &str, contents: &str) -> Result<()> {
    let path = if path.exists() {
        path.canonicalize()?
    } else {
        path.to_path_buf()
    };
    let lock = File::options()
        .read(true)
        .write(true)
        .create(true)
        .truncate(false)
        .mode(0o600)
        .open(path.with_extension("settings-lock"))?;
    ensure!(
        unsafe { libc::flock(lock.as_raw_fd(), libc::LOCK_EX) } == 0,
        "locking settings file"
    );
    ensure!(
        read(&path)? == expected,
        "This file changed outside Settings. Your draft has been kept. To use the latest file, close Settings, discard the unsaved changes, and reopen Settings."
    );
    let temporary = path.with_extension(format!("{}.tmp", std::process::id()));
    let mut created = false;
    let result = (|| -> Result<()> {
        let mut file = File::options()
            .write(true)
            .create_new(true)
            .mode(0o600)
            .open(&temporary)?;
        created = true;
        if path.exists() {
            file.set_permissions(fs::metadata(&path)?.permissions())?;
        }
        file.write_all(contents.as_bytes())?;
        file.sync_all()?;
        if path.exists() {
            let backup = path.with_extension("toml.bak");
            if let Ok(metadata) = fs::symlink_metadata(&backup) {
                ensure!(
                    metadata.is_file() && !metadata.file_type().is_symlink(),
                    "backup must be a regular file"
                );
            }
            fs::copy(&path, backup)?;
        }
        // Also detect edits made by an editor that does not participate in our lock.
        ensure!(
            read(&path)? == expected,
            "File changed while saving. Close Settings, discard the unsaved changes, and reopen Settings to use the latest file."
        );
        fs::rename(&temporary, &path)?;
        Ok(())
    })();
    if created {
        let _ = fs::remove_file(temporary);
    }
    result
}

fn validate_config(text: &str, dir: &Path) -> Result<crate::config::Config> {
    let config = crate::config::Config::parse_in(text, Some(dir))?;
    let lua = mlua::Lua::new();
    for plugin in &config.plugins {
        lua.load(crate::plugin::source(plugin, dir)?)
            .set_name(&plugin.name)
            .into_function()?;
    }
    Ok(config)
}

fn validate_theme(name: &str, text: &str) -> Result<crate::theme::Theme> {
    let theme = crate::theme::Theme::parse(name, text)?;
    let mut value = json!({});
    theme.apply(&mut value)?;
    let mut config: crate::config::Config = serde_json::from_value(value)?;
    config.theme_data = theme.clone();
    config.validate()?;
    Ok(theme)
}

fn widget_catalog(
    config: &crate::config::Config,
    live: Vec<crate::config::Item>,
) -> Result<Vec<Value>> {
    let mut items = std::collections::BTreeMap::new();
    let mut titles = std::collections::BTreeMap::new();
    let mut owners = std::collections::BTreeMap::new();
    let mut space_prefixes = Vec::new();
    for plugin in &config.plugins {
        let Some(builtin) = plugin.source.strip_prefix("builtin:") else {
            continue;
        };
        if builtin == "aerospace" {
            let prefix = plugin
                .settings
                .get("prefix")
                .and_then(|v| v.as_str())
                .unwrap_or("aerospace");
            space_prefixes.push(format!("{prefix}.space."));
            for (suffix, title, kind) in [
                ("spaces", "AeroSpace Spaces", "group"),
                ("active", "AeroSpace Active App", "item"),
            ] {
                let name = format!("{prefix}.{suffix}");
                let mut value = config.theme_data.item.clone();
                crate::state::merge(
                    &mut value,
                    &json!({"name":name,"display_name":title,"kind":kind,"position":plugin.settings.get("position").and_then(|v| v.as_str()).unwrap_or("left")}),
                );
                let item: crate::config::Item = serde_json::from_value(value)?;
                owners.insert(name.clone(), plugin.name.clone());
                titles.insert(name.clone(), title.to_string());
                items.insert(name, json!({"item":item,"live":false}));
            }
            continue;
        }
        if ["spaces", "radio"].contains(&builtin) {
            continue;
        }
        let name = plugin
            .settings
            .get("item")
            .and_then(|v| v.as_str())
            .unwrap_or_else(|| {
                if ["battery", "clock", "media", "volume"].contains(&builtin) {
                    builtin
                } else {
                    &plugin.name
                }
            });
        let title = match builtin {
            "cpu" => "CPU",
            "memory" => "Memory",
            "disc" | "disk" => "Disk",
            "time" | "clock" => "Clock",
            "date" => "Date",
            "battery" => "Battery",
            "wifi" => "Wi-Fi",
            "bluetooth" => "Bluetooth",
            "input_source" => "Input Source",
            "media" => "Now Playing",
            "spotify" => "Spotify",
            "wm" => "Window Manager Workspaces",
            "volume" => "Volume",
            "network" => "Network Traffic",
            "awake" => "Keep Awake",
            "timer" => "Timer",
            "weather" => "Weather",
            "world_clocks" => "World Clocks",
            "temperature" => "CPU Temperature & Fans",
            _ => builtin,
        };
        owners.insert(name.to_string(), plugin.name.clone());
        titles.insert(name.to_string(), title.to_string());
        let mut value = config.theme_data.item.clone();
        crate::state::merge(
            &mut value,
            &json!({"name":name,"label":name,"position":plugin.settings.get("position").and_then(|v| v.as_str()).unwrap_or(if ["media", "spotify"].contains(&builtin) {"center"} else {"right"})}),
        );
        if builtin == "wm" {
            let active = plugin
                .settings
                .get("active_item")
                .and_then(|v| v.as_str())
                .map(str::to_owned)
                .unwrap_or_else(|| format!("{}.active", plugin.name));
            let mut active_value = config.theme_data.item.clone();
            crate::state::merge(
                &mut active_value,
                &json!({"name":active,"display_name":"Active App","position":"left"}),
            );
            let item: crate::config::Item = serde_json::from_value(active_value)?;
            owners.insert(active.clone(), plugin.name.clone());
            titles.insert(active.clone(), "Active App".into());
            items.insert(active, json!({"item":item,"live":false}));
            space_prefixes.push(format!("{name}."));
            value["kind"] = json!("group");
            value["position"] = json!(
                plugin
                    .settings
                    .get("position")
                    .and_then(|v| v.as_str())
                    .unwrap_or("left")
            );
        }
        if builtin == "spotify" {
            value["kind"] = json!("group");
            value["members"] = json!([
                format!("{name}.track"),
                format!("{name}.previous"),
                format!("{name}.playpause"),
                format!("{name}.next")
            ]);
        }
        if ["time", "date", "clock", "input_source"].contains(&builtin) {
            value["show_icon"] = json!(
                plugin
                    .settings
                    .get("show_icon")
                    .and_then(|v| v.as_bool())
                    .unwrap_or(false)
            );
        }
        let item: crate::config::Item = serde_json::from_value(value)?;
        items.insert(name.to_string(), json!({"item":item,"live":false}));
    }
    for name in config.widgets.keys().chain(config.layout.iter()) {
        items.entry(name.clone()).or_insert_with(|| json!({"item":crate::config::Item {name:name.clone(), ..Default::default()},"live":false}));
    }
    for (order, item) in config.items.iter().enumerate() {
        items.insert(
            item.name.clone(),
            json!({"item":item,"live":false,"order":order}),
        );
    }
    for (order, item) in live.into_iter().enumerate() {
        if let Some(plugin) = item
            .owner_order
            .checked_sub(1)
            .and_then(|index| config.plugins.get(index))
        {
            owners.insert(item.name.clone(), plugin.name.clone());
        }
        items.insert(
            item.name.clone(),
            json!({"item":item,"live":true,"order":order}),
        );
    }
    let members: std::collections::BTreeSet<String> = items
        .values()
        .filter(|entry| entry["item"]["kind"] == "group")
        .flat_map(|entry| {
            entry["item"]["members"]
                .as_array()
                .into_iter()
                .flatten()
                .filter_map(|name| name.as_str().map(String::from))
        })
        .collect();
    items.retain(|name, _| {
        !members.contains(name) && !space_prefixes.iter().any(|prefix| name.starts_with(prefix))
    });
    for (name, entry) in &mut items {
        if let Some(owner) = owners.get(name) {
            entry["plugin"] = owner.clone().into();
        }
        if entry["item"]["display_name"]
            .as_str()
            .unwrap_or("")
            .is_empty()
            && let Some(title) = titles.get(name)
        {
            entry["item"]["display_name"] = title.clone().into();
        }
    }
    Ok(items.into_values().collect())
}

fn preserve_theme_colors(
    document: &mut Value,
    revision: &str,
    dir: &Path,
    theme: &crate::theme::Theme,
) -> Result<()> {
    let previous = self::document(revision)?;
    let name = previous["theme"].as_str().unwrap_or("default");
    if name != theme.name {
        // Keep custom widget colors when the next theme lacks their palette tokens.
        crate::theme::Theme::load(name, Some(dir))?.resolve_except(document, &theme.palette)?;
    }
    Ok(())
}

pub(crate) fn preview_config(
    path: &Path,
    revision: &str,
    document: Value,
    theme: Option<Value>,
) -> Result<crate::config::Config> {
    ensure!(
        read(path)? == revision,
        "Config changed outside Settings. Close Settings, discard any unsaved changes, and reopen Settings before previewing."
    );
    let dir = path.parent().context("missing config directory")?;
    if let Some(theme) = theme {
        let name = document["theme"].as_str().unwrap_or("default");
        let theme = validate_theme(name, &serialize(&theme)?)?;
        let mut resolved = document;
        preserve_theme_colors(&mut resolved, revision, dir, &theme)?;
        theme.apply(&mut resolved)?;
        let mut config: crate::config::Config = serde_json::from_value(resolved)?;
        config.theme_data = theme;
        config.validate()?;
        Ok(config)
    } else {
        let mut document = document;
        let theme =
            crate::theme::Theme::load(document["theme"].as_str().unwrap_or("default"), Some(dir))?;
        preserve_theme_colors(&mut document, revision, dir, &theme)?;
        crate::config::Config::parse_in(&serialize(&document)?, Some(dir))
    }
}

fn live_widgets(path: &Path, config: &crate::config::Config) -> Vec<crate::config::Item> {
    let result = (|| -> Result<Vec<crate::config::Item>> {
        if !crate::ipc::socket_path()?.exists() {
            return Ok(vec![]);
        }
        let value = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()?
            .block_on(crate::ipc::request(
                json!({"command":"settings_widgets","path":path.canonicalize()?}),
            ))?;
        let mut items: Vec<crate::config::Item> = serde_json::from_value(if value.is_array() {
            value.clone()
        } else {
            value["items"].clone()
        })?;
        for item in &mut items {
            if let Some(owner) = value["owners"][&item.name].as_str() {
                item.owner_order = config
                    .plugins
                    .iter()
                    .position(|p| p.name == owner)
                    .map_or(0, |i| i + 1);
            }
        }
        Ok(items)
    })();
    result.unwrap_or_default()
}

fn snapshot(path: &Path) -> Result<Value> {
    let source = read(path)?;
    let config = validate_config(&source, path.parent().context("missing config directory")?)?;
    let dir = path.parent().unwrap();
    fs::create_dir_all(dir.join("themes"))?;
    let mut names = std::collections::BTreeSet::from(["default".to_string(), "light".to_string()]);
    for entry in fs::read_dir(dir.join("themes"))? {
        let path = entry?.path();
        if path.extension().is_some_and(|e| e == "toml")
            && let Some(name) = path.file_stem().and_then(|n| n.to_str())
        {
            names.insert(name.to_string());
        }
    }
    let widgets = widget_catalog(&config, live_widgets(path, &config))?;
    let themes: Vec<Value> = names
        .into_iter()
        .map(|name| {
            let result = (|| -> Result<Value> {
                let source = read(&crate::theme::path(dir, &name)?)?;
                let theme = validate_theme(&name, &source)?;
                let mut editable = document(crate::theme::DEFAULT)?;
                if name == "light" {
                    crate::state::merge(&mut editable, &document(crate::theme::LIGHT)?);
                }
                crate::state::merge(&mut editable, &document(&source)?);
                Ok(json!({"name":name,"revision":source,"document":editable,"preview":theme}))
            })();
            result.unwrap_or_else(|e| json!({"name":name,"error":format!("{e:#}")}))
        })
        .collect();
    Ok(
        json!({"path":path,"themes_path":dir.join("themes"),"revision":source,
        "document":document(&source)?,"effective":config,"themes":themes,"widget_catalog":widgets,
        "item_defaults":crate::config::Item::default(),"bar_defaults":crate::config::Bar::default(),
        "detectors":crate::config::DETECTORS}),
    )
}

fn reload(path: &Path) -> String {
    let result = (|| -> Result<()> {
        if !crate::ipc::socket_path()?.exists() {
            return Ok(());
        }
        tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()?
            .block_on(crate::ipc::request(
                json!({"command":"reload_config", "path":path.canonicalize()?}),
            ))?;
        Ok(())
    })();
    match result {
        Ok(()) => "Saved. The configuration is up to date.".into(),
        Err(e) if e.to_string().contains("unknown variant") =>
            "Saved. Restart Barbar to use these settings; the running version does not support Settings reloads.".into(),
        Err(e) => format!("Saved to disk, but the running bar was not updated: {e:#}"),
    }
}

fn handle(request: Value, path: &Path) -> Result<Value> {
    if request["action"]
        .as_str()
        .is_some_and(|action| action.starts_with("plugin_"))
    {
        return tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()?
            .block_on(crate::plugin_manager::handle(request, path));
    }
    let dir = path.parent().context("missing config directory")?;
    match request["action"].as_str().context("missing action")? {
        "preview_appearance" => {
            let mut request = request;
            request.as_object_mut().unwrap().remove("action");
            request["command"] = "settings_preview".into();
            request["path"] = serde_json::to_value(path.canonicalize()?)?;
            tokio::runtime::Builder::new_current_thread()
                .enable_all()
                .build()?
                .block_on(crate::ipc::request(request))
        }
        "load" => {
            crate::initial_bundle(path, false)?;
            snapshot(path)
        }
        "save" => {
            let mut document = request["document"].clone();
            let revision = request["revision"].as_str().context("missing revision")?;
            let theme = crate::theme::Theme::load(
                document["theme"].as_str().unwrap_or("default"),
                Some(dir),
            )?;
            preserve_theme_colors(&mut document, revision, dir, &theme)?;
            let text = serialize(&document)?;
            validate_config(&text, dir)?;
            replace(path, revision, &text)?;
            let message = reload(path);
            let mut result = snapshot(path)?;
            result["message"] = message.into();
            Ok(result)
        }
        "preview_theme" => {
            let name = request["name"].as_str().context("missing theme name")?;
            let theme = validate_theme(name, &serialize(&request["document"])?)?;
            Ok(serde_json::to_value(theme)?)
        }
        "save_theme" => {
            let name = request["name"].as_str().context("missing theme name")?;
            let target = crate::theme::path(dir, name)?;
            let text = serialize(&request["document"])?;
            validate_theme(name, &text)?;
            // Check existing config references against the candidate palette before publishing it.
            let config_text = read(path)?;
            let raw = document(&config_text)?;
            if raw["theme"].as_str().unwrap_or("default") == name {
                let theme = validate_theme(name, &text)?;
                let mut resolved = raw;
                theme.apply(&mut resolved)?;
                let mut config: crate::config::Config = serde_json::from_value(resolved)?;
                config.theme_data = theme;
                config.validate()?;
            }
            fs::create_dir_all(dir.join("themes"))?;
            replace(
                &target,
                request["revision"].as_str().context("missing revision")?,
                &text,
            )?;
            let message = reload(path);
            let mut result = snapshot(path)?;
            result["message"] = message.into();
            Ok(result)
        }
        _ => anyhow::bail!("unknown settings action"),
    }
}

fn request_path(action: &str, active: Option<&Path>) -> std::path::PathBuf {
    // Plugin management follows the running bar; preferences always edit the default config.
    if action.starts_with("plugin_")
        && let Some(path) = active
    {
        path.to_path_buf()
    } else {
        crate::config_path(None)
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn barbar_settings_request(
    request: *const std::ffi::c_char,
) -> *mut std::ffi::c_char {
    let result = std::panic::catch_unwind(|| -> Result<Value> {
        ensure!(!request.is_null(), "missing settings request");
        let bytes = unsafe { std::ffi::CStr::from_ptr(request) }.to_bytes();
        ensure!(bytes.len() <= 2 * 1024 * 1024, "settings request too large");
        let request: Value = serde_json::from_slice(bytes)?;
        let path = request_path(
            request["action"].as_str().unwrap_or(""),
            CONFIG_PATH.get().map(|p| p.as_path()),
        );
        handle(request, &path)
    });
    let response = match result {
        Ok(Ok(data)) => json!({"ok":true,"data":data}),
        Ok(Err(e)) => json!({"ok":false,"error":format!("{e:#}")}),
        Err(_) => json!({"ok":false,"error":"Settings could not complete the request"}),
    };
    std::ffi::CString::new(response.to_string())
        .unwrap()
        .into_raw()
}

#[unsafe(no_mangle)]
pub extern "C" fn barbar_settings_free(value: *mut std::ffi::c_char) {
    if !value.is_null() {
        unsafe {
            drop(std::ffi::CString::from_raw(value));
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn switching_to_builtin_themes_preserves_custom_widget_colors() {
        let dir = std::env::temp_dir().join(format!("barbar-theme-switch-{}", std::process::id()));
        fs::create_dir_all(dir.join("themes")).unwrap();
        fs::write(
            dir.join("themes/custom.toml"),
            "[palette]\ncustom_peach='#ff8844'\n",
        )
        .unwrap();
        let path = dir.join("barbar.toml");
        let source =
            "theme='custom'\n[widgets.cpu]\ncolor='@custom_peach/50'\nhover_color='@accent/20'\n";
        fs::write(&path, source).unwrap();
        for name in ["default", "light"] {
            let mut raw = document(source).unwrap();
            raw["theme"] = name.into();
            let preview = preview_config(&path, source, raw.clone(), Some(json!({}))).unwrap();
            assert_eq!(preview.widgets["cpu"]["color"], "#ff884480");
            assert_eq!(read(&path).unwrap(), source);
            handle(
                json!({"action":"save","document":raw,"revision":source}),
                &path,
            )
            .unwrap();
            let saved = document(&read(&path).unwrap()).unwrap();
            assert_eq!(saved["widgets"]["cpu"]["color"], "#ff884480");
            assert_eq!(saved["widgets"]["cpu"]["hover_color"], "@accent/20");
            let applied = validate_config(&read(&path).unwrap(), &dir).unwrap();
            assert_eq!(applied.widgets, preview.widgets);
            fs::write(&path, source).unwrap();
        }
        let mut invalid = document(source).unwrap();
        invalid["theme"] = "light".into();
        invalid["widgets"]["cpu"]["color"] = "@typo".into();
        assert!(preview_config(&path, source, invalid, Some(json!({}))).is_err());
        fs::remove_dir_all(dir).unwrap();
    }
    #[test]
    fn preview_validates_without_writing_and_layout_roundtrips() {
        let dir = std::env::temp_dir().join(format!("barbar-preview-{}", std::process::id()));
        fs::create_dir_all(&dir).unwrap();
        let path = dir.join("barbar.toml");
        let source = "theme='default'\n";
        fs::write(&path, source).unwrap();
        let raw = json!({"theme":"default","layout":["time","cpu"],"widgets":{"time":{"position":"center","show_icon":false},"cpu":{"drawing":false}}});
        let theme = json!({"palette":{"foreground":"#112233"}});
        let preview = preview_config(&path, source, raw.clone(), Some(theme)).unwrap();
        assert_eq!(preview.bar.foreground, "#112233");
        assert_eq!(read(&path).unwrap(), source);
        assert_eq!(preview.layout, ["time", "cpu"]);
        assert_eq!(document(&serialize(&raw).unwrap()).unwrap(), raw);
        assert!(preview_config(&path, "stale", raw.clone(), None).is_err());
        assert!(preview_config(&path, source, json!({"bar":{"height":-1}}), None).is_err());
        fs::remove_dir_all(dir).unwrap();
    }
    #[test]
    fn widget_catalog_combines_configured_saved_and_live_names() {
        let config = crate::config::Config::parse("[[plugins]]\nname='local-time'\nsource='builtin:time'\n[[plugins]]\nname='calendar'\nsource='builtin:date'\nsettings={item='today'}\n[[plugins]]\nname='battery-plugin'\nsource='builtin:battery'\n[[plugins]]\nname='spaces'\nsource='builtin:aerospace'\n[[items]]\nname='brand'\n[widgets.'aerospace.1']\nshow_icon=false").unwrap();
        let live = crate::config::Item {
            name: "today".into(),
            label: "Wednesday".into(),
            ..Default::default()
        };
        let widgets = widget_catalog(&config, vec![live]).unwrap();
        let names: Vec<_> = widgets
            .iter()
            .map(|v| v["item"]["name"].as_str().unwrap())
            .collect();
        assert_eq!(
            names,
            [
                "aerospace.1",
                "aerospace.active",
                "aerospace.spaces",
                "battery",
                "brand",
                "local-time",
                "today"
            ]
        );
        assert_eq!(widgets[6]["live"], true);
        assert_eq!(widgets[6]["item"]["label"], "Wednesday");
        assert_eq!(widgets[6]["item"]["display_name"], "Date");
        assert_eq!(widgets[2]["item"]["display_name"], "AeroSpace Spaces");
        assert_eq!(widgets[0]["item"]["show_icon"], true);
        assert_eq!(widgets[5]["item"]["show_icon"], false);
    }

    #[test]
    fn catalog_ownership_tracks_custom_ids_groups_and_arbitrary_live_names() {
        let config = crate::config::Config::parse("[[plugins]]\nname='first'\nsource='builtin:cpu'\nsettings={item='custom-cpu'}\n[[plugins]]\nname='second'\nsource='builtin:cpu'\n[[plugins]]\nname='wm'\nsource='builtin:aerospace'\nsettings={prefix='work'}").unwrap();
        let widgets = widget_catalog(
            &config,
            vec![crate::config::Item {
                name: "unrelated-live-name".into(),
                owner_order: 2,
                ..Default::default()
            }],
        )
        .unwrap();
        let owner = |name: &str| {
            widgets.iter().find(|w| w["item"]["name"] == name).unwrap()["plugin"]
                .as_str()
                .unwrap()
        };
        assert_eq!(owner("custom-cpu"), "first");
        assert_eq!(owner("unrelated-live-name"), "second");
        assert_eq!(owner("work.spaces"), "wm");
        assert_eq!(owner("work.active"), "wm");
    }

    #[test]
    fn spotify_catalog_uses_readable_title_and_center_position() {
        let config = crate::config::Config::parse("[[plugins]]\nname='music'\nsource='builtin:spotify'\n[[plugins]]\nname='date'\nsource='builtin:date'\nsettings={show_icon=true}").unwrap();
        let widgets = widget_catalog(&config, vec![]).unwrap();
        assert_eq!(widgets[0]["item"]["show_icon"], true);
        assert_eq!(widgets[1]["item"]["name"], "music");
        assert_eq!(widgets[1]["item"]["display_name"], "Spotify");
        assert_eq!(widgets[1]["item"]["position"], "center");
        assert_eq!(widgets[1]["item"]["kind"], "group");
        assert_eq!(widgets[1]["item"]["members"].as_array().unwrap().len(), 4);
    }

    #[test]
    fn aerospace_catalog_exposes_one_group_with_custom_prefix_and_saved_children() {
        let config = crate::config::Config::parse("[[plugins]]\nname='workspaces'\nsource='builtin:aerospace'\nsettings={prefix='wm'}\n[widgets.'wm.space.old']\nposition='right'").unwrap();
        let group = crate::config::Item {
            name: "wm.spaces".into(),
            kind: "group".into(),
            members: vec!["wm.space.1".into()],
            ..Default::default()
        };
        let member = crate::config::Item {
            name: "wm.space.1".into(),
            ..Default::default()
        };
        for live in [vec![], vec![group, member]] {
            let catalog = widget_catalog(&config, live).unwrap();
            assert_eq!(
                catalog
                    .iter()
                    .map(|v| v["item"]["name"].as_str().unwrap())
                    .collect::<Vec<_>>(),
                ["wm.active", "wm.spaces"]
            );
            assert_eq!(catalog[1]["item"]["display_name"], "AeroSpace Spaces");
        }
    }

    #[test]
    fn theme_preview_resolves_drafts_without_reading_or_writing_config() {
        let path = Path::new("/nonexistent/barbar-preview/barbar.toml");
        let preview = handle(
            json!({"action":"preview_theme", "name":"draft",
            "document":{"palette":{"accent":"#ff8844"},"bar":{"font_size":16}}}),
            path,
        )
        .unwrap();
        assert_eq!(preview["bar"]["accent"], "#ff8844");
        assert_eq!(preview["bar"]["font_size"], 16);
        assert_eq!(preview["item"]["highlight_color"], "#ff8844");
        assert!(
            handle(
                json!({"action":"preview_theme", "name":"draft",
            "document":{"palette":{"accent":"#oops"}}}),
                path
            )
            .is_err()
        );
        assert!(!path.exists());
    }

    #[test]
    fn settings_preserve_unedited_values_validate_and_detect_conflicts() {
        let custom = Path::new("/tmp/custom-barbar.toml");
        assert_eq!(request_path("save", Some(custom)), crate::config_path(None));
        assert_eq!(
            request_path("save_theme", Some(custom)),
            crate::config_path(None)
        );
        assert_eq!(request_path("plugin_list", Some(custom)), custom);
        let dir = std::env::temp_dir().join(format!("barbar-settings-{}", std::process::id()));
        fs::create_dir_all(&dir).unwrap();
        let path = dir.join("barbar.toml");
        let source = "# keep in backup\ntheme='default'\n[[items]]\nname='brand'\ncolor='@accent'\n[[plugins]]\nname='clock'\nsource='builtin:clock'\n";
        fs::write(&path, source).unwrap();
        let mut raw = document(source).unwrap();
        raw["bar"] = json!({"height":44});
        let text = serialize(&raw).unwrap();
        let config = validate_config(&text, &dir).unwrap();
        assert_eq!(config.bar.height, 44.);
        assert_eq!(document(&text).unwrap()["items"][0]["color"], "@accent");
        replace(&path, source, &text).unwrap();
        assert_eq!(read(&path.with_extension("toml.bak")).unwrap(), source);
        assert!(replace(&path, source, "").is_err());
        assert_eq!(read(&path).unwrap(), text);
        raw["bar"]["height"] = 1.into();
        assert!(validate_config(&serialize(&raw).unwrap(), &dir).is_err());
        assert!(validate_theme("../escape", "").is_err());
        assert!(validate_theme("bad", "[bar]\nheight=1").is_err());
        assert!(validate_theme("bad", "[palette]\naccent='@accent'").is_err());
        let theme =
            validate_theme("custom", "[palette]\naccent='#ff0000'\n[bar]\nheight=40").unwrap();
        assert_eq!(theme.bar["accent"], "#ff0000");
        fs::create_dir_all(dir.join("themes")).unwrap();
        fs::write(dir.join("themes/broken.toml"), "invalid").unwrap();
        assert!(
            snapshot(&path).unwrap()["themes"]
                .as_array()
                .unwrap()
                .iter()
                .any(|t| t["name"] == "broken" && t["error"].is_string())
        );
        let before = read(&path).unwrap();
        assert!(
            handle(
                json!({"action":"save", "document":raw, "revision":before}),
                &path
            )
            .is_err()
        );
        assert_eq!(read(&path).unwrap(), before);
        assert!(
            handle(
                json!({"action":"save_theme", "name":"../escape", "document":{}, "revision":""}),
                &path
            )
            .is_err()
        );
        let linked = dir.join("linked.toml");
        std::os::unix::fs::symlink(&path, &linked).unwrap();
        replace(&linked, &before, &before).unwrap();
        assert!(
            fs::symlink_metadata(&linked)
                .unwrap()
                .file_type()
                .is_symlink()
        );
        fs::remove_dir_all(dir).unwrap();
    }
}
