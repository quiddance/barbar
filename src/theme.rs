use anyhow::{Context, Result, bail, ensure};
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
        let mut definition: Definition = toml::from_str(DEFAULT)?;
        if name == "light" {
            combine(&mut definition, toml::from_str(LIGHT)?);
        }
        let external = dir.map(|dir| path(dir, name)).transpose()?;
        if let Some(file) = external.as_ref().filter(|file| file.is_file()) {
            combine(
                &mut definition,
                toml::from_str(&std::fs::read_to_string(file)?)
                    .with_context(|| format!("invalid theme {}", file.display()))?,
            );
        } else if !["default", "light"].contains(&name) {
            bail!("theme {name} was not found under themes/");
        }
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
        fn visit(value: &mut Value, key: &str, palette: &BTreeMap<String, String>) -> Result<()> {
            match value {
                Value::Object(map) => {
                    for (key, value) in map {
                        visit(value, key, palette)?;
                    }
                }
                Value::Array(array) => {
                    for value in array {
                        visit(value, key, palette)?;
                    }
                }
                Value::String(text)
                    if [
                        "background",
                        "foreground",
                        "accent",
                        "color",
                        "border_color",
                        "fill_color",
                        "hover_color",
                        "highlight_color",
                        "highlight_background",
                    ]
                    .contains(&key)
                        && text.starts_with('@') =>
                {
                    *text = resolve_color(text, palette, &mut BTreeSet::new())
                        .with_context(|| format!("resolving {key}"))?;
                }
                _ => (),
            }
            Ok(())
        }
        visit(value, "", &self.palette)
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
