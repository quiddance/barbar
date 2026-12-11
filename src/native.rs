use crate::state::State;
use std::sync::OnceLock;

static STATE: OnceLock<State> = OnceLock::new();

pub fn initialize(state: State) {
    let _ = STATE.set(state);
}

#[cfg(target_os = "macos")]
unsafe extern "C" {
    fn barbar_run(initial: *const std::ffi::c_char);
    fn barbar_update(json: *const std::ffi::c_char);
    fn barbar_stop();
    fn barbar_watch_paths(json: *const std::ffi::c_char);
    fn barbar_set_volume(value: f64) -> i32;
    fn barbar_fan_session(path: *const std::ffi::c_char) -> i32;
    fn barbar_show_utility(kind: *const std::ffi::c_char, options: *const std::ffi::c_char);
    #[cfg(test)]
    fn barbar_image_fit(
        source_width: f64,
        source_height: f64,
        width: f64,
        height: f64,
        result: *mut f64,
    );
    fn barbar_permissions(request: *const std::ffi::c_char) -> *mut std::ffi::c_char;
    fn barbar_sample(
        kind: *const std::ffi::c_char,
        argument: *const std::ffi::c_char,
    ) -> *mut std::ffi::c_char;
}

pub async fn sample(kind: String, argument: String) -> anyhow::Result<serde_json::Value> {
    anyhow::ensure!(
        ["wifi", "bluetooth", "disc", "utility"].contains(&kind.as_str()),
        "unknown sample"
    );
    anyhow::ensure!(
        argument.len() <= 4096 && !argument.contains('\0'),
        "invalid sample argument"
    );
    anyhow::ensure!(
        kind == "disc" || !argument.starts_with("power:"),
        "use set_radio_power to change radio power"
    );
    if kind == "utility" {
        let data: serde_json::Value = serde_json::from_str(&argument)?;
        anyhow::ensure!(
            data["options"].is_object()
                && [
                    "calendar",
                    "volume",
                    "network",
                    "awake",
                    "timer",
                    "weather",
                    "world_clocks",
                    "temperature"
                ]
                .contains(&data["kind"].as_str().unwrap_or("")),
            "invalid utility request"
        );
    }
    request(kind, argument).await
}

pub async fn set_radio_power(kind: String, enabled: bool) -> anyhow::Result<serde_json::Value> {
    anyhow::ensure!(
        ["wifi", "bluetooth"].contains(&kind.as_str()),
        "unknown radio"
    );
    let value = request(kind, if enabled { "power:on" } else { "power:off" }.into()).await?;
    anyhow::ensure!(
        value["error"].is_null(),
        "{}",
        value["error"].as_str().unwrap_or("power change failed")
    );
    anyhow::ensure!(
        value["available"] == true && value["powered"].as_bool() == Some(enabled),
        "radio power change was not confirmed"
    );
    Ok(value)
}

async fn request(kind: String, argument: String) -> anyhow::Result<serde_json::Value> {
    if kind == "bluetooth" {
        // Legacy IOBluetooth initialization can deadlock inside an AppKit process.
        static READS: tokio::sync::Semaphore = tokio::sync::Semaphore::const_new(2);
        static CONTROLS: tokio::sync::Semaphore = tokio::sync::Semaphore::const_new(1);
        let limit = if argument.starts_with("power:") {
            &CONTROLS
        } else {
            &READS
        };
        let _permit = limit
            .try_acquire()
            .map_err(|_| anyhow::anyhow!("Bluetooth request already in progress"))?;
        let operation = if argument == "scan" || argument.starts_with("power:") {
            argument
        } else {
            "status".into()
        };
        let output = crate::process::exec(
            vec![
                std::env::current_exe()?.to_string_lossy().into_owned(),
                "native-bluetooth".into(),
                operation,
            ],
            9000,
        )
        .await?;
        let value: serde_json::Value = serde_json::from_str(&output)?;
        if let Some(state) = STATE.get() {
            state.emit("bluetooth.changed", value.clone());
        }
        return Ok(value);
    }
    static LIMIT: OnceLock<std::sync::Arc<tokio::sync::Semaphore>> = OnceLock::new();
    let permit = LIMIT
        .get_or_init(|| std::sync::Arc::new(tokio::sync::Semaphore::new(4)))
        .clone()
        .try_acquire_owned()
        .map_err(|_| anyhow::anyhow!("native sample limit reached"))?;
    tokio::time::timeout(
        std::time::Duration::from_secs(12),
        tokio::task::spawn_blocking(move || {
            let _permit = permit;
            sample_direct(&kind, &argument)
        }),
    )
    .await??
}

pub fn bluetooth_helper(operation: &str) -> anyhow::Result<serde_json::Value> {
    anyhow::ensure!(
        ["status", "scan", "power:on", "power:off"].contains(&operation),
        "invalid Bluetooth operation"
    );
    sample_direct("bluetooth", operation)
}

fn sample_direct(kind: &str, argument: &str) -> anyhow::Result<serde_json::Value> {
    #[cfg(target_os = "macos")]
    {
        let kind = std::ffi::CString::new(kind)?;
        let argument = std::ffi::CString::new(argument)?;
        let result = unsafe { barbar_sample(kind.as_ptr(), argument.as_ptr()) };
        anyhow::ensure!(!result.is_null(), "native sample failed");
        let data = unsafe { std::ffi::CStr::from_ptr(result) }
            .to_bytes()
            .to_vec();
        unsafe {
            libc::free(result.cast());
        }
        Ok(serde_json::from_slice(&data)?)
    }
    #[cfg(not(target_os = "macos"))]
    {
        let _ = (kind, argument);
        anyhow::bail!("native samples require macOS")
    }
}

pub fn permissions(request: &str) -> anyhow::Result<serde_json::Value> {
    anyhow::ensure!(
        [
            "",
            "accessibility",
            "screen-capture",
            "bluetooth",
            "location"
        ]
        .contains(&request),
        "unknown permission"
    );
    #[cfg(target_os = "macos")]
    {
        let request = std::ffi::CString::new(request)?;
        let result = unsafe { barbar_permissions(request.as_ptr()) };
        anyhow::ensure!(!result.is_null(), "permission query failed");
        let bytes = unsafe { std::ffi::CStr::from_ptr(result) }
            .to_bytes()
            .to_vec();
        unsafe {
            libc::free(result.cast());
        }
        let value: serde_json::Value = serde_json::from_slice(&bytes)?;
        anyhow::ensure!(
            value["error"].is_null(),
            "{}",
            value["error"].as_str().unwrap_or("permission query failed")
        );
        Ok(value)
    }
    #[cfg(not(target_os = "macos"))]
    anyhow::bail!("native permissions require macOS")
}

pub fn watch_paths(paths: &[std::path::PathBuf]) {
    #[cfg(target_os = "macos")]
    if let Ok(json) = serde_json::to_string(paths)
        && let Ok(json) = std::ffi::CString::new(json)
    {
        unsafe {
            barbar_watch_paths(json.as_ptr());
        }
    }
    #[cfg(not(target_os = "macos"))]
    let _ = paths;
}

pub fn set_volume(value: f64) -> anyhow::Result<()> {
    anyhow::ensure!(
        value.is_finite() && (0. ..=1.).contains(&value),
        "volume must be 0..1"
    );
    #[cfg(target_os = "macos")]
    {
        anyhow::ensure!(
            unsafe { barbar_set_volume(value) } == 0,
            "output device does not support volume control"
        );
        Ok(())
    }
    #[cfg(not(target_os = "macos"))]
    anyhow::bail!("volume control requires macOS")
}

#[unsafe(no_mangle)]
pub extern "C" fn barbar_event(json: *const std::ffi::c_char) {
    // Native strings are borrowed only for the duration of this callback.
    let _ = std::panic::catch_unwind(|| {
        if json.is_null() {
            return;
        }
        let text = unsafe { std::ffi::CStr::from_ptr(json) };
        if let (Some(state), Ok(value)) = (
            STATE.get(),
            serde_json::from_slice::<serde_json::Value>(text.to_bytes()),
        ) && let Some(name) = value["name"].as_str()
        {
            if name == "animation.completed"
                && let Some(id) = value["data"]["id"].as_u64()
                && !state.complete_animation(id).unwrap_or(false)
            {
                return;
            }
            if let Some(item) = value["data"]["item"].as_str() {
                if name == "slider.changed" {
                    let _ = state.set(item, serde_json::json!({"value":value["data"]["value"]}));
                } else if name == "popup.toggled" || name == "popup.closed" {
                    let open = name == "popup.toggled"
                        && state
                            .snapshot()
                            .items
                            .iter()
                            .any(|i| i.name == item && !i.popup_open);
                    let mut patch = serde_json::json!({"popup_open":open});
                    if open {
                        patch["popup_display"] =
                            value["data"]["display"].as_u64().unwrap_or(0).into();
                    }
                    let _ = state.set(item, patch);
                }
            }
            state.emit(name, value["data"].clone());
        }
    });
}

pub fn run(state: State) -> anyhow::Result<()> {
    #[cfg(target_os = "macos")]
    {
        let initial = std::ffi::CString::new(render_snapshot(&state)?)?;
        let _ = STATE.set(state);
        unsafe {
            barbar_run(initial.as_ptr());
        }
        Ok(())
    }
    #[cfg(not(target_os = "macos"))]
    {
        let _ = state;
        anyhow::bail!("native rendering requires macOS; use --headless");
    }
}

pub fn update(state: &State) {
    #[cfg(target_os = "macos")]
    if let Ok(text) = render_snapshot(state)
        && let Ok(c) = std::ffi::CString::new(text)
    {
        unsafe {
            barbar_update(c.as_ptr());
        }
    }
    #[cfg(not(target_os = "macos"))]
    let _ = state;
}

fn render_snapshot(state: &State) -> anyhow::Result<String> {
    let mut snapshot = state.appearance_snapshot()?;
    if snapshot.plugin_updates > 0 {
        let mut value = snapshot.theme.item.clone();
        crate::state::merge(
            &mut value,
            &serde_json::json!({
                "name": crate::plugin_manager::INDICATOR, "position":"right",
                "icon":"symbol:arrow.down.circle", "image_size":14,
                "width":28, "padding_left":5, "padding_right":5,
                "color":"@accent", "opacity":0.8, "clickable":true,
                "drawing":true, "display":0, "kind":"item", "label":"", "image":""
            }),
        );
        snapshot.theme.resolve(&mut value)?;
        snapshot.items.push(serde_json::from_value(value)?);
    }
    let group_styles: Vec<_> = snapshot
        .items
        .iter()
        .filter(|i| i.kind == "group")
        .filter_map(|group| {
            snapshot
                .widgets
                .get(&group.name)
                .map(|style| (group.members.clone(), style.clone()))
        })
        .collect();
    for (members, mut style) in group_styles {
        if let Some(style) = style.as_object_mut() {
            for key in [
                "position",
                "drawing",
                "background",
                "padding_left",
                "padding_right",
                "corner_radius",
                "border_color",
                "border_width",
            ] {
                style.remove(key);
            }
        }
        for item in snapshot
            .items
            .iter_mut()
            .filter(|i| members.contains(&i.name) && i.kind != "group")
        {
            crate::config::style_widget(item, &style)?;
        }
    }
    for item in snapshot.items.iter_mut().chain(
        snapshot
            .animations
            .iter_mut()
            .flat_map(|a| [&mut a.from, &mut a.to]),
    ) {
        if let Some(style) = snapshot.widgets.get(&item.name) {
            crate::config::style_widget(item, style)?;
        }
        if !item.show_icon {
            item.icon.clear();
            item.image.clear();
            item.icon_style.width = 0.;
            item.icon_style.padding = 0.;
            item.icon_style.scroll = false;
        }
        item.clickable = item.is_clickable();
    }
    if !snapshot.layout.is_empty() {
        snapshot.items.sort_by_key(|item| {
            snapshot
                .layout
                .iter()
                .position(|name| name == &item.name)
                .unwrap_or(usize::MAX)
        });
    }
    if snapshot.items.iter().any(|i| i.kind == "bracket") {
        let names: Vec<_> = snapshot.items.iter().map(|i| i.name.clone()).collect();
        for group in snapshot.items.iter_mut().filter(|i| i.kind == "bracket") {
            let mut members = std::collections::BTreeSet::new();
            for member in &group.members {
                if member.starts_with('/') && member.ends_with('/') && member.len() >= 2 {
                    let pattern = regex::Regex::new(&member[1..member.len() - 1])?;
                    members.extend(names.iter().filter(|n| pattern.is_match(n)).cloned());
                } else {
                    members.insert(member.clone());
                }
            }
            group.members = members.into_iter().collect();
        }
    }
    Ok(serde_json::to_string(&snapshot)?)
}

pub fn stop() {
    #[cfg(target_os = "macos")]
    unsafe {
        barbar_stop();
    }
}

#[cfg(all(test, target_os = "macos"))]
mod tests {
    #[test]
    fn groups_inherit_appearance_without_moving_or_replacing_member_content() {
        let config = crate::config::Config::parse("[[items]]\nname='aerospace.spaces'\nkind='group'\nmembers=['space.1','space.2']\n[[items]]\nname='space.1'\nicon='1'\n[[items]]\nname='space.2'\nicon='2'\n[widgets.'aerospace.spaces']\nposition='right'\nbackground='#112233'\n[widgets.'aerospace.spaces'.icon_style]\ncolor='#abcdef'").unwrap();
        let state = crate::state::State::new(&config);
        let rendered: serde_json::Value =
            serde_json::from_str(&super::render_snapshot(&state).unwrap()).unwrap();
        assert_eq!(rendered["items"][0]["position"], "right");
        assert_eq!(rendered["items"][1]["icon"], "1");
        assert_eq!(rendered["items"][2]["icon_style"]["color"], "#abcdef");
        assert_ne!(rendered["items"][1]["background"], "#112233");
        assert_ne!(
            state.snapshot().items[2].icon_style.color.as_deref(),
            Some("#abcdef")
        );
        assert!(
            crate::config::Config::parse("[[items]]\nname='g'\nkind='group'\nmembers=['g']")
                .is_err()
        );
    }

    #[test]
    fn saved_layout_and_visibility_survive_plugins_and_preview_cancel() {
        use serde_json::json;
        let config = crate::config::Config::parse("layout=['second','first']\n[widgets.second]\nposition='left'\n[widgets.first]\ndrawing=false").unwrap();
        let state = crate::state::State::new(&config);
        for name in ["first", "second", "third"] {
            state
                .add_value(json!({"name":name,"position":"right"}))
                .unwrap();
        }
        state
            .batch(vec![crate::state::Operation::Set {
                item: "second".into(),
                patch: json!({"position":"right","label":"updated"}),
            }])
            .unwrap();
        let value: serde_json::Value =
            serde_json::from_str(&super::render_snapshot(&state).unwrap()).unwrap();
        assert_eq!(value["items"][0]["name"], "second");
        assert_eq!(value["items"][0]["position"], "left");
        assert_eq!(value["items"][1]["drawing"], false);
        assert_eq!(value["items"][2]["name"], "third");
        let preview = crate::config::Config::parse(
            "layout=['third','first','second']\n[widgets.first]\nshow_icon=false\npadding_left=24",
        )
        .unwrap();
        state.preview("editor", Some(preview)).unwrap();
        let value: serde_json::Value =
            serde_json::from_str(&super::render_snapshot(&state).unwrap()).unwrap();
        assert_eq!(value["items"][0]["name"], "third");
        assert_eq!(value["items"][1]["padding_left"], 24.);
        state.preview("editor", None).unwrap();
        let value: serde_json::Value =
            serde_json::from_str(&super::render_snapshot(&state).unwrap()).unwrap();
        assert_eq!(value["items"][0]["name"], "second");
        assert_eq!(value["items"][0]["label"], "updated");
        assert_eq!(state.snapshot().items[0].name, "first");
        assert!(crate::config::Config::parse("layout=['duplicate','duplicate']").is_err());
    }

    #[test]
    fn widget_appearance_survives_updates_batches_animations_and_reload() {
        use serde_json::json;
        let config = crate::config::Config::parse("[widgets.time]\nshow_icon=false\nbackground='#112233'\npadding_left=12\npadding_right=14\n[widgets.time.label_style]\ncolor='#abcdef'\nfont='Symbols Nerd Font Mono'").unwrap();
        let state = crate::state::State::new(&config).with_owner(3);
        state.add_value(json!({"name":"time","label":"12:00","icon":"symbol:clock","image":"media.artwork","icon_style":{"width":30,"padding":8}})).unwrap();
        state.add_value(json!({"name":"other","icon":"X"})).unwrap();
        state
            .batch(vec![crate::state::Operation::Set {
                item: "time".into(),
                patch: json!({"label":"12:01","padding_left":2,"label_style":{"color":"#000000"}}),
            }])
            .unwrap();
        state
            .animate(
                "time",
                json!({"padding_right":20}),
                200,
                "linear".into(),
                false,
            )
            .unwrap();
        let rendered: serde_json::Value =
            serde_json::from_str(&super::render_snapshot(&state).unwrap()).unwrap();
        for item in [
            &rendered["items"][0],
            &rendered["animations"][0]["from"],
            &rendered["animations"][0]["to"],
        ] {
            assert_eq!(item["label"], "12:01");
            assert_eq!(item["icon"], "");
            assert_eq!(item["image"], "");
            assert_eq!(item["icon_style"]["width"], 0.);
            assert_eq!(item["icon_style"]["padding"], 0.);
            assert_eq!(item["padding_left"], 12.);
            assert_eq!(item["padding_right"], 14.);
            assert_eq!(item["background"], "#112233");
            assert_eq!(item["label_style"]["color"], "#abcdef");
            assert_eq!(item["label_style"]["font"], "Symbols Nerd Font Mono");
        }
        assert_eq!(rendered["items"][1]["icon"], "X");
        let raw = &state.snapshot().items[0];
        assert_eq!(raw.owner_order, 3);
        assert_eq!(raw.icon, "symbol:clock");
        assert_eq!(raw.padding_left, 2.);
        state.activate(&state.staged(&config)).unwrap();
        state
            .add_value(json!({"name":"time","icon":"clock"}))
            .unwrap();
        let rendered: serde_json::Value =
            serde_json::from_str(&super::render_snapshot(&state).unwrap()).unwrap();
        assert_eq!(rendered["items"][0]["icon"], "");
        assert_eq!(state.snapshot().widgets, config.widgets);
    }

    #[test]
    fn update_indicator_only_appears_when_needed_and_survives_reload() {
        let config = crate::config::Config::default();
        let state = crate::state::State::new(&config);
        let rendered = |state: &crate::state::State| {
            serde_json::from_str::<serde_json::Value>(&super::render_snapshot(state).unwrap())
                .unwrap()
        };
        assert!(rendered(&state)["items"].as_array().unwrap().is_empty());
        state
            .update(|s| {
                s.plugin_updates = 2;
                Ok(())
            })
            .unwrap();
        state.batch(vec![]).unwrap();
        state.activate(&state.staged(&config)).unwrap();
        let value = rendered(&state);
        assert_eq!(value["items"][0]["name"], crate::plugin_manager::INDICATOR);
        assert_eq!(value["items"][0]["clickable"], true);
        assert_eq!(value["items"][0]["width"].as_f64(), Some(28.));
        assert!(state.snapshot().items.is_empty());
        state
            .update(|s| {
                s.plugin_updates = 0;
                Ok(())
            })
            .unwrap();
        assert!(rendered(&state)["items"].as_array().unwrap().is_empty());
    }
    #[test]
    fn only_actions_and_native_controls_are_clickable_in_the_renderer() {
        let config = crate::config::Config::parse("[[items]]\nname='cpu'\n[[items]]\nname='workspace'\nclickable=true\n[[items]]\nname='slider'\nkind='slider'\n[[items]]\nname='menu'\npopup=['Open']\n[[items]]\nname='disabled'\nclickable=false").unwrap();
        let state = crate::state::State::new(&config);
        let data: serde_json::Value =
            serde_json::from_str(&super::render_snapshot(&state).unwrap()).unwrap();
        let flags: Vec<_> = data["items"]
            .as_array()
            .unwrap()
            .iter()
            .map(|item| item["clickable"].as_bool().unwrap())
            .collect();
        assert_eq!(flags, vec![false, true, true, true, false]);
        assert!(crate::config::Config::parse("[[items]]\nname='bad'\nclickable='yes'").is_err());
    }
    #[test]
    fn icons_preserve_aspect_ratio_and_fit_the_available_box() {
        for (source, bounds, expected) in [
            ((30., 20.), (18., 18.), [0., 3., 18., 12.]),
            ((20., 40.), (18., 18.), [4.5, 0., 9., 18.]),
            ((18., 18.), (8., 14.), [0., 3., 8., 8.]),
            ((0., 20.), (18., 18.), [0.; 4]),
            ((f64::NAN, 20.), (18., 18.), [0.; 4]),
        ] {
            let mut rect = [0.; 4];
            unsafe {
                super::barbar_image_fit(source.0, source.1, bounds.0, bounds.1, rect.as_mut_ptr());
            }
            assert_eq!(rect, expected);
        }
    }

    #[tokio::test]
    async fn radio_controls_validate_input_without_changing_hardware() {
        assert!(
            super::set_radio_power("invalid".into(), false)
                .await
                .is_err()
        );
        for kind in ["wifi", "bluetooth"] {
            assert!(
                super::sample(kind.into(), "power:off".into())
                    .await
                    .is_err()
            );
            let state = if kind == "bluetooth" {
                super::bluetooth_helper("status").unwrap()
            } else {
                super::sample(kind.into(), "status".into()).await.unwrap()
            };
            if state["available"] == true {
                assert!(state["powered"].is_boolean());
                assert!(state["can_toggle"].is_boolean());
            }
        }
    }
    #[test]
    fn bluetooth_discovery_returns_without_prompting_for_access() {
        let data = super::bluetooth_helper("status").unwrap();
        assert!(data["available"].is_boolean());
        if data["available"] == true {
            let data = super::bluetooth_helper("scan").unwrap();
            assert!(data["devices"].is_array());
        }
    }
    #[tokio::test]
    async fn native_disc_sample_is_bounded_and_reports_real_capacity() {
        let data = super::sample("disc".into(), "/".into()).await.unwrap();
        assert_eq!(data["available"], true);
        assert!(data["total"].as_u64().unwrap() > 0);
        assert!((0. ..=100.).contains(&data["percent"].as_f64().unwrap()));
        let missing = super::sample("disc".into(), "/barbar-nonexistent-path".into())
            .await
            .unwrap();
        assert_eq!(missing["available"], false);
        assert!(missing["error"].is_string());
        assert!(super::sample("unknown".into(), "".into()).await.is_err());
        assert!(super::sample("disc".into(), "\0".into()).await.is_err());
    }
    #[test]
    fn bracket_patterns_are_resolved_before_entering_the_native_renderer() {
        let config = crate::config::Config::parse("[[items]]\nname='space.1'\n[[items]]\nname='space.2'\n[[items]]\nname='group'\nkind='bracket'\nmembers=['/^space\\./']").unwrap();
        let state = crate::state::State::new(&config);
        let snapshot: serde_json::Value =
            serde_json::from_str(&super::render_snapshot(&state).unwrap()).unwrap();
        assert_eq!(
            snapshot["items"][2]["members"],
            serde_json::json!(["space.1", "space.2"])
        );
        assert_eq!(state.snapshot().items[2].members, vec!["/^space\\./"]);
    }
    #[test]
    fn native_permissions_are_booleans_and_invalid_volume_never_reaches_the_device() {
        let permissions = super::permissions("").unwrap();
        assert!(permissions["accessibility"].is_boolean());
        assert!(permissions["screen_capture"].is_boolean());
        assert!(permissions["bluetooth"].is_boolean());
        assert!(permissions["location"].is_boolean());
        assert!(super::set_volume(f64::NAN).is_err());
        assert!(super::set_volume(2.).is_err());
    }
}

pub fn show_utility(kind: &str, options: &serde_json::Value) -> anyhow::Result<()> {
    anyhow::ensure!(
        [
            "calendar",
            "volume",
            "network",
            "awake",
            "timer",
            "weather",
            "world_clocks",
            "temperature"
        ]
        .contains(&kind),
        "unknown utility"
    );
    let data = serde_json::to_string(options)?;
    anyhow::ensure!(
        options.is_object() && data.len() <= 4096,
        "invalid utility options"
    );
    #[cfg(target_os = "macos")]
    unsafe {
        barbar_show_utility(
            std::ffi::CString::new(kind)?.as_ptr(),
            std::ffi::CString::new(data)?.as_ptr(),
        );
    }
    Ok(())
}

pub fn fan_session(socket: &str) -> anyhow::Result<()> {
    #[cfg(target_os = "macos")]
    {
        anyhow::ensure!(
            unsafe { libc::geteuid() } == 0,
            "fan control requires administrator authorization"
        );
        let path = std::ffi::CString::new(socket)?;
        anyhow::ensure!(
            unsafe { barbar_fan_session(path.as_ptr()) } == 0,
            "fan-control session failed"
        );
        Ok(())
    }
    #[cfg(not(target_os = "macos"))]
    {
        let _ = socket;
        anyhow::bail!("fan control requires macOS")
    }
}
