use anyhow::{Context, Result, bail, ensure};
use serde::{Deserialize, Serialize};
use std::{collections::HashSet, path::Path};

#[derive(Clone, Debug, Default, Deserialize, Serialize)]
#[serde(default, deny_unknown_fields)]
pub struct Config {
    pub bar: Bar,
    pub items: Vec<Item>,
    pub plugins: Vec<Plugin>,
}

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
            background: "#181b24ee".into(),
            foreground: "#dce1ed".into(),
            accent: "#a6b8fa".into(),
            font: "SF Pro Text".into(),
            font_size: 12.,
            animation_ms: 120,
            position: "top".into(),
            displays: "all".into(),
            hidden: false,
        }
    }
}

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq)]
#[serde(default, deny_unknown_fields)]
pub struct Item {
    pub name: String,
    pub position: String,
    pub kind: String,
    pub icon: String,
    pub label: String,
    pub color: Option<String>,
    pub background: Option<String>,
    pub highlight: bool,
    pub drawing: bool,
    pub width: f64,
    pub display: u32,
    pub value: f64,
    pub samples: Vec<f64>,
    pub popup: Vec<String>,
    pub members: Vec<String>,
}

impl Default for Item {
    fn default() -> Self {
        Self {
            name: String::new(),
            position: "left".into(),
            kind: "item".into(),
            icon: String::new(),
            label: String::new(),
            color: None,
            background: None,
            highlight: false,
            drawing: true,
            width: 0.,
            display: 0,
            value: 0.,
            samples: vec![],
            popup: vec![],
            members: vec![],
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
}

pub fn color(s: &str) -> bool {
    let s = s.strip_prefix('#').unwrap_or("");
    matches!(s.len(), 6 | 8) && s.bytes().all(|b| b.is_ascii_hexdigit())
}

impl Item {
    pub fn validate(&self) -> Result<()> {
        ensure!(
            !self.name.is_empty() && self.name.len() <= 256,
            "item name must be 1–256 bytes"
        );
        ensure!(
            ["left", "center", "right", "notch_left", "notch_right"]
                .contains(&self.position.as_str()),
            "invalid position for {}",
            self.name
        );
        ensure!(
            ["item", "graph", "slider", "bracket"].contains(&self.kind.as_str()),
            "invalid kind for {}",
            self.name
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
            self.samples.len() <= 256
                && self
                    .samples
                    .iter()
                    .all(|v| v.is_finite() && (0. ..=1.).contains(v)),
            "samples must contain at most 256 values in 0..1"
        );
        ensure!(
            self.color.as_deref().is_none_or(color) && self.background.as_deref().is_none_or(color),
            "colors must be #RRGGBB or #RRGGBBAA"
        );
        ensure!(
            self.label.len() <= 4096
                && self.icon.len() <= 1024
                && self.popup.len() <= 128
                && self.popup.iter().all(|s| s.len() <= 4096),
            "item text is too large"
        );
        ensure!(
            self.members.len() <= 512 && self.members.iter().all(|m| m.len() <= 256),
            "invalid bracket members"
        );
        Ok(())
    }
}

impl Config {
    pub fn parse(s: &str) -> Result<Self> {
        let config: Self = toml::from_str(s).context("invalid TOML config")?;
        config.validate()?;
        Ok(config)
    }

    pub fn load(path: &Path) -> Result<Self> {
        Self::parse(
            &std::fs::read_to_string(path)
                .with_context(|| format!("reading {}", path.display()))?,
        )
    }

    pub fn validate(&self) -> Result<()> {
        let b = &self.bar;
        ensure!(b.animation_ms <= 2000, "animation_ms must be 0..2000");
        ensure!(
            b.height.is_finite() && (20. ..=128.).contains(&b.height),
            "bar.height must be 20..128"
        );
        for v in [b.margin, b.offset, b.padding, b.gap, b.corner_radius] {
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
            [&b.background, &b.foreground, &b.accent]
                .into_iter()
                .all(|s| color(s)),
            "colors must be #RRGGBB or #RRGGBBAA"
        );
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
                !p.name.is_empty() && names.insert(&p.name),
                "empty or duplicate plugin name"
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

pub fn builtin(name: &str) -> Option<&'static str> {
    match name {
        "clock" => Some(include_str!("../plugins/clock.lua")),
        "battery" => Some(include_str!("../plugins/battery.lua")),
        "aerospace" => Some(include_str!("../plugins/aerospace.lua")),
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn defaults_and_example_are_valid() {
        Config::parse("").unwrap();
        Config::parse(include_str!("../examples/barbar.toml")).unwrap();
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
}
