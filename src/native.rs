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
        ["wifi", "bluetooth", "disc"].contains(&kind.as_str()),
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
    let mut snapshot = state.snapshot();
    for item in &mut snapshot.items {
        item.clickable = item.is_clickable();
    }
    for animation in &mut snapshot.animations {
        animation.from.clickable = animation.from.is_clickable();
        animation.to.clickable = animation.to.is_clickable();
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
