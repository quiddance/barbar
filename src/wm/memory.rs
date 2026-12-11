use super::{
    model::{Engine, Window},
    tree::{Rect, Tree},
};
use anyhow::{Result, ensure};
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, BTreeSet};

#[derive(Clone, Debug, Default, Serialize, Deserialize, PartialEq)]
#[serde(default)]
pub struct Memory {
    pub apps: BTreeMap<String, String>,
    pub documents: BTreeMap<String, String>,
    pub monitors: BTreeMap<String, String>,
    pub layouts: BTreeMap<String, SavedWorkspace>,
    pub visible: BTreeMap<String, String>,
    pub monitor: String,
}
#[derive(Clone, Debug, Default, Serialize, Deserialize, PartialEq)]
pub struct SavedWorkspace {
    pub tree: Tree,
    pub windows: BTreeMap<u64, SavedWindow>,
    pub focused: Option<u64>,
    pub zoomed: Option<u64>,
}
#[derive(Clone, Debug, Serialize, Deserialize, PartialEq)]
pub struct SavedWindow {
    pub app_id: String,
    pub document: String,
    pub title: String,
    pub id: u64,
    pub pid: i32,
    pub floating: bool,
    pub frame: Rect,
}
impl Memory {
    pub fn validate(&self) -> Result<()> {
        ensure!(
            self.apps.len() <= 4096 && self.documents.len() <= 16384 && self.layouts.len() <= 128,
            "workspace memory capacity exceeded"
        );
        let mut slots = BTreeSet::new();
        for saved in self.layouts.values() {
            fn tree(t: &Tree, depth: usize, ids: &mut BTreeSet<u64>) -> Result<()> {
                ensure!(depth <= 48, "saved layout is too deeply nested");
                match t {
                    Tree::Window { id } => ensure!(ids.insert(*id), "duplicate saved layout slot"),
                    Tree::Split {
                        children, weights, ..
                    } => {
                        ensure!(
                            children.len() == weights.len()
                                && children.len() <= 4096
                                && weights
                                    .iter()
                                    .all(|w| w.is_finite() && *w > 0. && *w <= 1_000_000.),
                            "invalid saved split weights"
                        );
                        for child in children {
                            tree(child, depth + 1, ids)?;
                        }
                    }
                }
                Ok(())
            }
            let mut ids = BTreeSet::new();
            tree(&saved.tree, 0, &mut ids)?;
            ensure!(
                ids.iter()
                    .all(|id| saved.windows.get(id).is_some_and(|w| !w.floating)),
                "saved layout references an unknown or floating window"
            );
            for (slot, w) in &saved.windows {
                ensure!(
                    *slot > 0 && *slot < u64::MAX && slots.insert(*slot) && slots.len() <= 4096,
                    "invalid or duplicate saved window slot"
                );
                ensure!(
                    w.floating || ids.contains(slot),
                    "saved tiled window is missing from layout"
                );
                ensure!(
                    !w.app_id.is_empty()
                        && w.app_id.len() <= 1024
                        && w.document.len() <= 8192
                        && w.title.len() <= 2048,
                    "invalid saved window identity"
                );
                let r = w.frame;
                ensure!(
                    [r.x, r.y, r.width, r.height]
                        .iter()
                        .all(|n| n.is_finite() && n.abs() <= 1_000_000.)
                        && r.width > 0.
                        && r.height > 0.,
                    "invalid saved window frame"
                );
            }
            ensure!(
                [saved.focused, saved.zoomed]
                    .into_iter()
                    .flatten()
                    .all(|id| saved.windows.contains_key(&id)),
                "invalid saved focus"
            );
        }
        Ok(())
    }
}

impl Engine {
    // Match the entire app snapshot before using fallbacks, so a generic window cannot steal a document's slot.
    pub(super) fn match_saved_windows(
        &self,
        windows: &[Window],
        initial: bool,
    ) -> BTreeMap<u64, (String, u64)> {
        let mut result = BTreeMap::new();
        if !self.config.remember_app_workspaces {
            return result;
        }
        let mut used: BTreeSet<_> = self.memory_slots.values().copied().collect();
        // After initial discovery, only the same live window can reclaim a slot.
        for rank in 0..if initial { 4 } else { 1 } {
            for w in windows.iter().filter(|w| !self.windows.contains_key(&w.id)) {
                if result.contains_key(&w.id) {
                    continue;
                }
                let found = self
                    .memory
                    .layouts
                    .iter()
                    .filter(|(ws, _)| self.workspaces.contains_key(*ws))
                    .find_map(|(ws, saved)| {
                        saved
                            .windows
                            .iter()
                            .find(|(slot, old)| {
                                if used.contains(slot) || old.app_id != w.app_id {
                                    return false;
                                }
                                match rank {
                                    0 => {
                                        old.id == w.id
                                            && old.pid == w.pid
                                            && old.document == w.document
                                    }
                                    1 => !w.document.is_empty() && old.document == w.document,
                                    2 => {
                                        w.document.is_empty()
                                            && old.document.is_empty()
                                            && !w.title.is_empty()
                                            && old.title == w.title
                                    }
                                    _ => w.document.is_empty() && old.document.is_empty(),
                                }
                            })
                            .map(|(slot, _)| (ws.clone(), *slot))
                    });
                if let Some((ws, slot)) = found {
                    used.insert(slot);
                    result.insert(w.id, (ws, slot));
                }
            }
        }
        result
    }
    pub(super) fn remember_window(&mut self, id: u64, slot: Option<u64>) {
        if !self.config.remember_app_workspaces {
            return;
        }
        let slot = slot
            .or_else(|| self.memory_slots.get(&id).copied())
            .unwrap_or_else(|| {
                let used: BTreeSet<_> = self
                    .memory
                    .layouts
                    .values()
                    .flat_map(|s| s.windows.keys().copied())
                    .collect();
                (1..).find(|slot| !used.contains(slot)).unwrap()
            });
        self.memory_slots.insert(id, slot);
        let w = &self.windows[&id];
        for (name, saved) in &mut self.memory.layouts {
            if name != &w.workspace && saved.windows.remove(&slot).is_some() {
                saved.tree.remove(slot);
                if saved.focused == Some(slot) {
                    saved.focused = None;
                }
                if saved.zoomed == Some(slot) {
                    saved.zoomed = None;
                }
            }
        }
        let saved = self.memory.layouts.entry(w.workspace.clone()).or_default();
        // Tiled geometry comes from the tree; don't persist every AX geometry acknowledgement.
        let frame = if w.floating {
            w.frame
        } else {
            saved.windows.get(&slot).map(|w| w.frame).unwrap_or(w.frame)
        };
        saved.windows.insert(
            slot,
            SavedWindow {
                app_id: w.app_id.clone(),
                document: w.document.clone(),
                title: w.title.clone(),
                id: w.id,
                pid: w.pid,
                floating: w.floating,
                frame,
            },
        );
        if w.floating {
            saved.tree.remove(slot);
        } else if !saved.tree.contains(slot) {
            saved.tree.append(slot);
        }
        if saved.focused.is_none() {
            saved.focused = Some(slot);
        }
    }
    pub(super) fn restore_layout(&mut self, name: &str) {
        let Some(saved) = self.memory.layouts.get(name) else {
            return;
        };
        let mapping: BTreeMap<_, _> = self
            .memory_slots
            .iter()
            .filter(|(id, _)| self.windows.get(id).is_some_and(|w| w.workspace == name))
            .map(|(id, slot)| (*slot, *id))
            .collect();
        let ws = self.workspaces.get_mut(name).unwrap();
        let unremembered: Vec<_> = ws
            .tree
            .ids()
            .into_iter()
            .filter(|id| !self.memory_slots.contains_key(id))
            .collect();
        ws.tree = saved.tree.project(&mapping).unwrap_or_default();
        for id in unremembered {
            ws.tree.append(id);
        }
        ws.focused = saved.focused.and_then(|s| mapping.get(&s).copied());
        ws.zoomed = saved.zoomed.and_then(|s| mapping.get(&s).copied());
    }
    pub(super) fn remember_layouts(&mut self, names: &[String]) {
        if !self.config.remember_app_workspaces {
            return;
        }
        for id in self
            .windows
            .values()
            .filter(|w| names.contains(&w.workspace))
            .map(|w| w.id)
            .collect::<Vec<_>>()
        {
            self.remember_window(id, None);
        }
        for (name, ws) in &self.workspaces {
            if !names.contains(name) {
                continue;
            }
            let Some(saved) = self.memory.layouts.get_mut(name) else {
                continue;
            };
            let mapping: BTreeMap<_, _> = self
                .memory_slots
                .iter()
                .filter(|(id, _)| self.windows.get(id).is_some_and(|w| w.workspace == *name))
                .map(|(id, slot)| (*slot, *id))
                .collect();
            if saved.tree.project(&mapping).unwrap_or_default() != ws.tree {
                // An explicit rearrangement replaces the layout of the participating windows.
                saved.tree = ws.tree.project(&self.memory_slots).unwrap_or_default();
                saved.windows.retain(|slot, _| mapping.contains_key(slot));
            }
            saved.focused = ws
                .focused
                .and_then(|id| self.memory_slots.get(&id).copied());
            saved.zoomed = ws.zoomed.and_then(|id| self.memory_slots.get(&id).copied());
        }
    }
    pub(super) fn remember_focus(&mut self) {
        if !self.config.remember_app_workspaces {
            return;
        }
        self.memory.visible = self.visible.clone();
        self.memory.monitor = self.monitor.clone();
        if let Some(w) = self.focused.and_then(|id| self.windows.get(&id))
            && let Some(saved) = self.memory.layouts.get_mut(&w.workspace)
        {
            saved.focused = self.memory_slots.get(&w.id).copied();
        }
    }
    pub(super) fn forget_layout_app(&mut self, app: &str) {
        for saved in self.memory.layouts.values_mut() {
            let removed: Vec<_> = saved
                .windows
                .iter()
                .filter(|(_, w)| w.app_id == app)
                .map(|(slot, _)| *slot)
                .collect();
            for slot in removed {
                saved.windows.remove(&slot);
                saved.tree.remove(slot);
                if saved.focused == Some(slot) {
                    saved.focused = None;
                }
                if saved.zoomed == Some(slot) {
                    saved.zoomed = None;
                }
                self.memory_slots.retain(|_, s| *s != slot);
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::wm::model::tests::{engine, window};

    fn restarted(e: &Engine) -> Engine {
        let memory: Memory =
            serde_json::from_slice(&serde_json::to_vec(&e.memory).unwrap()).unwrap();
        memory.validate().unwrap();
        let mut next = Engine::new(e.config.clone(), memory);
        next.screens(e.displays.clone());
        next
    }
    fn fixture() -> Engine {
        let mut e = engine();
        e.app(10, (1..=5).map(window).collect(), true, Some(2));
        e.command("join right").unwrap();
        e.command("resize height +100").unwrap();
        e.command("layout v_accordion").unwrap();
        e.command("resize width +150").unwrap();
        e.observe_focus(10, Some(4));
        e.command("move-to-workspace 2").unwrap();
        e.observe_focus(10, Some(5));
        e.command("layout floating").unwrap();
        e.command("fullscreen").unwrap();
        e.memory.validate().unwrap();
        e
    }
    #[test]
    fn helper_restart_preserves_full_tree_ratios_order_floating_and_zoom() {
        let e = fixture();
        let mut next = restarted(&e);
        let mut windows: Vec<_> = e.windows.values().cloned().collect();
        windows.reverse();
        for w in &mut windows {
            w.floating = false;
            w.frame = window(w.id).frame;
        }
        next.app(10, windows, true, None);
        for name in ["1", "2"] {
            assert_eq!(next.workspaces[name].tree, e.workspaces[name].tree);
            assert_eq!(next.workspaces[name].zoomed, e.workspaces[name].zoomed);
        }
        assert_eq!(next.windows[&5].floating, e.windows[&5].floating);
        assert_eq!(next.windows[&5].frame, e.windows[&5].frame);
        assert_eq!(next.frames(), e.frames());
        assert_eq!(next.windows[&4].workspace, "2");
    }
    #[test]
    fn late_windows_and_repeated_restarts_do_not_erase_unclaimed_layout_slots() {
        let e = fixture();
        let original = e.memory.layouts.clone();
        let mut next = restarted(&e);
        next.app(10, vec![window(1)], false, None);
        assert_eq!(next.memory.layouts, original);
        next.remove(1);
        assert_eq!(next.memory.layouts, original);
        let mut next = restarted(&next);
        for id in [4, 3, 5, 2, 1] {
            next.app(10, vec![window(id)], false, None);
        }
        assert_eq!(next.frames(), e.frames());
        assert_eq!(next.workspaces["1"].tree, e.workspaces["1"].tree);
    }
    #[test]
    fn new_windows_do_not_reuse_saved_placement_in_a_running_app() {
        for document in ["", "file:///same-document"] {
            let mut e = engine();
            let mut old = window(1);
            old.document = document.into();
            old.title = "Glance".into();
            e.app(10, vec![old.clone(), window(2)], true, Some(1));
            e.command("move-to-workspace 2").unwrap();
            e.remove(1);
            e.command("workspace 3").unwrap();
            let mut new = old;
            new.id = 101;
            e.app(10, vec![window(2), new], true, Some(101));
            assert_eq!(e.windows[&101].workspace, "3");
            assert_eq!(e.focused, Some(101));
            assert!(e.visible.values().any(|ws| ws == "3"));
            assert_ne!(e.memory_slots[&101], 1);
            assert_eq!(e.memory.layouts["2"].windows[&1].id, 1);
            e.memory.validate().unwrap();
        }
    }
    #[test]
    fn closing_all_windows_does_not_restart_app_placement() {
        let mut e = engine();
        e.app(10, vec![], true, None);
        e.memory.apps.insert("test.app".into(), "2".into());
        e.app(10, vec![window(1)], true, None);
        assert_eq!(e.windows[&1].workspace, "2");
        e.app(10, vec![], true, None);
        e.command("workspace 3").unwrap();
        e.app(10, vec![window(2)], true, None);
        assert_eq!(e.windows[&2].workspace, "3");
        e.terminated(10);
        let mut returning = window(1);
        returning.id = 101;
        returning.pid = 20;
        e.app(20, vec![returning], true, None);
        assert_eq!(e.windows[&101].workspace, "2");
    }
    #[test]
    fn startup_workspace_rules_do_not_move_additional_windows_but_floating_rules_apply() {
        let mut e = engine();
        e.config.rules.push(crate::wm::config::Rule {
            app_id: "test.app".into(),
            workspace: Some("2".into()),
            floating: Some(true),
            ..Default::default()
        });
        e.app(10, vec![window(1)], true, None);
        assert_eq!(e.windows[&1].workspace, "2");
        e.command("workspace 3").unwrap();
        e.app(10, vec![window(1), window(2)], true, Some(2));
        assert_eq!(e.windows[&2].workspace, "3");
        assert!(e.windows[&2].floating);
    }
    #[test]
    fn partial_restart_discovery_restores_exact_windows_after_initial_snapshot() {
        let e = fixture();
        let mut next = restarted(&e);
        next.app(10, vec![window(1)], false, None);
        next.app(10, vec![window(1), window(2)], true, None);
        next.command("workspace 3").unwrap();
        next.app(10, (1..=5).map(window).collect(), true, None);
        for id in 1..=5 {
            assert_eq!(next.windows[&id].workspace, e.windows[&id].workspace);
            assert_eq!(next.memory_slots[&id], e.memory_slots[&id]);
        }
        assert_eq!(next.workspaces["1"].tree, e.workspaces["1"].tree);
        next.memory.validate().unwrap();
    }
    #[test]
    fn app_relaunch_matches_documents_before_titles_and_fallbacks() {
        let e = fixture();
        let mut next = restarted(&e);
        let mapping: BTreeMap<_, _> = (1..=5).map(|id| (id, id + 100)).collect();
        let windows = (1..=5)
            .rev()
            .map(|id| {
                let mut w = window(id);
                w.id += 100;
                w.pid = 20;
                w.title = "Changed title".into();
                w
            })
            .collect();
        next.app(20, windows, true, None);
        assert_eq!(
            next.workspaces["1"].tree,
            e.workspaces["1"].tree.project(&mapping).unwrap()
        );
        assert_eq!(next.windows[&104].workspace, "2");
        assert_eq!(
            next.frames(),
            e.frames()
                .into_iter()
                .map(|(id, rect)| (id + 100, rect))
                .collect()
        );

        let mut e = engine();
        let mut a = window(1);
        a.document.clear();
        a.title = "Editor".into();
        let mut b = window(2);
        b.document.clear();
        b.title = "Terminal".into();
        e.app(10, vec![a.clone(), b.clone()], true, None);
        let mut next = restarted(&e);
        a.id = 101;
        a.pid = 20;
        a.title = "New title".into();
        b.id = 102;
        b.pid = 20;
        next.app(20, vec![a, b], true, None);
        assert_eq!(next.workspaces["1"].tree.ids(), vec![101, 102]);
        assert_eq!(next.memory_slots.len(), 2);
    }
    #[test]
    fn explicit_rules_disabled_memory_removed_workspaces_and_forgetting_are_respected() {
        let mut e = fixture();
        e.config.rules.push(crate::wm::config::Rule {
            app_id: "test.app".into(),
            title: None,
            workspace: Some("3".into()),
            floating: Some(false),
        });
        let mut next = restarted(&e);
        next.app(10, (1..=5).map(window).collect(), true, None);
        assert!(
            next.windows
                .values()
                .all(|w| w.workspace == "3" && !w.floating)
        );
        next.memory.validate().unwrap();
        e.config.rules.clear();
        e.config.workspaces.retain(|ws| ws != "2");
        let mut next = restarted(&e);
        next.app(10, vec![window(4)], true, None);
        assert_ne!(next.windows[&4].workspace, "2");
        e.config.remember_app_workspaces = false;
        let mut next = restarted(&e);
        let memory = next.memory.clone();
        next.app(10, (1..=5).map(window).collect(), true, None);
        next.observe_focus(10, Some(1));
        next.command("layout v_tiles").unwrap();
        assert_eq!(next.memory, memory);
        e.config.remember_app_workspaces = true;
        e.command("forget-app test.app").unwrap();
        assert!(
            e.memory
                .layouts
                .values()
                .all(|s| s.windows.is_empty() && s.tree.ids().is_empty())
        );
        e.memory.validate().unwrap();
    }
    #[test]
    fn smaller_display_keeps_ratios_and_recovers_floating_bounds() {
        let e = fixture();
        let mut next = restarted(&e);
        let mut screens = e.displays.clone();
        screens[0].frame.width = 900.;
        screens[0].visible.width = 900.;
        next.screens(screens);
        next.app(10, (1..=5).map(window).collect(), true, None);
        assert_eq!(next.workspaces["1"].tree, e.workspaces["1"].tree);
        for frame in next.frames().values() {
            assert!(frame.x >= 0. && frame.x + frame.width <= 900.);
        }
        assert!(next.windows[&5].frame.x + next.windows[&5].frame.width <= 900.);
    }
    #[test]
    fn rearranging_another_workspace_preserves_closed_groups_and_forgetting_keeps_live_windows() {
        let mut e = fixture();
        let saved = e.memory.layouts["1"].tree.clone();
        e.remove(2);
        e.command("workspace 2").unwrap();
        e.command("layout v_tiles").unwrap();
        assert_eq!(e.memory.layouts["1"].tree, saved);
        e.command("forget-app test.app").unwrap();
        e.app(10, vec![window(6)], false, None);
        for w in e.windows.values().filter(|w| !w.floating) {
            assert!(e.workspaces[&w.workspace].tree.contains(w.id));
        }
        e.memory.validate().unwrap();
    }
    #[test]
    fn manual_tiling_overrides_an_apps_native_floating_default_after_restart() {
        let mut e = engine();
        let mut w = window(1);
        w.floating = true;
        e.app(10, vec![w.clone()], true, Some(1));
        e.command("layout tiling").unwrap();
        let mut next = restarted(&e);
        next.app(10, vec![w], true, Some(1));
        assert!(!next.windows[&1].floating);
        assert_eq!(next.workspaces["1"].tree, e.workspaces["1"].tree);
    }
    #[test]
    fn sparse_saved_slot_ids_do_not_overflow_when_a_new_window_arrives() {
        let mut e = engine();
        e.app(10, vec![window(1)], true, None);
        let saved = e.memory.layouts.get_mut("1").unwrap();
        let w = saved.windows.remove(&1).unwrap();
        saved.windows.insert(u64::MAX - 1, w);
        saved.tree = Tree::Window { id: u64::MAX - 1 };
        saved.focused = Some(u64::MAX - 1);
        let mut next = restarted(&e);
        next.app(10, vec![window(1), window(2)], true, None);
        next.memory.validate().unwrap();
        assert_eq!(next.memory_slots[&2], 1);
    }
    #[test]
    fn corrupt_trees_are_rejected_and_old_placement_memory_still_loads() {
        let old: Memory =
            serde_json::from_str(r#"{"apps":{"test.app":"2"},"documents":{},"monitors":{}}"#)
                .unwrap();
        old.validate().unwrap();
        assert!(old.layouts.is_empty());
        let mut bad = fixture().memory;
        if let Tree::Split { weights, .. } = &mut bad.layouts.get_mut("1").unwrap().tree {
            weights.clear();
        }
        assert!(bad.validate().is_err());
        let mut bad = fixture().memory;
        bad.layouts.get_mut("1").unwrap().tree = Tree::Window { id: 9999 };
        assert!(bad.validate().is_err());
        let mut bad = fixture().memory;
        bad.layouts
            .get_mut("1")
            .unwrap()
            .windows
            .values_mut()
            .next()
            .unwrap()
            .frame
            .width = -1.;
        assert!(bad.validate().is_err());
    }
}
