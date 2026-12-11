use anyhow::{Context, Result, bail, ensure};
use serde::{Deserialize, Serialize};
use std::{collections::HashSet, path::Path};

#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(default, deny_unknown_fields)]
pub struct Config {
    pub wm: crate::wm::config::Config,
    pub theme: String,
    #[serde(skip)]
    pub theme_data: crate::theme::Theme,
    pub calendar_app: String,
    pub bar: Bar,
    pub items: Vec<Item>,
    pub widgets: std::collections::BTreeMap<String, serde_json::Value>,
    pub layout: Vec<String>,
    pub plugins: Vec<Plugin>,
    pub auto_reload: bool,
    pub notifications: Vec<Notification>,
    pub detectors: Vec<String>,
}

impl Default for Config {
    fn default() -> Self {
        Self {
            wm: Default::default(),
            theme: "default".into(),
            theme_data: Default::default(),
            calendar_app: "com.apple.iCal".into(),
            bar: Default::default(),
            items: vec![],
            widgets: Default::default(),
            layout: vec![],
            plugins: vec![],
            auto_reload: false,
            notifications: vec![],
            detectors: vec![],
        }
    }
}

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq)]
#[serde(deny_unknown_fields)]
pub struct Notification {
    pub name: String,
    pub event: String,
}

pub const DETECTORS: &[&str] = &[
    "power",
    "audio",
    "network",
    "wifi",
    "windows",
    "spaces",
    "brightness",
    "media",
    "cpu",
    "memory",
    "input_source",
];

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq)]
#[serde(default, deny_unknown_fields)]
pub struct Bar {
    pub height: f64,
    pub margin: f64,
    pub offset: f64,
    pub padding: f64,
    pub padding_top: f64,
    pub padding_bottom: f64,
    pub gap: f64,
    pub corner_radius: f64,
    pub background: String,
    pub foreground: String,
    pub accent: String,
    pub font: String,
    pub font_size: f64,
    pub animation_ms: u64,
    pub position: String,
    pub displays: String,
    pub hidden: bool,
    pub blur: bool,
    pub shadow: bool,
    pub border_color: String,
    pub border_width: f64,
    pub show_in_fullscreen: bool,
    pub show_settings_button: bool,
    pub overflow: String,
    pub display_overrides: std::collections::BTreeMap<u32, serde_json::Value>,
}

impl Default for Bar {
    fn default() -> Self {
        Self {
            height: 32.,
            margin: 8.,
            offset: 4.,
            padding: 10.,
            padding_top: 0.,
            padding_bottom: 0.,
            gap: 6.,
            corner_radius: 10.,
            background: crate::theme::default_color("background"),
            foreground: crate::theme::default_color("foreground"),
            accent: crate::theme::default_color("accent"),
            font: "SF Pro Text".into(),
            font_size: 12.,
            animation_ms: 120,
            position: "top".into(),
            displays: "all".into(),
            hidden: false,
            blur: false,
            shadow: false,
            border_color: crate::theme::default_color("transparent"),
            border_width: 0.,
            show_in_fullscreen: false,
            show_settings_button: true,
            overflow: "shrink".into(),
            display_overrides: Default::default(),
        }
    }
}

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq)]
#[serde(default, deny_unknown_fields)]
pub struct Item {
    #[serde(skip)]
    pub theme_colors: std::collections::BTreeMap<String, String>,
    #[serde(skip)]
    pub owner_order: usize,
    pub name: String,
    pub display_name: String,
    pub position: String,
    pub kind: String,
    pub icon: String,
    pub show_icon: bool,
    pub label: String,
    pub detail: String,
    pub color: Option<String>,
    pub background: Option<String>,
    pub highlight: bool,
    pub hover_color: String,
    pub highlight_color: String,
    pub highlight_background: String,
    pub drawing: bool,
    pub collapsed: bool,
    pub clickable: bool,
    pub hoverable: bool,
    pub width: f64,
    pub display: u32,
    pub value: f64,
    pub samples: Vec<f64>,
    pub popup: Vec<PopupEntry>,
    pub members: Vec<String>,
    pub icon_style: TextStyle,
    pub label_style: TextStyle,
    pub graph: GraphStyle,
    pub image: String,
    pub image_size: f64,
    pub corner_radius: f64,
    pub border_color: String,
    pub border_width: f64,
    pub padding_left: f64,
    pub padding_right: f64,
    pub y_offset: f64,
    pub opacity: f64,
    pub popup_items: Vec<String>,
    pub popup_open: bool,
    pub popup_width: f64,
    pub popup_display: u32,
    pub space: u64,
    pub alias: Alias,
}

impl Default for Item {
    fn default() -> Self {
        Self {
            owner_order: 0,
            theme_colors: Default::default(),
            name: String::new(),
            display_name: String::new(),
            position: "left".into(),
            kind: "item".into(),
            icon: String::new(),
            show_icon: true,
            label: String::new(),
            detail: String::new(),
            color: None,
            background: None,
            highlight: false,
            hover_color: crate::theme::default_color("hover"),
            highlight_color: crate::theme::default_color("accent"),
            highlight_background: crate::theme::default_color("selection"),
            drawing: true,
            collapsed: false,
            clickable: false,
            hoverable: false,
            width: 0.,
            display: 0,
            value: 0.,
            samples: vec![],
            popup: vec![],
            members: vec![],
            icon_style: Default::default(),
            label_style: Default::default(),
            graph: Default::default(),
            image: String::new(),
            image_size: 18.,
            corner_radius: 6.,
            border_color: crate::theme::default_color("transparent"),
            border_width: 0.,
            padding_left: 8.,
            padding_right: 8.,
            y_offset: 0.,
            opacity: 1.,
            popup_items: vec![],
            popup_open: false,
            popup_width: 240.,
            popup_display: 0,
            space: 0,
            alias: Default::default(),
        }
    }
}

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq)]
#[serde(default, deny_unknown_fields)]
pub struct TextStyle {
    pub color: Option<String>,
    pub font: Option<String>,
    pub size: Option<f64>,
    pub y_offset: f64,
    pub padding: f64,
    pub max_chars: usize,
    pub scroll: bool,
    pub align: String,
    pub width: f64,
}

impl Default for TextStyle {
    fn default() -> Self {
        Self {
            color: None,
            font: None,
            size: None,
            y_offset: 0.,
            padding: 0.,
            max_chars: 0,
            scroll: false,
            align: "left".into(),
            width: 0.,
        }
    }
}

#[derive(Clone, Debug, Default, Deserialize, Serialize, PartialEq)]
#[serde(default, deny_unknown_fields)]
pub struct Alias {
    pub owner: String,
    pub title: String,
    pub window_id: u32,
}

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq)]
#[serde(untagged)]
pub enum PopupEntry {
    Label(String),
    Menu(PopupMenu),
}

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq)]
#[serde(default, deny_unknown_fields)]
pub struct PopupMenu {
    pub label: String,
    pub enabled: bool,
    pub checked: bool,
    pub children: Vec<PopupEntry>,
}
impl Default for PopupMenu {
    fn default() -> Self {
        Self {
            label: String::new(),
            enabled: true,
            checked: false,
            children: vec![],
        }
    }
}

fn validate_menu(entries: &[PopupEntry], depth: usize, count: &mut usize) -> Result<()> {
    ensure!(depth <= 4, "popup nesting exceeds four levels");
    *count += entries.len();
    ensure!(*count <= 128, "popup exceeds 128 entries");
    for entry in entries {
        match entry {
            PopupEntry::Label(label) => ensure!(label.len() <= 4096, "popup label too long"),
            PopupEntry::Menu(menu) => {
                ensure!(menu.label.len() <= 4096, "popup label too long");
                validate_menu(&menu.children, depth + 1, count)?;
            }
        }
    }
    Ok(())
}

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq)]
#[serde(default, deny_unknown_fields)]
pub struct GraphStyle {
    pub history: usize,
    pub color: Option<String>,
    pub fill_color: Option<String>,
    pub line_width: f64,
}

impl Default for GraphStyle {
    fn default() -> Self {
        Self {
            history: 256,
            color: None,
            fill_color: None,
            line_width: 1.5,
        }
    }
}

#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub struct Plugin {
    pub name: String,
    pub source: String,
    #[serde(default)]
    pub interval_ms: u64,
    #[serde(default)]
    pub settings: toml::Table,
    #[serde(skip)]
    pub config_dir: std::path::PathBuf,
}

pub fn color(s: &str) -> bool {
    let s = s.strip_prefix('#').unwrap_or("");
    matches!(s.len(), 6 | 8) && s.bytes().all(|b| b.is_ascii_hexdigit())
}

impl Item {
    pub fn is_clickable(&self) -> bool {
        self.clickable
            || matches!(self.kind.as_str(), "slider" | "alias")
            || !self.popup.is_empty()
            || !self.popup_items.is_empty()
    }

    pub fn validate(&self) -> Result<()> {
        ensure!(
            self.name != crate::plugin_manager::INDICATOR,
            "item name is reserved for plugin updates"
        );
        ensure!(
            !self.name.is_empty() && self.name.len() <= 256,
            "item name must be 1–256 bytes"
        );
        ensure!(
            [
                "left",
                "center",
                "right",
                "notch_left",
                "notch_right",
                "popup"
            ]
            .contains(&self.position.as_str()),
            "invalid position for {}",
            self.name
        );
        ensure!(
            [
                "item", "graph", "slider", "bracket", "group", "space", "alias"
            ]
            .contains(&self.kind.as_str()),
            "invalid kind for {}",
            self.name
        );
        ensure!(
            self.display_name.len() <= 256,
            "widget display name too long"
        );
        ensure!(self.detail.len() <= 256, "item detail exceeds 256 bytes");
        if self.kind == "group" {
            let unique: std::collections::BTreeSet<_> = self.members.iter().collect();
            ensure!(
                unique.len() == self.members.len() && !self.members.contains(&self.name),
                "group members must be unique and cannot include itself"
            );
        }
        ensure!(
            self.kind != "alias" || !self.alias.owner.is_empty() || self.alias.window_id > 0,
            "alias requires owner or window_id"
        );
        ensure!(
            self.alias.owner.len() <= 256 && self.alias.title.len() <= 256,
            "alias selector too long"
        );
        ensure!(
            self.width.is_finite() && (0. ..=4096.).contains(&self.width),
            "invalid item width"
        );
        ensure!(
            self.value.is_finite() && (0. ..=1.).contains(&self.value),
            "value must be in 0..1"
        );
        ensure!(
            self.samples.len() <= self.graph.history
                && self
                    .samples
                    .iter()
                    .all(|v| v.is_finite() && (0. ..=1.).contains(v)),
            "samples exceed graph history or contain values outside 0..1"
        );
        ensure!(
            self.color.as_deref().is_none_or(color) && self.background.as_deref().is_none_or(color),
            "colors must be #RRGGBB or #RRGGBBAA"
        );
        ensure!(
            (2..=4096).contains(&self.graph.history),
            "graph.history must be 2..4096"
        );
        for c in [
            &self.graph.color,
            &self.graph.fill_color,
            &self.icon_style.color,
            &self.label_style.color,
        ] {
            ensure!(c.as_deref().is_none_or(color), "invalid style color");
        }
        ensure!(
            [
                &self.border_color,
                &self.hover_color,
                &self.highlight_color,
                &self.highlight_background
            ]
            .into_iter()
            .all(|c| color(c)),
            "invalid item color"
        );
        for v in [
            self.graph.line_width,
            self.image_size,
            self.corner_radius,
            self.border_width,
            self.padding_left,
            self.padding_right,
            self.icon_style.padding,
            self.label_style.padding,
        ] {
            ensure!(
                v.is_finite() && (0. ..=256.).contains(&v),
                "invalid style geometry"
            );
        }
        for style in [&self.icon_style, &self.label_style] {
            ensure!(
                ["left", "center", "right"].contains(&style.align.as_str()),
                "text align must be left, center, or right"
            );
            ensure!(
                style.width.is_finite() && (0. ..=4096.).contains(&style.width),
                "invalid text width"
            );
            ensure!(
                style
                    .size
                    .is_none_or(|n| n.is_finite() && (6. ..=64.).contains(&n)),
                "invalid text size"
            );
            ensure!(
                style.y_offset.is_finite() && (-128. ..=128.).contains(&style.y_offset),
                "invalid text offset"
            );
            ensure!(style.max_chars <= 4096, "max_chars exceeds 4096");
        }
        ensure!(
            self.opacity.is_finite() && (0. ..=1.).contains(&self.opacity),
            "opacity must be 0..1"
        );
        ensure!(
            self.y_offset.is_finite() && (-128. ..=128.).contains(&self.y_offset),
            "invalid y_offset"
        );
        ensure!(
            self.popup_width.is_finite() && (80. ..=1024.).contains(&self.popup_width),
            "popup_width must be 80..1024"
        );
        ensure!(
            self.popup_items.len() <= 64
                && self
                    .popup_items
                    .iter()
                    .all(|n| !n.is_empty() && n.len() <= 256),
            "invalid popup item list"
        );
        ensure!(
            self.label.len() <= 4096 && self.icon.len() <= 1024 && self.popup.len() <= 128,
            "item text is too large"
        );
        validate_menu(&self.popup, 0, &mut 0)?;
        ensure!(
            self.members.len() <= 512 && self.members.iter().all(|m| m.len() <= 256),
            "invalid bracket members"
        );
        for member in &self.members {
            if member.starts_with('/') && member.ends_with('/') && member.len() >= 2 {
                regex::Regex::new(&member[1..member.len() - 1])?;
            }
        }
        Ok(())
    }
}

pub const WIDGET_STYLE_KEYS: &[&str] = &[
    "position",
    "drawing",
    "collapsed",
    "icon",
    "image",
    "show_icon",
    "color",
    "background",
    "icon_style",
    "label_style",
    "padding_left",
    "padding_right",
    "corner_radius",
    "border_color",
    "border_width",
    "image_size",
    "opacity",
    "hover_color",
    "highlight_color",
    "highlight_background",
];

pub fn style_widget(item: &mut Item, style: &serde_json::Value) -> Result<()> {
    let owner = item.owner_order;
    let theme_colors = item.theme_colors.clone();
    let mut value = serde_json::to_value(&*item)?;
    crate::state::merge(&mut value, style);
    *item = serde_json::from_value(value)?;
    item.owner_order = owner;
    item.theme_colors = theme_colors;
    item.validate()
}

impl Config {
    #[cfg(test)]
    pub fn parse(s: &str) -> Result<Self> {
        Self::parse_in(s, None)
    }

    pub(crate) fn parse_in(s: &str, dir: Option<&Path>) -> Result<Self> {
        let mut value =
            serde_json::to_value(toml::from_str::<toml::Table>(s).context("invalid TOML config")?)?;
        let name = value
            .get("theme")
            .and_then(|v| v.as_str())
            .unwrap_or("default");
        let theme = crate::theme::Theme::load(name, dir)?;
        let mut wm = serde_json::to_value(crate::wm::config::Config::default())?;
        if let Some(overrides) = value.get("wm") {
            crate::state::merge(&mut wm, overrides);
        }
        value["wm"] = wm;
        theme.apply(&mut value)?;
        if let Some(plugins) = value.get_mut("plugins").and_then(|v| v.as_array_mut()) {
            for plugin in plugins {
                let interval = match plugin["source"].as_str().unwrap_or("") {
                    "builtin:clock" | "builtin:time" => 1000,
                    "builtin:date" | "builtin:world_clocks" | "builtin:weather" => 60_000,
                    "builtin:network" | "builtin:timer" | "builtin:awake" => 1000,
                    "builtin:disc" | "builtin:disk" | "builtin:aerospace" | "builtin:wm" => 10_000,
                    "builtin:bluetooth" => 15_000,
                    "builtin:temperature" => 2_000,
                    _ => 0,
                };
                if let Some(map) = plugin.as_object_mut() {
                    map.entry("interval_ms").or_insert(interval.into());
                    let defaults = match map.get("source").and_then(|v| v.as_str()).unwrap_or("") {
                        "builtin:temperature" => serde_json::json!({"fahrenheit":false}),
                        "builtin:weather" => serde_json::json!({"city":"", "fahrenheit":false}),
                        "builtin:world_clocks" => {
                            serde_json::json!({"zones":"", "show_time":false})
                        }
                        _ => serde_json::json!({}),
                    };
                    if let Some(settings) = map
                        .entry("settings")
                        .or_insert(serde_json::json!({}))
                        .as_object_mut()
                    {
                        for (key, value) in defaults.as_object().unwrap() {
                            settings.entry(key.clone()).or_insert(value.clone());
                        }
                    }
                }
            }
        }
        let mut config: Self = serde_json::from_value(value)?;
        config.theme_data = theme;
        config.validate()?;
        Ok(config)
    }

    pub fn load(path: &Path) -> Result<Self> {
        Self::parse_in(
            &std::fs::read_to_string(path)
                .with_context(|| format!("reading {}", path.display()))?,
            path.parent(),
        )
    }

    pub fn validate(&self) -> Result<()> {
        self.wm.validate()?;
        ensure!(
            !self.calendar_app.is_empty()
                && self.calendar_app.len() <= 256
                && !self.calendar_app.contains('\0'),
            "invalid calendar_app"
        );
        ensure!(self.widgets.len() <= 512, "too many widget styles");
        let mut layout_names = HashSet::new();
        ensure!(
            self.layout.len() <= 512
                && self.layout.iter().all(|name| !name.is_empty()
                    && name.len() <= 256
                    && name != crate::plugin_manager::INDICATOR
                    && layout_names.insert(name)),
            "layout must contain unique widget names (up to 512)"
        );
        for (name, style) in &self.widgets {
            ensure!(
                style.as_object().is_some_and(|s| s
                    .keys()
                    .all(|key| WIDGET_STYLE_KEYS.contains(&key.as_str()))),
                "widget {name} contains an unsupported appearance property"
            );
            let mut item = Item {
                name: name.clone(),
                ..Default::default()
            };
            style_widget(&mut item, style)?;
        }
        let b = &self.bar;
        let mut defaults = self.theme_data.item.clone();
        defaults
            .as_object_mut()
            .unwrap()
            .insert("name".into(), "theme-defaults".into());
        serde_json::from_value::<Item>(defaults)?.validate()?;
        ensure!(
            self.detectors.len() <= DETECTORS.len()
                && self
                    .detectors
                    .iter()
                    .all(|s| DETECTORS.contains(&s.as_str())),
            "unknown native detector"
        );
        ensure!(
            self.notifications.len() <= 128
                && self.notifications.iter().all(|n| !n.name.is_empty()
                    && n.name.len() <= 256
                    && !n.event.is_empty()
                    && n.event.len() <= 256),
            "invalid notification subscriptions"
        );
        ensure!(b.animation_ms <= 2000, "animation_ms must be 0..2000");
        ensure!(
            b.height.is_finite() && (20. ..=128.).contains(&b.height),
            "bar.height must be 20..128"
        );
        for v in [
            b.margin,
            b.offset,
            b.padding,
            b.padding_top,
            b.padding_bottom,
            b.gap,
            b.corner_radius,
            b.border_width,
        ] {
            ensure!(
                v.is_finite() && (0. ..=256.).contains(&v),
                "bar geometry must be 0..256"
            );
        }
        ensure!(
            b.font_size.is_finite() && (6. ..=64.).contains(&b.font_size),
            "font_size must be 6..64"
        );
        ensure!(
            ["top", "bottom"].contains(&b.position.as_str()),
            "bar.position must be top or bottom"
        );
        ensure!(
            ["all", "main"].contains(&b.displays.as_str()),
            "bar.displays must be all or main"
        );
        ensure!(
            [&b.background, &b.foreground, &b.accent, &b.border_color]
                .into_iter()
                .all(|s| color(s)),
            "colors must be #RRGGBB or #RRGGBBAA"
        );
        ensure!(
            ["shrink", "hide"].contains(&b.overflow.as_str()),
            "overflow must be shrink or hide"
        );
        ensure!(
            b.display_overrides.len() <= 32,
            "too many display overrides"
        );
        for (display, patch) in &b.display_overrides {
            ensure!(
                *display > 0 && patch.is_object(),
                "display override must be a table with a positive display id"
            );
            ensure!(
                !patch.as_object().unwrap().contains_key("display_overrides"),
                "nested display overrides are not supported"
            );
            let mut value = serde_json::to_value(b)?;
            value["display_overrides"] = serde_json::json!({});
            value
                .as_object_mut()
                .unwrap()
                .extend(patch.as_object().unwrap().clone());
            let bar: Bar = serde_json::from_value(value)?;
            Config {
                bar,
                ..Default::default()
            }
            .validate()?;
        }
        ensure!(
            self.items.len() <= 512 && self.plugins.len() <= 64,
            "too many items or plugins"
        );
        let mut names = HashSet::new();
        for item in &self.items {
            item.validate()?;
            ensure!(names.insert(&item.name), "duplicate item {}", item.name);
        }
        names.clear();
        for p in &self.plugins {
            if let Some(repo) = p.source.strip_prefix("github:") {
                crate::plugin_manager::repository(repo)?;
            }
            ensure!(
                !p.name.is_empty() && p.name.len() <= 256 && names.insert(&p.name),
                "empty or duplicate plugin name"
            );
            ensure!(
                !p.source.is_empty() && p.source.len() <= 4096 && !p.source.contains('\0'),
                "invalid plugin source"
            );
            ensure!(
                p.interval_ms == 0 || p.interval_ms >= 100,
                "plugin interval must be zero or at least 100ms"
            );
            if let Some(name) = p.source.strip_prefix("builtin:")
                && builtin(name).is_none()
            {
                bail!("unknown builtin plugin {name}");
            }
        }
        Ok(())
    }
}

pub const BUILTINS: &[&str] = &[
    "clock",
    "battery",
    "aerospace",
    "wm",
    "volume",
    "media",
    "spaces",
    "spotify",
    "command",
    "cpu",
    "memory",
    "disc",
    "wifi",
    "bluetooth",
    "input_source",
    "time",
    "date",
    "radio",
    "utility",
    "network",
    "awake",
    "timer",
    "weather",
    "world_clocks",
    "temperature",
];

pub fn builtin(name: &str) -> Option<&'static str> {
    match name {
        "clock" => Some(include_str!("../plugins/clock.lua")),
        "battery" => Some(include_str!("../plugins/battery.lua")),
        "aerospace" => Some(include_str!("../plugins/aerospace.lua")),
        "wm" => Some(include_str!("../plugins/wm.lua")),
        "volume" => Some(include_str!("../plugins/volume.lua")),
        "media" => Some(include_str!("../plugins/media.lua")),
        "spotify" => Some(include_str!("../plugins/spotify.lua")),
        "spaces" => Some(include_str!("../plugins/spaces.lua")),
        "command" => Some(include_str!("../plugins/command.lua")),
        "cpu" => Some(include_str!("../plugins/cpu.lua")),
        "memory" => Some(include_str!("../plugins/memory.lua")),
        "disc" | "disk" => Some(include_str!("../plugins/disc.lua")),
        "wifi" => Some(include_str!("../plugins/wifi.lua")),
        "bluetooth" => Some(include_str!("../plugins/bluetooth.lua")),
        "input_source" => Some(include_str!("../plugins/input_source.lua")),
        "time" => Some(include_str!("../plugins/time.lua")),
        "date" => Some(include_str!("../plugins/date.lua")),
        "radio" => Some(include_str!("../plugins/radio.lua")),
        "utility" => Some(include_str!("../plugins/utility.lua")),
        "network" => Some(include_str!("../plugins/network.lua")),
        "awake" => Some(include_str!("../plugins/awake.lua")),
        "timer" => Some(include_str!("../plugins/timer.lua")),
        "weather" => Some(include_str!("../plugins/weather.lua")),
        "world_clocks" => Some(include_str!("../plugins/world_clocks.lua")),
        "temperature" => Some(include_str!("../plugins/temperature.lua")),

        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn settings_button_is_visible_by_default_and_can_be_hidden() {
        assert!(Config::parse("").unwrap().bar.show_settings_button);
        assert!(
            !Config::parse("[bar]\nshow_settings_button=false")
                .unwrap()
                .bar
                .show_settings_button
        );
        assert!(Config::parse("[bar]\nshow_settings_button='no'").is_err());
        assert!(crate::theme::Theme::parse("test", "[bar]\nshow_settings_button=false").is_err());
    }

    #[test]
    fn widget_styles_validate_and_resolve_theme_colors() {
        let config = Config::parse("[widgets.time]\nshow_icon=false\npadding_left=12\nbackground='@accent/30'\n[widgets.time.label_style]\ncolor='@foreground'\nfont='Symbols Nerd Font Mono'").unwrap();
        assert_eq!(
            config.widgets["time"]["label_style"]["color"],
            config.theme_data.palette["foreground"]
        );
        assert!(
            config.widgets["time"]["background"]
                .as_str()
                .unwrap()
                .starts_with('#')
        );
        for invalid in [
            "label='changed content'",
            "show_icon='no'",
            "padding_left=-1",
            "background='#oops'",
            "icon_style={color='red'}",
            "label_style={typo=1}",
        ] {
            assert!(
                Config::parse(&format!("[widgets.time]\n{invalid}")).is_err(),
                "{invalid}"
            );
        }
        assert!(Config::parse("[widgets.'']\nshow_icon=false").is_err());
    }

    #[test]
    fn defaults_and_example_are_valid() {
        assert!(!Config::parse("").unwrap().bar.show_in_fullscreen);
        assert!(
            !Config::parse(include_str!("../examples/barbar.toml"))
                .unwrap()
                .bar
                .show_in_fullscreen
        );
        assert!(
            Config::parse("[bar]\nshow_in_fullscreen=true")
                .unwrap()
                .bar
                .show_in_fullscreen
        );
        Config::parse(include_str!("../examples/advanced.toml")).unwrap();
    }

    #[test]
    fn rejects_typos_duplicates_and_bad_geometry() {
        for s in [
            "[bar]\nheigth = 32",
            "[bar]\nheight = nan",
            "[bar]\npadding_top = -1",
            "[bar]\npadding_bottom = nan",
            "[bar]\npadding_bottom = 257",
            "[bar]\nbackground = '#oops'",
            "[[items]]\nname='x'\n[[items]]\nname='x'",
            "[[plugins]]\nname='x'\nsource='builtin:nope'",
            "[[items]]\nname='x'\nvalue=2",
        ] {
            assert!(Config::parse(s).is_err(), "accepted {s}");
        }
    }

    #[test]
    fn display_overrides_popups_and_styles_are_checked() {
        let config = Config::parse("[bar]\nheight=32\npadding_top=8\npadding_bottom=8\n[bar.display_overrides.2]\nheight=40\nblur=true\npadding_top=4").unwrap();
        assert_eq!(
            config.bar.height + config.bar.padding_top + config.bar.padding_bottom,
            48.
        );
        for config in [
            "[bar.display_overrides.2]\nheight=-1",
            "[bar.display_overrides.2]\npadding_top=-1",
            "[bar.display_overrides.2]\nheigth=30",
            "[[items]]\nname='x'\nopacity=2",
            "[[items]]\nname='x'\n[items.graph]\nhistory=0",
            "[[items]]\nname='x'\npopup=[{label='sub',children=[{label='disabled',enabled=false}]}]\n[items.label_style]\nsize=-1",
        ] {
            assert!(Config::parse(config).is_err(), "accepted {config}");
        }
        Config::parse("[[items]]\nname='x'\npopup=['plain',{label='sub',children=[{label='disabled',enabled=false}]}]").unwrap();
    }
}
