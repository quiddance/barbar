use anyhow::{Context, Result, bail, ensure};
use serde::{Deserialize, Serialize};
use std::{collections::HashSet, path::Path};

#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(default, deny_unknown_fields)]
pub struct Config {
    pub theme: String,
    #[serde(skip)]
    pub theme_data: crate::theme::Theme,
    pub calendar_app: String,
    pub bar: Bar,
    pub items: Vec<Item>,
    pub plugins: Vec<Plugin>,
    pub auto_reload: bool,
    pub notifications: Vec<Notification>,
    pub detectors: Vec<String>,
}

impl Default for Config {
    fn default() -> Self {
        Self {
            theme: "default".into(),
            theme_data: Default::default(),
            calendar_app: "com.apple.iCal".into(),
            bar: Default::default(),
            items: vec![],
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
            overflow: "shrink".into(),
            display_overrides: Default::default(),
        }
    }
}

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq)]
#[serde(default, deny_unknown_fields)]
pub struct Item {
    #[serde(skip)]
    pub owner_order: usize,
    pub name: String,
    pub position: String,
    pub kind: String,
    pub icon: String,
    pub label: String,
    pub color: Option<String>,
    pub background: Option<String>,
    pub highlight: bool,
    pub hover_color: String,
    pub highlight_color: String,
    pub highlight_background: String,
    pub drawing: bool,
    pub clickable: bool,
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
            name: String::new(),
            position: "left".into(),
            kind: "item".into(),
            icon: String::new(),
            label: String::new(),
            color: None,
            background: None,
            highlight: false,
            hover_color: crate::theme::default_color("hover"),
            highlight_color: crate::theme::default_color("accent"),
            highlight_background: crate::theme::default_color("selection"),
            drawing: true,
            clickable: false,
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
            ["item", "graph", "slider", "bracket", "space", "alias"].contains(&self.kind.as_str()),
            "invalid kind for {}",
            self.name
        );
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

impl Config {
    #[cfg(test)]
    pub fn parse(s: &str) -> Result<Self> {
        Self::parse_in(s, None)
    }

    fn parse_in(s: &str, dir: Option<&Path>) -> Result<Self> {
        let mut value =
            serde_json::to_value(toml::from_str::<toml::Table>(s).context("invalid TOML config")?)?;
        let name = value
            .get("theme")
            .and_then(|v| v.as_str())
            .unwrap_or("default");
        let theme = crate::theme::Theme::load(name, dir)?;
        theme.apply(&mut value)?;
        if let Some(plugins) = value.get_mut("plugins").and_then(|v| v.as_array_mut()) {
            for plugin in plugins {
                let interval = match plugin["source"].as_str().unwrap_or("") {
                    "builtin:clock" | "builtin:time" => 1000,
                    "builtin:date" => 60_000,
                    "builtin:disc" | "builtin:disk" | "builtin:aerospace" => 10_000,
                    "builtin:bluetooth" => 15_000,
                    _ => 0,
                };
                if let Some(map) = plugin.as_object_mut() {
                    map.entry("interval_ms").or_insert(interval.into());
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
        ensure!(
            !self.calendar_app.is_empty()
                && self.calendar_app.len() <= 256
                && !self.calendar_app.contains('\0'),
            "invalid calendar_app"
        );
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
    "volume",
    "media",
    "spaces",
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
];

pub fn builtin(name: &str) -> Option<&'static str> {
    match name {
        "clock" => Some(include_str!("../plugins/clock.lua")),
        "battery" => Some(include_str!("../plugins/battery.lua")),
        "aerospace" => Some(include_str!("../plugins/aerospace.lua")),
        "volume" => Some(include_str!("../plugins/volume.lua")),
        "media" => Some(include_str!("../plugins/media.lua")),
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
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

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
        Config::parse("[bar.display_overrides.2]\nheight=40\nblur=true").unwrap();
        for config in [
            "[bar.display_overrides.2]\nheight=-1",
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
