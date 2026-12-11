use crate::config::{Bar, Config, Item, Notification};
use anyhow::{Result, bail, ensure};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::sync::{Arc, RwLock};
use tokio::sync::{broadcast, watch};

#[derive(Clone, Debug, Serialize)]
pub struct Event {
    pub name: String,
    pub data: Value,
}

#[derive(Clone, Debug, Serialize, PartialEq)]
pub struct Snapshot {
    #[serde(skip_serializing)]
    pub plugin_names: Vec<String>,
    pub plugin_updates: usize,
    pub theme: crate::theme::Theme,
    pub calendar_app: String,
    pub bar: Bar,
    pub items: Vec<Item>,
    pub widgets: std::collections::BTreeMap<String, Value>,
    pub layout: Vec<String>,
    pub notifications: Vec<Notification>,
    pub animations: Vec<Animation>,
    pub detectors: Vec<String>,
}

#[derive(Clone, Debug, Serialize, PartialEq)]
pub struct Animation {
    pub id: u64,
    pub item: String,
    pub from: Item,
    pub to: Item,
    pub duration_ms: u64,
    pub easing: String,
    pub queue: bool,
}

#[derive(Clone)]
pub struct State {
    owner_order: usize,
    inner: Arc<RwLock<Arc<RwLock<Snapshot>>>>,
    sensors: Arc<RwLock<std::collections::BTreeMap<String, Value>>>,
    preview: Arc<RwLock<Option<AppearancePreview>>>,
    pub changed: watch::Sender<u64>,
    pub events: broadcast::Sender<Event>,
    pub shutdown: watch::Sender<bool>,
}

struct AppearancePreview {
    session: String,
    expires: std::time::Instant,
    config: Config,
}

impl State {
    pub fn new(config: &Config) -> Self {
        Self {
            owner_order: 0,
            inner: Arc::new(RwLock::new(Arc::new(RwLock::new(Snapshot {
                plugin_names: config.plugins.iter().map(|p| p.name.clone()).collect(),
                plugin_updates: 0,
                theme: config.theme_data.clone(),
                calendar_app: config.calendar_app.clone(),
                bar: config.bar.clone(),
                items: config.items.clone(),
                widgets: config.widgets.clone(),
                layout: config.layout.clone(),
                notifications: config.notifications.clone(),
                animations: vec![],
                detectors: config
                    .detectors
                    .iter()
                    .cloned()
                    .chain(config.items.iter().filter_map(|i| {
                        if i.kind == "space" {
                            Some("spaces".into())
                        } else if i.image == "media.artwork" {
                            Some("media".into())
                        } else {
                            None
                        }
                    }))
                    .collect::<std::collections::BTreeSet<_>>()
                    .into_iter()
                    .collect(),
            })))),
            sensors: Default::default(),
            preview: Default::default(),
            changed: watch::channel(0).0,
            events: broadcast::channel(128).0,
            shutdown: watch::channel(false).0,
        }
    }

    pub fn snapshot(&self) -> Snapshot {
        self.inner.read().unwrap().read().unwrap().clone()
    }

    pub fn preview(&self, session: &str, config: Option<Config>) -> Result<()> {
        ensure!(
            !session.is_empty() && session.len() <= 128,
            "invalid preview session"
        );
        if let Some(config) = &config {
            config.validate()?;
        }
        let mut preview = self.preview.write().unwrap();
        if let Some(active) = preview.as_ref()
            && active.session != session
            && active.expires > std::time::Instant::now()
        {
            ensure!(
                config.is_none(),
                "Another Settings window is previewing changes. Close its preview first."
            );
            return Ok(());
        }
        *preview = config.map(|config| AppearancePreview {
            session: session.into(),
            expires: std::time::Instant::now() + std::time::Duration::from_secs(20),
            config,
        });
        self.changed.send_modify(|n| *n = n.wrapping_add(1));
        Ok(())
    }

    pub fn expire_preview(&self) {
        let mut preview = self.preview.write().unwrap();
        if preview
            .as_ref()
            .is_some_and(|p| p.expires <= std::time::Instant::now())
        {
            *preview = None;
            self.changed.send_modify(|n| *n = n.wrapping_add(1));
        }
    }

    pub fn appearance_snapshot(&self) -> Result<Snapshot> {
        let mut snapshot = self.snapshot();
        let preview = self.preview.read().unwrap();
        if let Some(preview) = preview
            .as_ref()
            .filter(|p| p.expires > std::time::Instant::now())
        {
            let config = &preview.config;
            // Only replace inherited defaults; preserve the plugin's current values and content.
            fn inherit(current: &mut Value, old: &Value, new: &Value) {
                if current == old {
                    *current = new.clone();
                } else if let (Some(current), Some(old), Some(new)) =
                    (current.as_object_mut(), old.as_object(), new.as_object())
                {
                    for (key, value) in current {
                        if let (Some(old), Some(new)) = (old.get(key), new.get(key)) {
                            inherit(value, old, new);
                        }
                    }
                }
            }
            for item in snapshot.items.iter_mut().chain(
                snapshot
                    .animations
                    .iter_mut()
                    .flat_map(|a| [&mut a.from, &mut a.to]),
            ) {
                let mut value = serde_json::to_value(&*item)?;
                inherit(&mut value, &snapshot.theme.item, &config.theme_data.item);
                for (path, reference) in &item.theme_colors {
                    if let Some(color) = value.pointer_mut(path) {
                        *color = reference.clone().into();
                    }
                }
                snapshot
                    .theme
                    .resolve_except(&mut value, &config.theme_data.palette)?;
                config.theme_data.resolve(&mut value)?;
                if let Some(configured) = config.items.iter().find(|i| i.name == item.name) {
                    let configured = serde_json::to_value(configured)?;
                    for key in crate::config::WIDGET_STYLE_KEYS {
                        value[*key] = configured[*key].clone();
                    }
                }
                let owner = item.owner_order;
                let theme_colors = item.theme_colors.clone();
                *item = serde_json::from_value(value)?;
                item.owner_order = owner;
                item.theme_colors = theme_colors;
            }
            snapshot.bar = config.bar.clone();
            snapshot.widgets = config.widgets.clone();
            snapshot.layout = config.layout.clone();
            snapshot.theme = config.theme_data.clone();
        }
        Ok(snapshot)
    }

    pub fn with_owner(mut self, order: usize) -> Self {
        self.owner_order = order;
        self
    }

    pub fn emit(&self, name: impl Into<String>, data: Value) {
        let name = name.into();
        if name
            .strip_suffix(".changed")
            .is_some_and(|n| crate::config::DETECTORS.contains(&n))
        {
            self.sensors
                .write()
                .unwrap()
                .insert(name.clone(), data.clone());
        }
        if name == "spaces.changed" {
            let spaces = data["spaces"].as_array().cloned().unwrap_or_default();
            let _ = self.update(|s| {
                for item in s.items.iter_mut().filter(|i| i.kind == "space") {
                    item.highlight = spaces.iter().any(|space| {
                        space["id"].as_u64() == Some(item.space) && space["visible"] == true
                    });
                }
                Ok(())
            });
        }
        let _ = self.events.send(Event { name, data });
    }

    pub fn update(&self, f: impl FnOnce(&mut Snapshot) -> Result<()>) -> Result<()> {
        let target = self.inner.read().unwrap().clone();
        let mut current = target.write().unwrap();
        // shortcut: clone bounded snapshots for atomic updates; use deltas if profiling warrants it.
        let mut next = current.clone();
        f(&mut next)?;
        if next != *current {
            *current = next;
            self.changed.send_modify(|n| *n = n.wrapping_add(1));
        }
        Ok(())
    }

    pub fn add_value(&self, value: Value) -> Result<()> {
        let theme = self.snapshot().theme;
        let mut defaults = theme.item.clone();
        merge(&mut defaults, &value);
        theme.resolve(&mut defaults)?;
        let mut item: Item = serde_json::from_value(defaults)?;
        crate::theme::track_colors(&value, &mut item.theme_colors);
        self.add(item)
    }

    pub fn add(&self, mut item: Item) -> Result<()> {
        item.owner_order = self.owner_order;
        item.validate()?;
        self.update(|s| {
            ensure!(s.items.len() < 512, "item limit reached");
            ensure!(
                !s.items.iter().any(|i| i.name == item.name),
                "duplicate item {}",
                item.name
            );
            let index = if self.owner_order == 0 {
                s.items.len()
            } else {
                s.items
                    .iter()
                    .position(|i| i.owner_order > self.owner_order)
                    .unwrap_or(s.items.len())
            };
            s.items.insert(index, item);
            if s.items[index].kind == "space" && !s.detectors.iter().any(|d| d == "spaces") {
                s.detectors.push("spaces".into());
            }
            if s.items[index].image == "media.artwork" && !s.detectors.iter().any(|d| d == "media")
            {
                s.detectors.push("media".into());
            }
            s.detectors.sort();
            Ok(())
        })
    }

    pub fn set(&self, name: &str, mut patch: Value) -> Result<()> {
        let source = patch.clone();
        self.update(|s| {
            s.theme.resolve(&mut patch)?;
            let Value::Object(patch) = patch else {
                bail!("patch must be an object");
            };
            ensure!(!patch.contains_key("name"), "set cannot rename an item");
            let selector = selector(name)?;
            let mut matched = false;
            for item in s.items.iter_mut().filter(|i| selector(&i.name)) {
                let mut value = serde_json::to_value(&*item)?;
                merge(&mut value, &Value::Object(patch.clone()));
                let mut next: Item = serde_json::from_value(value)?;
                next.owner_order = item.owner_order;
                next.theme_colors = item.theme_colors.clone();
                crate::theme::track_colors(&source, &mut next.theme_colors);
                next.validate()?;
                *item = next;
                matched = true;
            }
            s.animations.retain(|a| !selector(&a.item));
            if s.items.iter().any(|i| i.kind == "space")
                && !s.detectors.iter().any(|d| d == "spaces")
            {
                s.detectors.push("spaces".into());
            }
            if s.items.iter().any(|i| i.image == "media.artwork")
                && !s.detectors.iter().any(|d| d == "media")
            {
                s.detectors.push("media".into());
            }
            ensure!(matched, "unknown item or empty selector {name}");
            s.detectors.sort();
            Ok(())
        })
    }

    pub fn remove(&self, name: &str) -> Result<()> {
        let selector = selector(name)?;
        self.update(|s| {
            s.items.retain(|i| !selector(&i.name));
            s.animations.retain(|a| !selector(&a.item));
            Ok(())
        })
    }

    pub fn push(&self, name: &str, value: f64) -> Result<()> {
        ensure!(
            value.is_finite() && (0. ..=1.).contains(&value),
            "sample must be in 0..1"
        );
        self.update(|s| {
            let Some(item) = s.items.iter_mut().find(|i| i.name == name) else {
                bail!("unknown item {name}");
            };
            if item.samples.len() == item.graph.history {
                item.samples.remove(0);
            }
            item.samples.push(value);
            Ok(())
        })
    }

    pub fn sensor(&self, name: &str) -> Option<Value> {
        self.sensors
            .read()
            .unwrap()
            .get(&format!("{name}.changed"))
            .cloned()
    }

    pub fn enable_detector(&self, name: &str) -> Result<()> {
        ensure!(
            crate::config::DETECTORS.contains(&name),
            "unknown detector {name}"
        );
        self.update(|s| {
            if !s.detectors.iter().any(|d| d == name) {
                s.detectors.push(name.into());
                s.detectors.sort();
            }
            Ok(())
        })
    }

    pub fn animate(
        &self,
        name: &str,
        patch: Value,
        duration_ms: u64,
        easing: String,
        queue: bool,
    ) -> Result<()> {
        ensure!(
            (1..=60_000).contains(&duration_ms),
            "duration must be 1..60000ms"
        );
        ensure!(
            ["linear", "ease_in", "ease_out", "ease_in_out"].contains(&easing.as_str()),
            "unknown easing"
        );
        fn validate(value: &Value, prefix: &str) -> Result<()> {
            let map = value
                .as_object()
                .ok_or_else(|| anyhow::anyhow!("animation patch must be an object"))?;
            for (key, value) in map {
                let path = format!("{prefix}{key}");
                if value.is_object() {
                    validate(value, &format!("{path}."))?;
                } else {
                    ensure!(
                        [
                            "width",
                            "value",
                            "opacity",
                            "y_offset",
                            "corner_radius",
                            "border_width",
                            "padding_left",
                            "padding_right",
                            "image_size",
                            "color",
                            "background",
                            "border_color",
                            "icon_style.size",
                            "label_style.size",
                            "icon_style.y_offset",
                            "label_style.y_offset",
                            "icon_style.padding",
                            "label_style.padding",
                            "icon_style.color",
                            "label_style.color",
                            "graph.line_width",
                            "graph.color",
                            "graph.fill_color"
                        ]
                        .contains(&path.as_str()),
                        "property {path} cannot be animated"
                    );
                }
            }
            Ok(())
        }
        validate(&patch, "")?;
        let matches = selector(name)?;
        self.update(|s| {
            let candidate = State::new(&Config {
                theme_data: s.theme.clone(),
                bar: s.bar.clone(),
                items: s.items.clone(),
                ..Default::default()
            });
            candidate.set(name, patch)?;
            let from: Vec<_> = s
                .items
                .iter()
                .filter(|i| matches(&i.name))
                .cloned()
                .collect();
            s.items = candidate.snapshot().items;
            if !queue {
                s.animations.retain(|a| !matches(&a.item));
            }
            ensure!(
                s.animations.len() + from.len() <= 512,
                "animation queue exceeds 512 requests"
            );
            static NEXT: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(1);
            for item in from {
                ensure!(
                    s.animations.iter().filter(|a| a.item == item.name).count() < 32,
                    "item animation queue exceeds 32 requests"
                );
                s.animations.push(Animation {
                    id: NEXT.fetch_add(1, std::sync::atomic::Ordering::Relaxed),
                    item: item.name.clone(),
                    to: s
                        .items
                        .iter()
                        .find(|i| i.name == item.name)
                        .unwrap()
                        .clone(),
                    from: item,
                    duration_ms,
                    easing: easing.clone(),
                    queue,
                });
            }
            Ok(())
        })
    }

    pub fn complete_animation(&self, id: u64) -> Result<bool> {
        let mut removed = false;
        self.update(|s| {
            let count = s.animations.len();
            s.animations.retain(|a| a.id != id);
            removed = count != s.animations.len();
            Ok(())
        })?;
        Ok(removed)
    }

    pub fn observe(&self, notification: Notification) -> Result<()> {
        self.update(|s| {
            let mut config = Config {
                notifications: s.notifications.clone(),
                ..Default::default()
            };
            if !config.notifications.contains(&notification) {
                config.notifications.push(notification);
            }
            config.validate()?;
            s.notifications = config.notifications;
            Ok(())
        })
    }

    pub fn configure(&self, mut patch: Value) -> Result<()> {
        self.update(|s| {
            s.theme.resolve(&mut patch)?;
            ensure!(patch.is_object(), "bar patch must be an object");
            let mut value = serde_json::to_value(&s.bar)?;
            merge(&mut value, &patch);
            let config = Config {
                bar: serde_json::from_value(value)?,
                ..Default::default()
            };
            config.validate()?;
            s.bar = config.bar;
            Ok(())
        })
    }

    pub fn move_item(&self, name: &str, index: usize) -> Result<()> {
        self.update(|s| {
            ensure!(
                index > 0 && index <= s.items.len(),
                "index must be 1..item count"
            );
            let at = s
                .items
                .iter()
                .position(|i| i.name == name)
                .ok_or_else(|| anyhow::anyhow!("unknown item {name}"))?;
            let item = s.items.remove(at);
            s.items.insert(index - 1, item);
            Ok(())
        })
    }

    pub fn sort(&self, names: Vec<String>) -> Result<()> {
        self.update(|s| {
            ensure!(
                names.len() == s.items.len(),
                "sort must name every item exactly once"
            );
            let mut remaining = s.items.clone();
            let mut ordered = Vec::with_capacity(names.len());
            for name in names {
                let at = remaining
                    .iter()
                    .position(|i| i.name == name)
                    .ok_or_else(|| anyhow::anyhow!("unknown or duplicate item {name}"))?;
                ordered.push(remaining.remove(at));
            }
            s.items = ordered;
            Ok(())
        })
    }

    pub fn batch(&self, operations: Vec<Operation>) -> Result<()> {
        ensure!(operations.len() <= 512, "batch exceeds 512 operations");
        self.update(|snapshot| {
            let candidate = State::new(&Config {
                theme_data: snapshot.theme.clone(),
                calendar_app: snapshot.calendar_app.clone(),
                bar: snapshot.bar.clone(),
                items: snapshot.items.clone(),
                widgets: snapshot.widgets.clone(),
                layout: snapshot.layout.clone(),
                notifications: snapshot.notifications.clone(),
                ..Default::default()
            })
            .with_owner(self.owner_order);
            candidate.update(|s| {
                s.plugin_names = snapshot.plugin_names.clone();
                s.plugin_updates = snapshot.plugin_updates;
                s.animations = snapshot.animations.clone();
                s.detectors = snapshot.detectors.clone();
                Ok(())
            })?;
            for operation in operations {
                match operation {
                    Operation::Add { item } => candidate.add_value(item)?,
                    Operation::Set { item, patch } => candidate.set(&item, patch)?,
                    Operation::Remove { item } => candidate.remove(&item)?,
                    Operation::Push { item, value } => candidate.push(&item, value)?,
                    Operation::Move { item, index } => candidate.move_item(&item, index)?,
                    Operation::Sort { items } => candidate.sort(items)?,
                    Operation::Configure { patch } => candidate.configure(patch)?,
                }
            }
            *snapshot = candidate.snapshot();
            Ok(())
        })
    }

    pub fn staged(&self, config: &Config) -> Self {
        let mut stage = Self::new(config);
        stage.events = self.events.clone();
        stage.changed = self.changed.clone();
        stage.sensors = self.sensors.clone();
        stage.preview = self.preview.clone();
        stage
    }

    pub fn activate(&self, stage: &State) -> Result<()> {
        *self.preview.write().unwrap() = None;
        let mut snapshot = stage.snapshot();
        self.update(|s| {
            snapshot.plugin_updates = s.plugin_updates;
            *s = snapshot;
            Ok(())
        })?;
        *stage.inner.write().unwrap() = self.inner.read().unwrap().clone();
        Ok(())
    }
}

#[derive(Debug, Deserialize)]
#[serde(tag = "command", rename_all = "snake_case", deny_unknown_fields)]
pub enum Operation {
    Add { item: Value },
    Set { item: String, patch: Value },
    Remove { item: String },
    Push { item: String, value: f64 },
    Move { item: String, index: usize },
    Sort { items: Vec<String> },
    Configure { patch: Value },
}

pub fn merge(target: &mut Value, patch: &Value) {
    if let (Value::Object(target), Value::Object(patch)) = (&mut *target, patch) {
        for (key, value) in patch {
            if let Some(current) = target.get_mut(key) {
                merge(current, value);
            } else {
                target.insert(key.clone(), value.clone());
            }
        }
    } else {
        *target = patch.clone();
    }
}

type Selector<'a> = Box<dyn Fn(&str) -> bool + 'a>;
fn selector(name: &str) -> Result<Selector<'_>> {
    if name.starts_with('/') && name.ends_with('/') && name.len() >= 2 {
        let regex = regex::Regex::new(&name[1..name.len() - 1])?;
        Ok(Box::new(move |name| regex.is_match(name)))
    } else {
        Ok(Box::new(move |item| item == name))
    }
}

#[cfg(test)]
mod tests {
    #[test]
    fn preview_re_resolves_plugin_tokens_without_recoloring_literal_overrides() {
        let base = crate::config::Config::default();
        let state = super::State::new(&base);
        state.add_value(serde_json::json!({"name":"track", "color":"@foreground", "icon_style":{"color":"@muted/80"}})).unwrap();
        let light = crate::config::Config::parse("theme='light'").unwrap();
        state.preview("test", Some(light.clone())).unwrap();
        let item = &state.appearance_snapshot().unwrap().items[0];
        assert_eq!(
            item.color.as_deref(),
            Some(light.theme_data.palette["foreground"].as_str())
        );
        assert_eq!(item.icon_style.color.as_deref(), Some("#626e83cc"));
        state
            .set(
                "track",
                serde_json::json!({"label":"Paused", "color":"@muted"}),
            )
            .unwrap();
        state.batch(vec![]).unwrap();
        assert_eq!(
            state.appearance_snapshot().unwrap().items[0]
                .color
                .as_deref(),
            Some(light.theme_data.palette["muted"].as_str())
        );
        // An explicit hex matching the old palette is still an intentional override.
        let literal = base.theme_data.palette["foreground"].clone();
        state
            .set(
                "track",
                serde_json::json!({"color":literal,"icon_style":{"color":null}}),
            )
            .unwrap();
        let item = &state.appearance_snapshot().unwrap().items[0];
        assert_eq!(item.color.as_deref(), Some(literal.as_str()));
        assert_eq!(item.icon_style.color, None);
        assert!(state.snapshot().items[0].theme_colors.is_empty());
        state.preview("test", None).unwrap();
        assert_eq!(state.appearance_snapshot().unwrap(), state.snapshot());
    }

    #[test]
    fn appearance_preview_is_leased_isolated_and_preserves_plugin_updates() {
        let base = crate::config::Config::parse("[[items]]\nname='cpu'\nlabel='10%'").unwrap();
        let state = super::State::new(&base);
        let candidate = crate::config::Config::parse(
            "[bar]\nheight=48\n[widgets.cpu]\nbackground='#123456'\nposition='left'",
        )
        .unwrap();
        state.preview("editor", Some(candidate.clone())).unwrap();
        assert_eq!(state.appearance_snapshot().unwrap().bar.height, 48.);
        assert_eq!(state.snapshot().bar.height, base.bar.height);
        state
            .set("cpu", serde_json::json!({"label":"20%"}))
            .unwrap();
        state.batch(vec![]).unwrap();
        assert_eq!(state.appearance_snapshot().unwrap().items[0].label, "20%");
        assert!(state.preview("other", Some(candidate.clone())).is_err());
        state.preview("other", None).unwrap();
        assert_eq!(state.appearance_snapshot().unwrap().bar.height, 48.);
        state.preview("editor", None).unwrap();
        assert_eq!(state.appearance_snapshot().unwrap(), state.snapshot());
        assert_eq!(state.snapshot().items[0].label, "20%");
        state.preview("editor", Some(candidate.clone())).unwrap();
        state.preview.write().unwrap().as_mut().unwrap().expires = std::time::Instant::now();
        state.expire_preview();
        assert_eq!(state.appearance_snapshot().unwrap(), state.snapshot());
        state.preview("editor", Some(candidate)).unwrap();
        state.activate(&state.staged(&base)).unwrap();
        assert!(state.preview.read().unwrap().is_none());
    }

    use super::*;

    #[test]
    fn selected_theme_applies_to_static_dynamic_and_batch_items() {
        let config =
            Config::parse("theme='light'\n[[items]]\nname='static'\ncolor='@accent'").unwrap();
        let state = State::new(&config);
        state
            .add_value(serde_json::json!({"name":"dynamic", "color":"@accent"}))
            .unwrap();
        state.batch(serde_json::from_value(serde_json::json!([{ "command":"add", "item":{"name":"batch", "icon_style":{"color":"@success"}} }])).unwrap()).unwrap();
        let snapshot = state.snapshot();
        for item in &snapshot.items {
            assert_eq!(item.hover_color, snapshot.theme.palette["hover"]);
        }
        assert_eq!(snapshot.items[0].color, snapshot.items[1].color);
        assert_eq!(
            snapshot.items[2].icon_style.color.as_ref().unwrap(),
            &snapshot.theme.palette["success"]
        );
        state
            .animate(
                "dynamic",
                serde_json::json!({"color":"@warning"}),
                100,
                "linear".into(),
                false,
            )
            .unwrap();
        assert_eq!(
            state.snapshot().items[1].color.as_ref().unwrap(),
            &snapshot.theme.palette["warning"]
        );
        assert!(
            state
                .set("dynamic", serde_json::json!({"color":"@typo"}))
                .is_err()
        );
    }
    use serde_json::json;

    #[test]
    fn plugin_ownership_survives_batches() {
        let config = Config::parse("[[plugins]]\nname='metrics'\nsource='builtin:cpu'").unwrap();
        let state = State::new(&config).with_owner(1);
        state
            .batch(vec![Operation::Add {
                item: json!({"name":"custom.cpu"}),
            }])
            .unwrap();
        assert_eq!(state.snapshot().plugin_names, ["metrics"]);
        assert_eq!(state.snapshot().items[0].owner_order, 1);
        state
            .batch(vec![Operation::Set {
                item: "custom.cpu".into(),
                patch: json!({"label":"42%"}),
            }])
            .unwrap();
        assert_eq!(state.snapshot().plugin_names, ["metrics"]);
    }

    #[test]
    fn mutations_are_validated_atomic_and_only_notify_on_change() {
        let s = State::new(&Config::default());
        let mut updates = s.changed.subscribe();
        s.add(Item {
            name: "test".into(),
            ..Item::default()
        })
        .unwrap();
        updates.borrow_and_update();
        s.set("test", json!({"label":"hello"})).unwrap();
        assert!(updates.has_changed().unwrap());
        updates.borrow_and_update();
        s.set("test", json!({"label":"hello"})).unwrap();
        assert!(!updates.has_changed().unwrap());
        assert!(s.set("test", json!({"label":"lost", "width":-1})).is_err());
        assert_eq!(s.snapshot().items[0].label, "hello");
        for n in 0..300 {
            s.push("test", f64::from(n) / 300.).unwrap();
        }
        assert_eq!(s.snapshot().items[0].samples.len(), 256);
        assert!(s.push("test", f64::NAN).is_err());
        assert!(s.set("test", json!({"typo":true})).is_err());
    }

    #[test]
    fn selectors_deep_styles_and_batches_are_atomic() {
        let state = State::new(&Config::default());
        for name in ["space.1", "space.2", "clock"] {
            state
                .add(Item {
                    name: name.into(),
                    ..Default::default()
                })
                .unwrap();
        }
        state
            .set("/^space\\./", json!({"icon_style":{"color":"#abcdef"}}))
            .unwrap();
        assert_eq!(
            state.snapshot().items[1].icon_style.color.as_deref(),
            Some("#abcdef")
        );
        assert_eq!(state.snapshot().items[1].icon_style.padding, 0.);
        let before = state.snapshot();
        let operations = serde_json::from_value(json!([
            {"command":"set","item":"clock","patch":{"label":"lost"}},
            {"command":"configure","patch":{"height":-1}}
        ]))
        .unwrap();
        assert!(state.batch(operations).is_err());
        assert_eq!(state.snapshot(), before);
        state.move_item("clock", 1).unwrap();
        assert_eq!(state.snapshot().items[0].name, "clock");
        assert!(state.sort(vec!["clock".into(); 3]).is_err());
        assert!(state.set("/[invalid/", json!({"drawing":false})).is_err());
    }

    #[test]
    fn animation_targets_and_history_limits_are_validated() {
        let state = State::new(&Config::default());
        state
            .add(Item {
                name: "graph".into(),
                graph: crate::config::GraphStyle {
                    history: 3,
                    ..Default::default()
                },
                ..Default::default()
            })
            .unwrap();
        for n in 0..5 {
            state.push("graph", f64::from(n) / 5.).unwrap();
        }
        assert_eq!(state.snapshot().items[0].samples, vec![0.4, 0.6, 0.8]);
        state
            .animate("graph", json!({"opacity":0.5}), 200, "linear".into(), false)
            .unwrap();
        assert_eq!(state.snapshot().items[0].opacity, 0.5);
        assert_eq!(state.snapshot().animations[0].from.opacity, 1.);
        assert!(
            state
                .animate(
                    "graph",
                    json!({"name":"renamed"}),
                    200,
                    "linear".into(),
                    false
                )
                .is_err()
        );
        assert!(
            state
                .animate("graph", json!({"opacity":-1}), 200, "linear".into(), false)
                .is_err()
        );
        state.set("graph", json!({"opacity":1})).unwrap();
        assert!(state.snapshot().animations.is_empty());
    }

    #[test]
    fn staging_preserves_live_state_and_redirects_future_updates() {
        let state = State::new(&Config::default());
        state
            .add(Item {
                name: "old".into(),
                ..Default::default()
            })
            .unwrap();
        let stage = state.staged(&Config::default());
        stage
            .add(Item {
                name: "new".into(),
                ..Default::default()
            })
            .unwrap();
        assert_eq!(state.snapshot().items[0].name, "old");
        state.activate(&stage).unwrap();
        stage
            .set("new", json!({"label":"after activation"}))
            .unwrap();
        assert_eq!(state.snapshot().items[0].label, "after activation");
    }

    #[test]
    fn animations_queue_in_order_and_completion_keeps_the_final_model() {
        let state = State::new(&Config::default());
        state
            .add(Item {
                name: "x".into(),
                ..Default::default()
            })
            .unwrap();
        state
            .animate("x", json!({"opacity":0.5}), 200, "linear".into(), false)
            .unwrap();
        state
            .animate("x", json!({"opacity":1}), 200, "linear".into(), true)
            .unwrap();
        let snapshot = state.snapshot();
        assert_eq!(snapshot.animations.len(), 2);
        assert_eq!(snapshot.animations[1].from.opacity, 0.5);
        assert_eq!(snapshot.animations[1].to.opacity, 1.);
        assert!(state.complete_animation(snapshot.animations[0].id).unwrap());
        assert!(!state.complete_animation(snapshot.animations[0].id).unwrap());
        assert_eq!(state.snapshot().items[0].opacity, 1.);
        assert_eq!(state.snapshot().animations.len(), 1);
    }
}
