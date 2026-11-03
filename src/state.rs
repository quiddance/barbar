use crate::config::{Bar, Config, Item};
use anyhow::{Result, bail, ensure};
use serde::Serialize;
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
    pub bar: Bar,
    pub items: Vec<Item>,
}

#[derive(Clone)]
pub struct State {
    inner: Arc<RwLock<Snapshot>>,
    pub changed: watch::Sender<u64>,
    pub events: broadcast::Sender<Event>,
    pub shutdown: watch::Sender<bool>,
}

impl State {
    pub fn new(config: &Config) -> Self {
        Self {
            inner: Arc::new(RwLock::new(Snapshot {
                bar: config.bar.clone(),
                items: config.items.clone(),
            })),
            changed: watch::channel(0).0,
            events: broadcast::channel(128).0,
            shutdown: watch::channel(false).0,
        }
    }

    pub fn snapshot(&self) -> Snapshot {
        self.inner.read().unwrap().clone()
    }

    pub fn emit(&self, name: impl Into<String>, data: Value) {
        let _ = self.events.send(Event {
            name: name.into(),
            data,
        });
    }

    pub fn update(&self, f: impl FnOnce(&mut Snapshot) -> Result<()>) -> Result<()> {
        let mut current = self.inner.write().unwrap();
        // shortcut: clone bounded snapshots for atomic updates; use deltas if profiling warrants it.
        let mut next = current.clone();
        f(&mut next)?;
        if next != *current {
            *current = next;
            self.changed.send_modify(|n| *n = n.wrapping_add(1));
        }
        Ok(())
    }

    pub fn add(&self, item: Item) -> Result<()> {
        item.validate()?;
        self.update(|s| {
            ensure!(s.items.len() < 512, "item limit reached");
            ensure!(
                !s.items.iter().any(|i| i.name == item.name),
                "duplicate item {}",
                item.name
            );
            s.items.push(item);
            Ok(())
        })
    }

    pub fn set(&self, name: &str, patch: Value) -> Result<()> {
        self.update(|s| {
            let Some(item) = s.items.iter_mut().find(|i| i.name == name) else {
                bail!("unknown item {name}");
            };
            let Value::Object(patch) = patch else {
                bail!("patch must be an object");
            };
            ensure!(!patch.contains_key("name"), "set cannot rename an item");
            let mut value = serde_json::to_value(&*item)?;
            value.as_object_mut().unwrap().extend(patch);
            let next: Item = serde_json::from_value(value)?;
            next.validate()?;
            *item = next;
            Ok(())
        })
    }

    pub fn remove(&self, name: &str) -> Result<()> {
        self.update(|s| {
            s.items.retain(|i| i.name != name);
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
            if item.samples.len() == 256 {
                item.samples.remove(0);
            }
            item.samples.push(value);
            Ok(())
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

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
}
