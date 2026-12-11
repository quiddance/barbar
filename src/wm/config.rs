use anyhow::{Result, bail, ensure};
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq)]
#[serde(default, deny_unknown_fields)]
pub struct Config {
    pub enabled: bool,
    pub remember_app_workspaces: bool,
    pub workspaces: Vec<String>,
    pub workspace_monitors: BTreeMap<String, String>,
    pub gaps: Gaps,
    pub accordion_padding: f64,
    pub borders: Borders,
    pub floating: Floating,
    pub mode: BTreeMap<String, Mode>,
    pub key_mapping: KeyMapping,
    pub rules: Vec<Rule>,
}
impl Default for Config {
    fn default() -> Self {
        Self {
            enabled: false,
            remember_app_workspaces: true,
            workspaces: (1..=9).map(|n| n.to_string()).collect(),
            workspace_monitors: BTreeMap::new(),
            gaps: Gaps::default(),
            accordion_padding: 30.,
            borders: Borders::default(),
            floating: Floating::default(),
            mode: BTreeMap::from([("main".into(), Mode::default())]),
            key_mapping: KeyMapping::default(),
            rules: vec![],
        }
    }
}
#[derive(Clone, Debug, Deserialize, Serialize, PartialEq)]
#[serde(default, deny_unknown_fields)]
pub struct Floating {
    pub automatic: bool,
    pub apps: Vec<String>,
    pub tiled_apps: Vec<String>,
}
impl Default for Floating {
    fn default() -> Self {
        Self {
            automatic: true,
            apps: vec![],
            tiled_apps: vec![],
        }
    }
}
impl Floating {
    pub fn resolve(&self, app_id: &str, native_default: bool) -> bool {
        self.apps.iter().any(|id| id == app_id)
            || (self.automatic && native_default && !self.tiled_apps.iter().any(|id| id == app_id))
    }
}
#[derive(Clone, Debug, Deserialize, Serialize, PartialEq)]
#[serde(default, deny_unknown_fields)]
pub struct Gaps {
    pub inner: f64,
    pub outer: f64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub top: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub bottom: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub left: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub right: Option<f64>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub monitors: Vec<MonitorGap>,
}
impl Default for Gaps {
    fn default() -> Self {
        Self {
            inner: 8.,
            outer: 8.,
            top: None,
            bottom: None,
            left: None,
            right: None,
            monitors: vec![],
        }
    }
}
#[derive(Clone, Debug, Deserialize, Serialize, PartialEq)]
#[serde(deny_unknown_fields)]
pub struct MonitorGap {
    pub monitor: String,
    pub top: f64,
}
pub fn validate_monitor(selector: &str) -> Result<()> {
    ensure!(
        !selector.is_empty() && selector.len() <= 256,
        "invalid monitor selector"
    );
    if let Some(pattern) = selector.strip_prefix("name:") {
        regex::RegexBuilder::new(pattern)
            .case_insensitive(true)
            .build()?;
    }
    Ok(())
}
#[derive(Clone, Debug, Deserialize, Serialize, PartialEq)]
#[serde(default, deny_unknown_fields)]
pub struct Borders {
    pub enabled: bool,
    pub width: f64,
    pub radius: f64,
    pub active_color: String,
    pub inactive_color: String,
}
impl Default for Borders {
    fn default() -> Self {
        Self {
            enabled: true,
            width: 2.,
            radius: 10.,
            active_color: "@accent".into(),
            inactive_color: "@muted".into(),
        }
    }
}
#[derive(Clone, Debug, Deserialize, Serialize, PartialEq, Default)]
#[serde(default, deny_unknown_fields)]
pub struct Mode {
    pub binding: BTreeMap<String, Binding>,
}
#[derive(Clone, Debug, Deserialize, Serialize, PartialEq)]
#[serde(untagged)]
pub enum Binding {
    One(String),
    Many(Vec<String>),
}
impl Binding {
    pub fn commands(&self) -> Vec<&str> {
        match self {
            Self::One(s) => vec![s],
            Self::Many(v) => v.iter().map(String::as_str).collect(),
        }
    }
}
#[derive(Clone, Debug, Deserialize, Serialize, PartialEq)]
#[serde(default, deny_unknown_fields)]
pub struct KeyMapping {
    pub preset: String,
    pub aliases: BTreeMap<String, String>,
}
impl Default for KeyMapping {
    fn default() -> Self {
        Self {
            preset: "qwerty".into(),
            aliases: BTreeMap::new(),
        }
    }
}
#[derive(Clone, Debug, Deserialize, Serialize, PartialEq, Default)]
#[serde(default, deny_unknown_fields)]
pub struct Rule {
    pub app_id: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub title: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub workspace: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub floating: Option<bool>,
}

pub fn key_code(key: &str, preset: &str) -> Option<u16> {
    let keys = [
        ("a", 0),
        ("s", 1),
        ("d", 2),
        ("f", 3),
        ("h", 4),
        ("g", 5),
        ("z", 6),
        ("x", 7),
        ("c", 8),
        ("v", 9),
        ("b", 11),
        ("q", 12),
        ("w", 13),
        ("e", 14),
        ("r", 15),
        ("y", 16),
        ("t", 17),
        ("1", 18),
        ("2", 19),
        ("3", 20),
        ("4", 21),
        ("6", 22),
        ("5", 23),
        ("equal", 24),
        ("9", 25),
        ("7", 26),
        ("minus", 27),
        ("8", 28),
        ("0", 29),
        ("rightbracket", 30),
        ("o", 31),
        ("u", 32),
        ("leftbracket", 33),
        ("i", 34),
        ("p", 35),
        ("enter", 36),
        ("l", 37),
        ("j", 38),
        ("quote", 39),
        ("k", 40),
        ("semicolon", 41),
        ("backslash", 42),
        ("comma", 43),
        ("slash", 44),
        ("n", 45),
        ("m", 46),
        ("period", 47),
        ("tab", 48),
        ("space", 49),
        ("backtick", 50),
        ("backspace", 51),
        ("esc", 53),
        ("delete", 117),
        ("home", 115),
        ("end", 119),
        ("pageup", 116),
        ("pagedown", 121),
        ("left", 123),
        ("right", 124),
        ("down", 125),
        ("up", 126),
    ];
    let physical = if preset == "dvorak" {
        let q = [
            "q",
            "w",
            "e",
            "r",
            "t",
            "y",
            "u",
            "i",
            "o",
            "p",
            "leftbracket",
            "rightbracket",
            "a",
            "s",
            "d",
            "f",
            "g",
            "h",
            "j",
            "k",
            "l",
            "semicolon",
            "quote",
            "z",
            "x",
            "c",
            "v",
            "b",
            "n",
            "m",
            "comma",
            "period",
            "slash",
        ];
        let d = [
            "quote",
            "comma",
            "period",
            "p",
            "y",
            "f",
            "g",
            "c",
            "r",
            "l",
            "slash",
            "equal",
            "a",
            "o",
            "e",
            "u",
            "i",
            "d",
            "h",
            "t",
            "n",
            "s",
            "minus",
            "semicolon",
            "q",
            "j",
            "k",
            "x",
            "b",
            "m",
            "w",
            "v",
            "z",
        ];
        d.iter()
            .position(|k| *k == key)
            .map(|i| q[i])
            .unwrap_or(key)
    } else {
        key
    };
    keys.iter().find(|(k, _)| *k == physical).map(|(_, v)| *v)
}
// Flags use the CGEvent modifier bit positions; matching ignores Caps Lock and Fn.
pub fn chord(text: &str, mapping: &KeyMapping) -> Result<(u16, u64)> {
    let mut flags = 0;
    let mut code = None;
    for token in text.split('-') {
        let token = mapping
            .aliases
            .get(token)
            .map(String::as_str)
            .unwrap_or(token);
        let bit = match token {
            "alt" | "option" => 1 << 19,
            "ctrl" | "control" => 1 << 18,
            "shift" => 1 << 17,
            "cmd" | "command" => 1 << 20,
            _ => 0,
        };
        if bit != 0 {
            ensure!(flags & bit == 0, "duplicate modifier in {text}");
            flags |= bit;
        } else {
            ensure!(code.is_none(), "invalid shortcut {text}");
            code = key_code(token, &mapping.preset);
            ensure!(code.is_some(), "unknown key {token}");
        }
    }
    Ok((
        code.ok_or_else(|| anyhow::anyhow!("shortcut requires a key"))?,
        flags,
    ))
}
impl Config {
    pub fn validate(&self) -> Result<()> {
        ensure!(
            !self.workspaces.is_empty() && self.workspaces.len() <= 64,
            "wm needs 1–64 workspaces"
        );
        let mut names = std::collections::BTreeSet::new();
        for name in &self.workspaces {
            ensure!(
                !name.is_empty()
                    && name.len() <= 64
                    && !name.chars().any(char::is_control)
                    && names.insert(name),
                "invalid or duplicate WM workspace"
            );
        }
        for (ws, monitor) in &self.workspace_monitors {
            ensure!(
                names.contains(ws) && !monitor.is_empty() && monitor.len() <= 128,
                "invalid workspace monitor assignment"
            );
            validate_monitor(monitor)?;
        }
        ensure!(
            self.gaps.monitors.len() <= 32,
            "too many monitor gap overrides"
        );
        for gap in &self.gaps.monitors {
            validate_monitor(&gap.monitor)?;
            ensure!(
                gap.top.is_finite() && (0.0..=128.).contains(&gap.top),
                "invalid monitor top gap"
            );
        }
        for n in [
            self.accordion_padding,
            self.gaps.top.unwrap_or(self.gaps.outer),
            self.gaps.bottom.unwrap_or(self.gaps.outer),
            self.gaps.left.unwrap_or(self.gaps.outer),
            self.gaps.right.unwrap_or(self.gaps.outer),
            self.gaps.inner,
            self.gaps.outer,
            self.borders.width,
            self.borders.radius,
        ] {
            ensure!(
                n.is_finite() && (0.0..=128.).contains(&n),
                "WM sizes must be between 0 and 128"
            );
        }
        for c in [&self.borders.active_color, &self.borders.inactive_color] {
            ensure!(
                (c.starts_with('#')
                    && [7, 9].contains(&c.len())
                    && c[1..].chars().all(|ch| ch.is_ascii_hexdigit()))
                    || ["@accent", "@muted"].contains(&c.as_str()),
                "invalid WM border color"
            );
        }
        ensure!(
            ["qwerty", "dvorak"].contains(&self.key_mapping.preset.as_str()),
            "unknown WM key mapping preset"
        );
        ensure!(
            self.mode.contains_key("main") && self.mode.len() <= 32,
            "WM requires main mode (maximum 32 modes)"
        );
        for mode in self.mode.values() {
            ensure!(mode.binding.len() <= 256, "too many WM bindings");
            let mut seen = std::collections::BTreeSet::new();
            for (key, binding) in &mode.binding {
                ensure!(
                    seen.insert(chord(key, &self.key_mapping)?),
                    "conflicting WM shortcut {key}"
                );
                let commands = binding.commands();
                ensure!(
                    commands.len() <= 16,
                    "binding allows at most 16 commands (an empty array blocks the key)"
                );
                for command in commands {
                    self.validate_command(command)?;
                }
            }
        }
        ensure!(self.rules.len() <= 256, "too many WM rules");
        ensure!(
            self.floating.apps.len() + self.floating.tiled_apps.len() <= 256,
            "too many floating app exceptions"
        );
        let mut floating_apps = std::collections::BTreeSet::new();
        for app in self.floating.apps.iter().chain(&self.floating.tiled_apps) {
            ensure!(
                !app.is_empty()
                    && app.len() <= 256
                    && !app.chars().any(|c| c.is_whitespace() || c.is_control()),
                "floating exceptions need a valid app identifier"
            );
            ensure!(
                floating_apps.insert(app),
                "duplicate or conflicting floating exception for {app}"
            );
        }
        for rule in &self.rules {
            ensure!(
                !rule.app_id.is_empty() && rule.app_id.len() <= 256,
                "WM rules need an app_id"
            );
            if let Some(title) = &rule.title {
                ensure!(title.len() <= 1024, "window rule title pattern too long");
                regex::Regex::new(title)?;
            }
            if let Some(ws) = &rule.workspace {
                ensure!(names.contains(ws), "unknown rule workspace {ws}");
            }
        }
        for (alias, key) in &self.key_mapping.aliases {
            ensure!(
                !alias.is_empty()
                    && !alias.contains('-')
                    && !key.contains('-')
                    && (key_code(key, &self.key_mapping.preset).is_some()
                        || ["alt", "ctrl", "shift", "cmd"].contains(&key.as_str())),
                "invalid key alias"
            );
        }
        Ok(())
    }
    pub fn validate_command(&self, command: &str) -> Result<()> {
        ensure!(
            !command.is_empty() && command.len() <= 4096 && !command.contains('\0'),
            "invalid WM command"
        );
        let (verb, arg) = command.split_once(' ').unwrap_or((command, ""));
        let arg = arg.trim();
        match verb {
            "query" | "balance" | "close" | "flatten" | "fullscreen" | "stop" | "reload-config" => {
                ensure!(arg.is_empty(), "{verb} takes no arguments")
            }
            "minimize-window" => {
                let id = arg.parse::<u32>()?;
                ensure!(id > 0, "specify a valid window ID");
            }
            "workspace" | "move-to-workspace" => ensure!(
                self.workspaces.iter().any(|ws| ws == arg),
                "unknown workspace {arg}"
            ),
            "mode" => ensure!(self.mode.contains_key(arg), "unknown mode {arg}"),
            "focus" | "move" | "join" | "detach" => ensure!(
                ["left", "right", "up", "down"].contains(&arg),
                "invalid direction"
            ),
            "layout" => ensure!(
                !arg.is_empty()
                    && arg.split_whitespace().count() <= 8
                    && arg.split_whitespace().all(|value| [
                        "horizontal",
                        "vertical",
                        "toggle",
                        "floating",
                        "tiling",
                        "tiles",
                        "accordion",
                        "h_tiles",
                        "v_tiles",
                        "h_accordion",
                        "v_accordion"
                    ]
                    .contains(&value)),
                "invalid layout"
            ),
            "focus-monitor" | "move-workspace-to-monitor" | "move-to-monitor" => {
                validate_monitor(arg)?
            }
            "resize" => {
                let words: Vec<_> = arg.split_whitespace().collect();
                ensure!(
                    words.len() == 2 && ["width", "height", "smart"].contains(&words[0]),
                    "resize needs width/height/smart and a delta"
                );
                let n = words[1].parse::<f64>()?;
                ensure!(n.is_finite() && n.abs() <= 1000., "invalid resize delta");
            }
            "exec" => ensure!(!arg.is_empty(), "exec needs a shell command"),
            "forget-app" => ensure!(
                !arg.is_empty() && arg.len() <= 256,
                "specify an app bundle ID"
            ),
            _ => bail!("unknown WM command {verb}"),
        }
        Ok(())
    }
    pub fn bindings(&self, mode: &str) -> serde_json::Value {
        serde_json::Value::Array(self.mode.get(mode).into_iter().flat_map(|m|m.binding.iter()).filter_map(|(key,command)|chord(key,&self.key_mapping).ok().map(|(code,flags)|serde_json::json!({"key":code,"flags":flags,"commands":command.commands()}))).collect())
    }
}
