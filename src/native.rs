use crate::state::State;
use std::sync::OnceLock;

static STATE: OnceLock<State> = OnceLock::new();

#[cfg(target_os = "macos")]
unsafe extern "C" {
    fn barbar_run(initial: *const std::ffi::c_char);
    fn barbar_update(json: *const std::ffi::c_char);
    fn barbar_stop();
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
            state.emit(name, value["data"].clone());
        }
    });
}

pub fn run(state: State) -> anyhow::Result<()> {
    #[cfg(target_os = "macos")]
    {
        let initial = std::ffi::CString::new(serde_json::to_string(&state.snapshot())?)?;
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
    if let Ok(text) = serde_json::to_string(&state.snapshot())
        && let Ok(c) = std::ffi::CString::new(text)
    {
        unsafe {
            barbar_update(c.as_ptr());
        }
    }
    #[cfg(not(target_os = "macos"))]
    let _ = state;
}

pub fn stop() {
    #[cfg(target_os = "macos")]
    unsafe {
        barbar_stop();
    }
}
