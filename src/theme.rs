use anyhow::{Context, Result, ensure};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::{
    collections::{BTreeMap, BTreeSet},
    path::{Path, PathBuf},
    sync::OnceLock,
};

#[derive(Clone, Debug, Serialize, PartialEq)]
pub struct Theme {
    pub name: String,
    pub palette: BTreeMap<String, String>,
    pub bar: Value,
    pub item: Value,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Definition {
    #[serde(default)]
    palette: BTreeMap<String, String>,
    #[serde(default = "object")]
    bar: Value,
    #[serde(default = "object")]
    item: Value,
}
fn object() -> Value {
    json!({})
}

const COLOR_KEYS: &[&str] = &[
    "background",
    "foreground",
    "accent",
    "color",
    "border_color",
    "active_color",
    "inactive_color",
    "fill_color",
    "hover_color",
    "highlight_color",
    "highlight_background",
];

pub(crate) fn track_colors(value: &Value, colors: &mut BTreeMap<String, String>) {
    fn visit(value: &Value, path: &str, key: &str, colors: &mut BTreeMap<String, String>) {
        if let Value::Object(map) = value {
            for (key, value) in map {
                let escaped = key.replace('~', "~0").replace('/', "~1");
                visit(value, &format!("{path}/{escaped}"), key, colors);
            }
        } else {
            colors.retain(|p, _| p != path && !p.starts_with(&format!("{path}/")));
            if COLOR_KEYS.contains(&key)
                && let Some(text) = value.as_str().filter(|s| s.starts_with('@'))
            {
                colors.insert(path.to_string(), text.to_string());
            }
        }
    }
    visit(value, "", "", colors);
}

pub const DEFAULT: &str = include_str!("../themes/default.toml");
pub const LIGHT: &str = include_str!("../themes/light.toml");

fn builtin_default() -> &'static Theme {
    static THEME: OnceLock<Theme> = OnceLock::new();
    THEME.get_or_init(|| Theme::load("default", None).expect("valid bundled theme"))
}
impl Default for Theme {
    fn default() -> Self {
        builtin_default().clone()
    }
}
pub fn default_color(name: &str) -> String {
    builtin_default().palette[name].clone()
}

pub fn path(dir: &Path, name: &str) -> Result<PathBuf> {
    ensure!(
        !name.is_empty()
            && name.len() <= 128
            && ![".", ".."].contains(&name)
            && !name.contains(['/', '\\', '\0']),
        "invalid theme name"
    );
    Ok(dir.join("themes").join(format!("{name}.toml")))
}

impl Theme {
    pub fn load(name: &str, dir: Option<&Path>) -> Result<Self> {
        path(Path::new("."), name)?;
        let external = dir.map(|dir| path(dir, name)).transpose()?;
        let source = external
            .as_ref()
            .filter(|file| file.is_file())
            .map(std::fs::read_to_string)
            .transpose()?;
        ensure!(
            source.is_some() || ["default", "light"].contains(&name),
            "theme {name} was not found under themes/"
        );
        Self::parse(name, source.as_deref().unwrap_or(""))
    }

    pub fn parse(name: &str, source: &str) -> Result<Self> {
        path(Path::new("."), name)?;
        let mut definition: Definition = toml::from_str(DEFAULT)?;
        if name == "light" {
            combine(&mut definition, toml::from_str(LIGHT)?);
        }
        combine(
            &mut definition,
            toml::from_str(source).context("invalid theme")?,
        );
        ensure!(
            definition.palette.len() <= 128,
            "theme palette exceeds 128 colors"
        );
        let mut palette = BTreeMap::new();
        for key in definition.palette.keys() {
            palette.insert(
                key.clone(),
                resolve_color(
                    &format!("@{key}"),
                    &definition.palette,
                    &mut BTreeSet::new(),
                )?,
            );
        }
        let mut theme = Self {
            name: name.into(),
            palette,
            bar: definition.bar,
            item: definition.item,
        };
        let bar_keys = [
            "height",
            "margin",
            "offset",
            "padding",
            "padding_top",
            "padding_bottom",
            "gap",
            "corner_radius",
            "background",
            "foreground",
            "accent",
            "font",
            "font_size",
            "animation_ms",
            "blur",
            "shadow",
            "border_color",
            "border_width",
            "overflow",
            "position",
        ];
        let item_keys = [
            "show_icon",
            "icon_style",
            "label_style",
            "graph",
            "image_size",
            "corner_radius",
            "border_color",
            "border_width",
            "padding_left",
            "padding_right",
            "y_offset",
            "opacity",
            "color",
            "background",
            "hover_color",
            "highlight_color",
            "highlight_background",
            "width",
            "popup_width",
        ];
        ensure!(
            theme
                .bar
                .as_object()
                .is_some_and(|m| m.keys().all(|k| bar_keys.contains(&k.as_str()))),
            "theme.bar contains an unsupported property"
        );
        ensure!(
            theme
                .item
                .as_object()
                .is_some_and(|m| m.keys().all(|k| item_keys.contains(&k.as_str()))),
            "theme.item contains an unsupported property"
        );
        let mut bar = theme.bar.clone();
        theme.resolve(&mut bar)?;
        theme.bar = bar;
        let mut item = theme.item.clone();
        theme.resolve(&mut item)?;
        theme.item = item;
        Ok(theme)
    }

    pub fn resolve(&self, value: &mut Value) -> Result<()> {
        self.resolve_except(value, &BTreeMap::new())
    }

    pub(crate) fn resolve_except(
        &self,
        value: &mut Value,
        keep: &BTreeMap<String, String>,
    ) -> Result<()> {
        fn visit(
            value: &mut Value,
            key: &str,
            palette: &BTreeMap<String, String>,
            keep: &BTreeMap<String, String>,
        ) -> Result<()> {
            match value {
                Value::Object(map) => {
                    for (key, value) in map {
                        visit(value, key, palette, keep)?;
                    }
                }
                Value::Array(array) => {
                    for value in array {
                        visit(value, key, palette, keep)?;
                    }
                }
                Value::String(text) if COLOR_KEYS.contains(&key) && text.starts_with('@') => {
                    let name = text[1..].split('/').next().unwrap();
                    if keep.contains_key(name) {
                        return Ok(());
                    }
                    *text = resolve_color(text, palette, &mut BTreeSet::new())
                        .with_context(|| format!("resolving {key}"))?;
                }
                _ => (),
            }
            Ok(())
        }
        visit(value, "", &self.palette, keep)
    }

    pub fn apply(&self, config: &mut Value) -> Result<()> {
        let map = config.as_object_mut().context("config must be a table")?;
        let mut bar = self.bar.clone();
        if let Some(overrides) = map.get("bar") {
            crate::state::merge(&mut bar, overrides);
        }
        map.insert("bar".into(), bar);
        if let Some(Value::Array(items)) = map.get_mut("items") {
            for item in items {
                let mut defaults = self.item.clone();
                crate::state::merge(&mut defaults, item);
                *item = defaults;
            }
        }
        self.resolve(config)
    }
}

fn combine(base: &mut Definition, overrides: Definition) {
    base.palette.extend(overrides.palette);
    crate::state::merge(&mut base.bar, &overrides.bar);
    crate::state::merge(&mut base.item, &overrides.item);
}

fn resolve_color(
    value: &str,
    palette: &BTreeMap<String, String>,
    seen: &mut BTreeSet<String>,
) -> Result<String> {
    if let Some(reference) = value.strip_prefix('@') {
        let (name, opacity) = reference
            .split_once('/')
            .map_or((reference, None), |(name, opacity)| (name, Some(opacity)));
        ensure!(
            seen.len() < 32 && seen.insert(name.into()),
            "cyclic theme color {name}"
        );
        let mut color = resolve_color(
            palette
                .get(name)
                .with_context(|| format!("unknown theme color {name}"))?,
            palette,
            seen,
        )?;
        seen.remove(name);
        if let Some(opacity) = opacity {
            let opacity: f64 = opacity.parse().context("invalid theme opacity")?;
            ensure!(
                opacity.is_finite() && (0. ..=100.).contains(&opacity),
                "theme opacity must be 0..100"
            );
            color = format!(
                "{}{:02x}",
                &color[..7],
                (opacity * 255. / 100.).round() as u8
            );
        }
        Ok(color)
    } else {
        ensure!(
            crate::config::color(value),
            "theme colors must be #RRGGBB, #RRGGBBAA, or @palette_name"
        );
        Ok(value.into())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn builtin_foreground_tokens_have_contrast_on_their_bar() {
        fn luminance(hex: &str) -> f64 {
            [0.2126, 0.7152, 0.0722]
                .into_iter()
                .enumerate()
                .map(|(i, weight)| {
                    let c =
                        u8::from_str_radix(&hex[1 + i * 2..3 + i * 2], 16).unwrap() as f64 / 255.;
                    weight
                        * if c <= 0.04045 {
                            c / 12.92
                        } else {
                            ((c + 0.055) / 1.055).powf(2.4)
                        }
                })
                .sum()
        }
        for name in ["default", "light"] {
            let theme = Theme::load(name, None).unwrap();
            let bg = luminance(&theme.palette["background"]);
            for token in [
                "foreground",
                "muted",
                "accent",
                "success",
                "warning",
                "error",
                "blue",
                "teal",
                "peach",
                "maroon",
            ] {
                let fg = luminance(&theme.palette[token]);
                assert!(
                    (fg.max(bg) + 0.05) / (fg.min(bg) + 0.05) >= 4.5,
                    "{name}: {token}"
                );
            }
        }
    }
    #[test]
    fn palette_references_opacity_and_cycles_are_checked() {
        let theme = Theme::default();
        let mut value = json!({"color":"@accent/50", "label":"@accent"});
        theme.resolve(&mut value).unwrap();
        assert_eq!(value["color"], "#a6b8fa80");
        assert_eq!(value["label"], "@accent");
        let colors = BTreeMap::from([("a".into(), "@b".into()), ("b".into(), "@a".into())]);
        assert!(resolve_color("@a", &colors, &mut BTreeSet::new()).is_err());
        assert!(Theme::load("../bad", None).is_err());
        assert!(Theme::load("light", None).is_ok());
    }
}
