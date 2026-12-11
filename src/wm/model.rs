use super::{
    config::Config,
    tree::{Axis, Rect, Tree, direction, neighbor},
};
use anyhow::{Result, ensure};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::collections::{BTreeMap, BTreeSet};
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Display {
    pub id: String,
    pub index: u32,
    #[serde(default)]
    pub name: String,
    #[serde(default)]
    pub built_in: bool,
    pub frame: Rect,
    pub visible: Rect,
}
impl Display {
    pub fn matches(&self, selector: &str) -> bool {
        if selector == "main" {
            return self.index == 1;
        }
        if selector == "built-in" {
            return self.built_in;
        }
        if let Some(pattern) = selector.strip_prefix("name:") {
            return regex::RegexBuilder::new(pattern)
                .case_insensitive(true)
                .build()
                .is_ok_and(|r| r.is_match(&self.name));
        }
        self.id == selector || self.index.to_string() == selector
    }
}
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Window {
    pub id: u64,
    pub pid: i32,
    pub app_id: String,
    #[serde(default)]
    pub app_name: String,
    #[serde(default)]
    pub title: String,
    #[serde(default)]
    pub document: String,
    pub frame: Rect,
    #[serde(default)]
    pub minimized: bool,
    #[serde(default)]
    pub unavailable: bool,
    #[serde(default)]
    pub fullscreen: bool,
    #[serde(default)]
    pub floating: bool,
    #[serde(default)]
    pub workspace: String,
}
pub use super::memory::Memory;
#[derive(Clone, Debug, Serialize)]
pub struct Workspace {
    pub name: String,
    pub monitor: String,
    pub tree: Tree,
    pub focused: Option<u64>,
    pub zoomed: Option<u64>,
}
pub struct Engine {
    pub config: Config,
    pub memory: Memory,
    pub(super) memory_slots: BTreeMap<u64, u64>,
    initialized_apps: BTreeSet<i32>,
    pub windows: BTreeMap<u64, Window>,
    pub displays: Vec<Display>,
    pub workspaces: BTreeMap<String, Workspace>,
    pub visible: BTreeMap<String, String>,
    pub focused: Option<u64>,
    observed_focus: Option<u64>,
    pub monitor: String,
    pub mode: String,
    pub window_error: Option<String>,
    bar_reserves: BTreeMap<u32, (f64, f64)>,
    bar_main_only: bool,
}
impl Engine {
    pub fn new(config: Config, memory: Memory) -> Self {
        let workspaces = config
            .workspaces
            .iter()
            .map(|name| {
                (
                    name.clone(),
                    Workspace {
                        name: name.clone(),
                        monitor: String::new(),
                        tree: Tree::default(),
                        focused: None,
                        zoomed: None,
                    },
                )
            })
            .collect();
        Self {
            config,
            memory,
            memory_slots: BTreeMap::new(),
            initialized_apps: BTreeSet::new(),
            workspaces,
            windows: BTreeMap::new(),
            displays: vec![],
            visible: BTreeMap::new(),
            focused: None,
            observed_focus: None,
            monitor: String::new(),
            mode: "main".into(),
            window_error: None,
            bar_reserves: BTreeMap::new(),
            bar_main_only: false,
        }
    }
    pub fn set_bar(&mut self, bar: &crate::config::Bar) -> Result<()> {
        fn reserve(bar: &crate::config::Bar) -> (f64, f64) {
            if bar.hidden {
                return (0., 0.);
            }
            let height = bar.height + bar.padding_top + bar.padding_bottom + bar.offset;
            if bar.position == "bottom" {
                (0., height)
            } else {
                (height, 0.)
            }
        }
        self.bar_main_only = bar.displays == "main";
        self.bar_reserves.clear();
        self.bar_reserves.insert(0, reserve(bar));
        for (index, patch) in &bar.display_overrides {
            let mut value = serde_json::to_value(bar)?;
            value
                .as_object_mut()
                .unwrap()
                .extend(patch.as_object().unwrap().clone());
            self.bar_reserves
                .insert(*index, reserve(&serde_json::from_value(value)?));
        }
        Ok(())
    }
    pub fn screens(&mut self, displays: Vec<Display>) {
        if displays.is_empty() {
            return;
        }
        if self.displays.is_empty() && self.config.remember_app_workspaces {
            self.visible = self
                .memory
                .visible
                .iter()
                .filter(|(_, ws)| self.workspaces.contains_key(*ws))
                .map(|(m, ws)| (m.clone(), ws.clone()))
                .collect();
            self.monitor = self.memory.monitor.clone();
        }
        self.displays = displays;
        let fallback = self.displays[0].id.clone();
        for (name, workspace) in &mut self.workspaces {
            let desired = self
                .config
                .workspace_monitors
                .get(name)
                .or_else(|| self.memory.monitors.get(name));
            let selected = desired.and_then(|s| self.displays.iter().find(|d| d.matches(s)));
            workspace.monitor = selected.map(|d| d.id.clone()).unwrap_or_else(|| {
                if self.displays.iter().any(|d| d.id == workspace.monitor) {
                    workspace.monitor.clone()
                } else {
                    fallback.clone()
                }
            });
        }
        self.visible.retain(|monitor, ws| {
            self.displays.iter().any(|d| &d.id == monitor)
                && self.workspaces[ws].monitor == *monitor
        });
        for display in &self.displays {
            if self.visible.contains_key(&display.id) {
                continue;
            }
            if let Some(name) = self
                .config
                .workspaces
                .iter()
                .find(|n| {
                    self.workspaces[*n].monitor == display.id
                        && !self.visible.values().any(|v| v == *n)
                })
                .cloned()
            {
                self.visible.insert(display.id.clone(), name);
            } else if let Some(name) = self
                .config
                .workspaces
                .iter()
                .find(|n| {
                    !self.visible.values().any(|v| v == *n)
                        && !self.config.workspace_monitors.contains_key(*n)
                })
                .cloned()
            {
                self.workspaces.get_mut(&name).unwrap().monitor = display.id.clone();
                self.visible.insert(display.id.clone(), name);
            }
        }
        if !self.displays.iter().any(|d| d.id == self.monitor) {
            self.monitor = fallback;
        }
        if self.focused.is_some_and(|id| {
            self.windows
                .get(&id)
                .is_none_or(|w| !self.visible.values().any(|ws| ws == &w.workspace))
        }) {
            self.focused = self
                .windows
                .values()
                .find(|w| {
                    w.workspace == self.active() && !w.minimized && !w.unavailable && !w.fullscreen
                })
                .map(|w| w.id);
        }
    }
    fn active(&self) -> String {
        self.visible
            .get(&self.monitor)
            .cloned()
            .unwrap_or_else(|| self.config.workspaces[0].clone())
    }
    fn document_key(w: &Window) -> String {
        format!("{}\n{}", w.app_id, w.document)
    }
    pub fn app(&mut self, pid: i32, windows: Vec<Window>, complete: bool, focused: Option<u64>) {
        // shortcut: Late app-relaunch batches need an explicit restoration signal beyond the first complete snapshot.
        let initial = !self.initialized_apps.contains(&pid);
        if complete && !windows.is_empty() {
            self.initialized_apps.insert(pid);
        }
        if complete {
            let gone: Vec<_> = self
                .windows
                .values()
                .filter(|w| w.pid == pid && !windows.iter().any(|new| new.id == w.id))
                .map(|w| w.id)
                .collect();
            for id in gone {
                self.remove(id);
            }
        }
        for window in &windows {
            if self
                .windows
                .get(&window.id)
                .is_some_and(|old| old.pid != window.pid)
            {
                self.remove(window.id);
            }
        }
        let matches = self.match_saved_windows(&windows, initial);
        let mut restored = std::collections::BTreeSet::new();
        for mut window in windows {
            if let Some(old) = self.windows.get_mut(&window.id) {
                old.title = window.title;
                old.app_name = window.app_name;
                old.document = window.document;
                old.minimized = window.minimized;
                old.fullscreen = window.fullscreen;
                if self.visible.values().any(|ws| ws == &old.workspace) {
                    let on_screen = self.displays.iter().any(|d| {
                        (window.frame.x + window.frame.width).min(d.frame.x + d.frame.width)
                            - window.frame.x.max(d.frame.x)
                            > 40.
                            && (window.frame.y + window.frame.height)
                                .min(d.frame.y + d.frame.height)
                                - window.frame.y.max(d.frame.y)
                                > 40.
                    });
                    if on_screen
                        && !(old.floating && self.workspaces[&old.workspace].zoomed == Some(old.id))
                    {
                        old.frame = window.frame;
                    }
                }
                let id = old.id;
                if self.memory_slots.contains_key(&id) {
                    self.remember_window(id, None);
                }
                continue;
            }
            let saved = matches
                .get(&window.id)
                .and_then(|(ws, slot)| self.memory.layouts.get(ws)?.windows.get(slot))
                .cloned();
            let rule = self.config.rules.iter().find(|r| {
                r.app_id == window.app_id
                    && r.title.as_ref().is_none_or(|pattern| {
                        regex::Regex::new(pattern).is_ok_and(|r| r.is_match(&window.title))
                    })
            });
            let learned = if initial && self.config.remember_app_workspaces {
                (!window.document.is_empty())
                    .then(|| self.memory.documents.get(&Self::document_key(&window)))
                    .flatten()
                    .or_else(|| self.memory.apps.get(&window.app_id))
            } else {
                None
            };
            let destination = rule
                .filter(|_| initial || saved.is_some())
                .and_then(|r| r.workspace.as_ref())
                .or_else(|| matches.get(&window.id).map(|(ws, _)| ws))
                .or(learned)
                .filter(|ws| self.workspaces.contains_key(*ws))
                .cloned()
                .unwrap_or_else(|| self.active());
            window.workspace = destination.clone();
            window.floating = rule.and_then(|r| r.floating).unwrap_or_else(|| {
                self.config
                    .floating
                    .resolve(&window.app_id, window.floating)
            });
            if let Some(saved) = &saved {
                if rule.and_then(|r| r.floating).is_none()
                    && !self.config.floating.apps.contains(&window.app_id)
                    && !self.config.floating.tiled_apps.contains(&window.app_id)
                {
                    window.floating = saved.floating;
                }
                if window.floating && saved.floating {
                    let area = self.area(&self.workspaces[&destination]);
                    window.frame = saved.frame;
                    window.frame.width = window.frame.width.min(area.width);
                    window.frame.height = window.frame.height.min(area.height);
                    window.frame.x = window
                        .frame
                        .x
                        .clamp(area.x, area.x + area.width - window.frame.width);
                    window.frame.y = window
                        .frame
                        .y
                        .clamp(area.y, area.y + area.height - window.frame.height);
                }
            }
            if !window.floating {
                self.workspaces
                    .get_mut(&destination)
                    .unwrap()
                    .tree
                    .append(window.id);
            }
            let id = window.id;
            restored.insert(destination);
            self.windows.insert(id, window);
            self.remember_window(id, matches.get(&id).map(|(_, slot)| *slot));
        }
        for name in restored {
            if self.config.remember_app_workspaces {
                self.restore_layout(&name);
            }
        }
        self.repair_focus();
        // Repeated scan snapshots must not reopen a workspace after a command left it.
        if self.observed_focus != focused {
            self.observe_focus(pid, focused);
        }
    }
    pub fn terminated(&mut self, pid: i32) {
        self.initialized_apps.remove(&pid);
        let ids: Vec<_> = self
            .windows
            .values()
            .filter(|w| w.pid == pid)
            .map(|w| w.id)
            .collect();
        for id in ids {
            self.remove(id);
        }
    }
    pub fn availability(&mut self, pid: i32, windows: &[(u64, bool)]) {
        for (id, unavailable) in windows {
            if let Some(w) = self.windows.get_mut(id).filter(|w| w.pid == pid) {
                w.unavailable = *unavailable;
            }
        }
        if self
            .observed_focus
            .is_some_and(|id| self.windows.get(&id).is_some_and(|w| w.unavailable))
        {
            self.observed_focus = None;
        }
        self.repair_focus();
    }
    pub fn observe_focus(&mut self, pid: i32, focused: Option<u64>) {
        if let Some(id) = focused.filter(|id| {
            self.windows
                .get(id)
                .is_some_and(|w| w.pid == pid && !w.minimized && !w.unavailable)
        }) {
            // App activation is allowed to reveal an already managed window's workspace.
            if self.observed_focus != Some(id) || self.focused != Some(id) {
                self.observed_focus = Some(id);
                let ws = self.windows[&id].workspace.clone();
                self.reveal(&ws);
                self.focused = Some(id);
                self.workspaces.get_mut(&ws).unwrap().focused = Some(id);
                self.remember_focus();
            }
        }
    }
    pub(super) fn native_focus_target(
        &self,
        focused: Option<u64>,
        after_close_or_quit: bool,
    ) -> Option<u64> {
        if !after_close_or_quit {
            return focused;
        }
        let active = self.active();
        focused.filter(|id| self.windows.get(id).is_some_and(|w| w.workspace == active))
    }
    pub(super) fn app_activated(&mut self) {
        // App activation does not identify a window. A new one may not be discovered yet.
        // Let the bounded native focus query reveal only the window actually selected.
        self.observed_focus = None;
    }
    fn workspace_focus(&self, name: &str) -> Option<u64> {
        let ws = &self.workspaces[name];
        let usable = |id: &u64| {
            self.windows
                .get(id)
                .is_some_and(|w| w.workspace == name && !w.minimized && !w.unavailable)
        };
        ws.focused.filter(usable).or_else(|| {
            ws.tree
                .ids()
                .into_iter()
                .chain(self.windows.keys().copied())
                .find(usable)
        })
    }
    fn repair_focus(&mut self) {
        let next: Vec<_> = self
            .workspaces
            .keys()
            .map(|name| (name.clone(), self.workspace_focus(name)))
            .collect();
        for (name, id) in next {
            self.workspaces.get_mut(&name).unwrap().focused = id;
        }
        if self.focused.is_some_and(|id| {
            self.windows.get(&id).is_none_or(|w| {
                w.minimized || w.unavailable || !self.visible.values().any(|ws| ws == &w.workspace)
            })
        }) {
            self.focused = self.workspace_focus(&self.active());
        }
    }
    pub fn remove(&mut self, id: u64) {
        self.memory_slots.remove(&id);
        if let Some(window) = self.windows.remove(&id) {
            let ws = self.workspaces.get_mut(&window.workspace).unwrap();
            ws.tree.remove(id);
            if ws.focused == Some(id) {
                ws.focused = None;
            }
            if ws.zoomed == Some(id) {
                ws.zoomed = None;
            }
        }
        if self.observed_focus == Some(id) {
            self.observed_focus = None;
        }
        self.repair_focus();
    }
    fn reveal(&mut self, ws: &str) {
        let monitor = self.workspaces[ws].monitor.clone();
        self.visible.insert(monitor.clone(), ws.into());
        self.monitor = monitor;
    }
    fn area(&self, ws: &Workspace) -> Rect {
        let Some(d) = self.displays.iter().find(|d| d.id == ws.monitor) else {
            return Rect {
                width: 1440.,
                height: 900.,
                ..Rect::default()
            };
        };
        let gaps = &self.config.gaps;
        let top_gap = gaps
            .monitors
            .iter()
            .find(|g| d.matches(&g.monitor))
            .map(|g| g.top)
            .or(gaps.top)
            .unwrap_or(gaps.outer);
        let (bar_top, bar_bottom) = if self.bar_main_only && d.index != 1 {
            (0., 0.)
        } else {
            self.bar_reserves
                .get(&d.index)
                .or_else(|| self.bar_reserves.get(&0))
                .copied()
                .unwrap_or_default()
        };
        let x = d.visible.x + gaps.left.unwrap_or(gaps.outer);
        let right = d.visible.x + d.visible.width - gaps.right.unwrap_or(gaps.outer);
        let top = (d.visible.y + top_gap).max(d.frame.y + bar_top + gaps.outer);
        let bottom = (d.visible.y + d.visible.height - gaps.bottom.unwrap_or(gaps.outer))
            .min(d.frame.y + d.frame.height - bar_bottom - gaps.outer);
        Rect {
            x,
            y: top,
            width: (right - x).max(1.),
            height: (bottom - top).max(1.),
        }
    }
    fn monitor_target(&self, selector: &str) -> Result<String> {
        if selector == "next" || selector == "prev" {
            let mut displays: Vec<_> = self.displays.iter().collect();
            displays.sort_by(|a, b| {
                a.frame
                    .x
                    .total_cmp(&b.frame.x)
                    .then(a.frame.y.total_cmp(&b.frame.y))
            });
            let index = displays
                .iter()
                .position(|d| d.id == self.monitor)
                .ok_or_else(|| anyhow::anyhow!("current monitor not connected"))?;
            let target = if selector == "next" {
                index.checked_add(1)
            } else {
                index.checked_sub(1)
            };
            return target
                .and_then(|i| displays.get(i))
                .map(|d| d.id.clone())
                .ok_or_else(|| anyhow::anyhow!("no {selector} monitor"));
        }
        self.displays
            .iter()
            .find(|d| d.matches(selector))
            .map(|d| d.id.clone())
            .ok_or_else(|| anyhow::anyhow!("monitor not connected"))
    }
    fn move_window(&mut self, id: u64, destination: &str) {
        let window = self.windows.get_mut(&id).unwrap();
        let source = window.workspace.clone();
        if source == destination {
            return;
        }
        window.workspace = destination.into();
        let old = self.workspaces.get_mut(&source).unwrap();
        old.tree.remove(id);
        if old.zoomed == Some(id) {
            old.zoomed = None;
        }
        let next = self.workspaces.get_mut(destination).unwrap();
        if !window.floating {
            next.tree.append(id);
        }
        next.focused = Some(id);
        if self.config.remember_app_workspaces {
            self.memory
                .apps
                .insert(window.app_id.clone(), destination.into());
            if !window.document.is_empty() {
                self.memory
                    .documents
                    .insert(Self::document_key(window), destination.into());
            }
        }
        self.focused = self
            .windows
            .values()
            .find(|w| w.workspace == source && !w.minimized && !w.unavailable && !w.fullscreen)
            .map(|w| w.id);
        self.workspaces.get_mut(&source).unwrap().focused = self.focused;
    }
    pub fn frames(&self) -> BTreeMap<u64, Rect> {
        self.layout_frames(Some(self.config.accordion_padding))
    }
    fn layout_frames(&self, accordion_padding: Option<f64>) -> BTreeMap<u64, Rect> {
        let mut result = BTreeMap::new();
        for ws in self.workspaces.values() {
            let mut tree = ws.tree.clone();
            for window in self.windows.values().filter(|w| {
                w.workspace == ws.name && (w.minimized || w.unavailable || w.fullscreen)
            }) {
                tree.remove(window.id);
            }
            tree.frames(
                self.area(ws),
                self.config.gaps.inner,
                accordion_padding,
                ws.focused,
                &mut result,
            );
            if accordion_padding.is_some()
                && let Some(id) = ws.zoomed.filter(|id| {
                    self.windows
                        .get(id)
                        .is_some_and(|w| !w.minimized && !w.unavailable && !w.fullscreen)
                })
            {
                result.insert(id, self.area(ws));
            }
        }
        result
    }
    pub fn command(&mut self, command: &str) -> Result<Value> {
        self.config.validate_command(command)?;
        let (verb, arg) = command.split_once(' ').unwrap_or((command, ""));
        let arg = arg.trim();
        ensure!(
            !self.displays.is_empty()
                || matches!(verb, "query" | "mode" | "stop" | "exec" | "reload-config"),
            "display information is not available yet"
        );
        let current = self.active();
        let layout_window = self.focused;
        match verb {
            "query" => return Ok(self.snapshot()),
            "minimize-window" => {
                let id = arg.parse::<u64>()?;
                let window = self
                    .windows
                    .get(&id)
                    .ok_or_else(|| anyhow::anyhow!("window is no longer managed"))?;
                ensure!(
                    !window.fullscreen,
                    "leave native fullscreen before minimizing this window"
                );
                self.window_error = None;
                return Ok(json!({"minimize":{"id":id,"pid":window.pid}}));
            }
            "workspace" => {
                self.reveal(arg);
                self.focused = self.workspace_focus(arg);
            }
            "mode" => self.mode = arg.into(),
            "forget-app" => {
                self.forget_layout_app(arg);
                self.memory.apps.remove(arg);
                self.memory
                    .documents
                    .retain(|k, _| !k.starts_with(&format!("{arg}\n")));
            }
            "focus-monitor" | "move-workspace-to-monitor" => {
                let target = self.monitor_target(arg)?;
                if verb == "move-workspace-to-monitor" {
                    let old = self.workspaces[&current].monitor.clone();
                    self.visible.remove(&old);
                    if let Some(other) = self.visible.get(&target).cloned() {
                        self.workspaces.get_mut(&other).unwrap().monitor = old.clone();
                        self.visible.insert(old, other);
                    }
                    self.workspaces.get_mut(&current).unwrap().monitor = target.clone();
                    self.memory.monitors.insert(current.clone(), target.clone());
                    self.visible.insert(target.clone(), current.clone());
                }
                self.monitor = target;
                self.focused = self
                    .visible
                    .get(&self.monitor)
                    .and_then(|ws| self.workspace_focus(ws));
            }
            "balance" => self.workspaces.get_mut(&current).unwrap().tree.balance(),
            "flatten" => {
                let ws = self.workspaces.get_mut(&current).unwrap();
                let ids = ws.tree.ids();
                ws.tree = Tree::default();
                for id in ids {
                    ws.tree.append(id);
                }
            }
            "stop" | "exec" | "reload-config" => {}
            _ => {
                let id = self
                    .focused
                    .filter(|id| {
                        self.windows
                            .get(id)
                            .is_some_and(|w| !w.minimized && !w.unavailable && !w.fullscreen)
                    })
                    .ok_or_else(|| anyhow::anyhow!("no focused managed window"))?;
                let source = self.windows[&id].workspace.clone();
                let frames = self.frames();
                match verb {
                    "move-to-workspace" => self.move_window(id, arg),
                    "move-to-monitor" => {
                        let target = self.monitor_target(arg)?;
                        let destination =
                            self.visible.get(&target).cloned().ok_or_else(|| {
                                anyhow::anyhow!("target monitor has no workspace")
                            })?;
                        self.move_window(id, &destination);
                    }
                    "focus" | "move" | "join" => {
                        // Overlapping accordion frames are ambiguous; navigate their logical tiles.
                        let mut local: BTreeMap<_, _> = self
                            .layout_frames(None)
                            .into_iter()
                            .filter(|(i, _)| self.windows[i].workspace == source)
                            .collect();
                        if verb == "focus" {
                            local.extend(
                                self.windows
                                    .values()
                                    .filter(|w| {
                                        w.workspace == source
                                            && w.floating
                                            && !w.minimized
                                            && !w.unavailable
                                            && !w.fullscreen
                                    })
                                    .map(|w| (w.id, w.frame)),
                            );
                        }
                        if let Some(target) = neighbor(id, arg, &local) {
                            let ws = self.workspaces.get_mut(&source).unwrap();
                            match verb {
                                "focus" => {
                                    self.focused = Some(target);
                                    ws.focused = Some(target);
                                }
                                "move" => ws.tree.swap(id, target),
                                _ => {
                                    let (axis, _) = direction(arg);
                                    ws.tree.join(
                                        id,
                                        target,
                                        if axis == Axis::Horizontal {
                                            Axis::Vertical
                                        } else {
                                            Axis::Horizontal
                                        },
                                    );
                                }
                            }
                        }
                    }
                    "detach" => {
                        let (axis, after) = direction(arg);
                        self.workspaces
                            .get_mut(&source)
                            .unwrap()
                            .tree
                            .detach(id, axis, after);
                    }
                    "layout" => {
                        let ws = self.workspaces.get_mut(&source).unwrap();
                        let window = self.windows.get_mut(&id).unwrap();
                        let (axis, accordion) = ws.tree.parent_layout(id);
                        let current = |candidate: &str| match candidate {
                            "floating" => window.floating,
                            "tiling" => !window.floating,
                            "tiles" => !window.floating && !accordion,
                            "accordion" => !window.floating && accordion,
                            "horizontal" => !window.floating && axis == Axis::Horizontal,
                            "vertical" => !window.floating && axis == Axis::Vertical,
                            "h_tiles" => !window.floating && !accordion && axis == Axis::Horizontal,
                            "v_tiles" => !window.floating && !accordion && axis == Axis::Vertical,
                            "h_accordion" => {
                                !window.floating && accordion && axis == Axis::Horizontal
                            }
                            "v_accordion" => {
                                !window.floating && accordion && axis == Axis::Vertical
                            }
                            _ => false,
                        };
                        if let Some(layout) =
                            arg.split_whitespace().find(|candidate| !current(candidate))
                        {
                            if layout == "floating" {
                                window.floating = true;
                                window.frame = frames.get(&id).copied().unwrap_or(window.frame);
                                ws.tree.remove(id);
                                if ws.zoomed == Some(id) {
                                    ws.zoomed = None;
                                }
                            } else {
                                if window.floating {
                                    window.floating = false;
                                    ws.tree.append(id);
                                }
                                let orientation = match layout {
                                    "horizontal" | "h_tiles" | "h_accordion" => {
                                        Some(Axis::Horizontal)
                                    }
                                    "vertical" | "v_tiles" | "v_accordion" => Some(Axis::Vertical),
                                    "toggle" => Some(if axis == Axis::Horizontal {
                                        Axis::Vertical
                                    } else {
                                        Axis::Horizontal
                                    }),
                                    _ => None,
                                };
                                let style = match layout {
                                    "tiles" | "h_tiles" | "v_tiles" => Some(false),
                                    "accordion" | "h_accordion" | "v_accordion" => Some(true),
                                    _ => None,
                                };
                                ws.tree.layout(id, orientation, style);
                            }
                        }
                    }
                    "resize" => {
                        let words: Vec<_> = arg.split_whitespace().collect();
                        let axis = if words[0] == "smart" {
                            self.workspaces[&source].tree.parent_layout(id).0
                        } else if words[0] == "width" {
                            Axis::Horizontal
                        } else {
                            Axis::Vertical
                        };
                        let area = self.area(&self.workspaces[&source]);
                        self.workspaces.get_mut(&source).unwrap().tree.resize(
                            id,
                            axis,
                            words[1].parse()?,
                            if axis == Axis::Horizontal {
                                area.width
                            } else {
                                area.height
                            },
                            self.config.gaps.inner,
                        );
                    }
                    "fullscreen" => {
                        let ws = self.workspaces.get_mut(&source).unwrap();
                        ws.zoomed = if ws.zoomed == Some(id) {
                            None
                        } else {
                            Some(id)
                        };
                    }
                    "close" => return Ok(json!({"close":id})),
                    _ => unreachable!(),
                }
            }
        }
        if matches!(
            verb,
            "move"
                | "join"
                | "detach"
                | "layout"
                | "resize"
                | "balance"
                | "flatten"
                | "fullscreen"
                | "move-to-workspace"
                | "move-to-monitor"
        ) {
            let destination = layout_window
                .and_then(|id| self.windows.get(&id))
                .map(|w| w.workspace.clone())
                .unwrap_or_else(|| current.clone());
            self.remember_layouts(&[current, destination]);
        }
        if verb != "forget-app" {
            self.remember_focus();
        }
        ensure!(
            self.memory.apps.len() <= 4096 && self.memory.documents.len() <= 16384,
            "workspace memory capacity reached"
        );
        Ok(json!({}))
    }
    pub fn plan(&self, focus: bool) -> Value {
        if self.displays.is_empty() {
            return json!({"windows":[],"borders":self.config.borders,"bindings":self.config.bindings(&self.mode)});
        }
        let frames = self.frames();
        let corner = self
            .displays
            .iter()
            .max_by(|a, b| (a.frame.y + a.frame.height).total_cmp(&(b.frame.y + b.frame.height)));
        let mut windows = vec![];
        for window in self.windows.values() {
            if window.minimized || window.unavailable || window.fullscreen {
                continue;
            }
            let ws = &self.workspaces[&window.workspace];
            let visible = self.visible.get(&ws.monitor) == Some(&window.workspace);
            let mut frame = if window.floating && ws.zoomed != Some(window.id) {
                window.frame
            } else {
                frames.get(&window.id).copied().unwrap_or(window.frame)
            };
            if !visible && let Some(d) = corner {
                frame.x = d.frame.x + d.frame.width - 1.;
                frame.y = d.frame.y + d.frame.height - 1.;
            }
            windows.push(json!({"id":window.id,"pid":window.pid,"frame":frame,"visible":visible,"focused":self.focused==Some(window.id),"raise":focus&&visible&&self.focused==Some(window.id)}));
        }
        json!({"windows":windows,"borders":self.config.borders,"bindings":self.config.bindings(&self.mode)})
    }
    pub fn snapshot(&self) -> Value {
        json!({"enabled":true,"window_error":self.window_error,"mode":self.mode,"focused":self.focused,"monitor":self.monitor,"workspaces":self.config.workspaces.iter().map(|name| &self.workspaces[name]).map(|w|json!({"name":w.name,"monitor":w.monitor,"visible":self.visible.get(&w.monitor)==Some(&w.name),"focused":self.active()==w.name,"tree":w.tree,"windows":self.windows.values().filter(|v|v.workspace==w.name).collect::<Vec<_>>()})).collect::<Vec<_>>(),"displays":self.displays})
    }
}
#[cfg(test)]
pub mod tests {
    use super::*;
    pub fn engine() -> Engine {
        let mut e = Engine::new(Config::default(), Memory::default());
        e.screens(vec![Display {
            id: "screen-a".into(),
            index: 1,
            name: "Built-in Retina Display".into(),
            built_in: true,
            frame: Rect {
                x: 0.,
                y: 0.,
                width: 1200.,
                height: 800.,
            },
            visible: Rect {
                x: 0.,
                y: 25.,
                width: 1200.,
                height: 775.,
            },
        }]);
        e
    }
    pub fn window(id: u64) -> Window {
        Window {
            id,
            pid: 10,
            app_id: "test.app".into(),
            app_name: "Test App".into(),
            title: "Test".into(),
            document: format!("file:///doc-{id}"),
            frame: Rect {
                x: 10.,
                y: 30.,
                width: 400.,
                height: 300.,
            },
            minimized: false,
            unavailable: false,
            fullscreen: false,
            floating: false,
            workspace: String::new(),
        }
    }
    #[test]
    fn stale_focus_cannot_reopen_the_workspace_we_just_left() {
        let mut e = engine();
        e.app(10, vec![window(1)], true, Some(1));
        e.command("workspace 2").unwrap();
        e.app(10, vec![window(1)], true, Some(1));
        assert_eq!(e.active(), "2");
        assert_eq!(e.focused, None);
    }
    #[test]
    fn quit_fallback_keeps_the_empty_workspace_selected() {
        let mut e = engine();
        e.app(10, vec![window(1)], true, Some(1));
        e.command("workspace 2").unwrap();
        let mut other = window(2);
        other.pid = 20;
        other.app_id = "other.app".into();
        e.app(20, vec![other], true, Some(2));

        // macOS may focus the previously active app before or after reporting the quit.
        e.app_activated();
        assert_eq!(e.active(), "2");
        e.terminated(20);
        let fallback = e.native_focus_target(Some(1), true);
        e.observe_focus(10, fallback);
        assert_eq!(e.active(), "2");
        assert_eq!(e.focused, None);

        e.app_activated();
        assert_eq!(e.active(), "2");
        e.observe_focus(10, Some(1));
        assert_eq!(e.active(), "1");
        assert_eq!(e.focused, Some(1));
    }
    #[test]
    fn close_fallback_stays_local_until_an_explicit_selection() {
        for scan_first in [false, true] {
            let mut e = engine();
            e.app(10, vec![window(1)], true, Some(1));
            e.command("workspace 2").unwrap();
            e.app(10, vec![window(1), window(2)], true, Some(2));
            if scan_first {
                let fallback = e.native_focus_target(Some(1), true);
                e.app(10, vec![window(1)], true, fallback);
            }
            let fallback = e.native_focus_target(Some(1), true);
            e.observe_focus(10, fallback);
            assert_eq!(e.active(), "2");
            e.app(10, vec![window(1)], true, fallback);
            assert_eq!(e.focused, None);
            let explicit = e.native_focus_target(Some(1), false);
            e.observe_focus(10, explicit);
            assert_eq!(e.active(), "1");
        }
        let mut e = engine();
        e.app(10, vec![window(1), window(2)], true, Some(2));
        let local = e.native_focus_target(Some(1), true);
        e.app(10, vec![window(1)], true, local);
        assert_eq!(e.focused, Some(1));
    }
    #[test]
    fn new_window_activation_does_not_reveal_the_existing_window_workspace() {
        let mut e = engine();
        e.app(10, vec![window(1)], true, Some(1));
        e.command("workspace 2").unwrap();

        // App activation can arrive before the new focused window is discovered.
        e.app_activated();
        assert_eq!(e.active(), "2");
        e.observe_focus(10, Some(2));
        assert_eq!(e.active(), "2");
        e.app(10, vec![window(1), window(2)], true, Some(2));
        assert_eq!(e.active(), "2");
        assert_eq!(e.windows[&1].workspace, "1");
        assert_eq!(e.windows[&2].workspace, "2");
        assert_eq!(e.focused, Some(2));

        // An exact focus observation still supports Dock selection of the old window.
        e.observe_focus(10, Some(1));
        assert_eq!(e.active(), "1");
        assert_eq!(e.focused, Some(1));
    }
    #[test]
    fn activation_waits_for_exact_focus_when_an_app_spans_workspaces() {
        let mut e = engine();
        e.app(10, vec![window(1), window(2)], true, Some(2));
        e.command("move-to-workspace 2").unwrap();
        e.command("workspace 3").unwrap();

        e.app_activated();
        assert_eq!(e.active(), "3");
        e.observe_focus(10, Some(2));
        assert_eq!(e.active(), "2");
        assert_eq!(e.focused, Some(2));
    }
    #[test]
    fn parked_floating_frames_do_not_replace_their_visible_position() {
        let mut e = engine();
        let mut w = window(1);
        w.floating = true;
        e.app(10, vec![w.clone()], true, Some(1));
        e.command("workspace 2").unwrap();
        let original = e.windows[&1].frame;
        w.frame.x = 1199.;
        w.frame.y = 799.;
        e.app(10, vec![w], true, Some(1));
        e.command("workspace 1").unwrap();
        assert_eq!(e.windows[&1].frame, original);
    }
    #[test]
    fn theme_colors_resolve_and_wm_defaults_off() {
        let parsed =
            crate::config::Config::parse("[wm.borders]\nactive_color='@accent'\n").unwrap();
        assert!(!parsed.wm.enabled);
        assert!(parsed.wm.borders.active_color.starts_with('#'));
        assert!(
            crate::config::Config::parse(
                "[wm]\nenabled=true\n[wm.mode.main.binding]\nalt-h='workspace missing'\n"
            )
            .is_err()
        );
        let mapping = super::super::config::KeyMapping::default();
        assert_eq!(
            super::super::config::chord("alt-shift-h", &mapping).unwrap(),
            (4, (1 << 19) | (1 << 17))
        );
    }
    #[test]
    fn placement_survives_relaunch_and_explicit_rule_wins() {
        let mut e = engine();
        e.app(10, vec![window(1)], true, Some(1));
        e.command("move-to-workspace 3").unwrap();
        assert_eq!(e.memory.apps["test.app"], "3");
        e.terminated(10);
        e.app(10, vec![window(2)], true, None);
        assert_eq!(e.windows[&2].workspace, "3");
        e.config.rules.push(super::super::config::Rule {
            app_id: "test.app".into(),
            workspace: Some("2".into()),
            ..Default::default()
        });
        e.terminated(10);
        e.app(10, vec![window(3)], true, None);
        assert_eq!(e.windows[&3].workspace, "2");
    }
    #[test]
    fn tiling_reserves_each_displays_actual_bar_extent() {
        let mut e = engine();
        let mut bar = crate::config::Bar {
            height: 40.,
            offset: 4.,
            padding_top: 6.,
            ..Default::default()
        };
        e.set_bar(&bar).unwrap();
        assert_eq!(e.area(&e.workspaces["1"]).y, 58.);
        bar.display_overrides
            .insert(1, json!({"position":"bottom", "height":60}));
        e.set_bar(&bar).unwrap();
        let area = e.area(&e.workspaces["1"]);
        assert_eq!(area.y, 33.);
        assert_eq!(area.y + area.height, 722.);
        bar.display_overrides.insert(1, json!({"hidden":true}));
        e.set_bar(&bar).unwrap();
        assert_eq!(e.area(&e.workspaces["1"]).y, 33.);
        e.displays[0].index = 2;
        bar.displays = "main".into();
        e.set_bar(&bar).unwrap();
        assert_eq!(e.area(&e.workspaces["1"]).y, 33.);
    }
    #[test]
    fn missing_display_data_cannot_move_windows() {
        let mut e = Engine::new(Config::default(), Memory::default());
        e.app(10, vec![window(1)], true, Some(1));
        assert_eq!(e.plan(false)["windows"], json!([]));
        assert!(e.command("workspace 2").is_err());
    }
    #[test]
    fn migrated_bindings_validate_and_blocked_keys_survive() {
        let config =
            crate::config::Config::parse(include_str!("../../tests/fixtures/wm-migration.toml"))
                .unwrap();
        assert!(!config.wm.enabled);
        assert_eq!(
            config
                .wm
                .mode
                .values()
                .map(|m| m.binding.len())
                .sum::<usize>(),
            67
        );
        assert!(
            config.wm.mode["main"].binding["cmd-h"]
                .commands()
                .is_empty()
        );
        assert_eq!(
            config.wm.mode["main"].binding["ctrl-shift-0"].commands(),
            vec!["move-to-workspace 10", "workspace 10"]
        );
        assert!(
            crate::config::Config::parse("[wm.gaps]\nmonitors=[{monitor='name:[',top=10}]")
                .is_err()
        );
        assert!(crate::config::Config::parse("[wm.gaps]\ntop=-1").is_err());
    }
    #[test]
    fn accordion_toggles_navigation_and_smart_resize() {
        let mut e = engine();
        e.app(10, vec![window(1), window(2), window(3)], true, Some(2));
        e.command("layout v_accordion").unwrap();
        let frames = e.frames();
        assert!(frames[&2].y > frames[&1].y && frames[&2].y < frames[&1].y + frames[&1].height);
        e.command("focus down").unwrap();
        assert_eq!(e.focused, Some(3));
        e.command("focus up").unwrap();
        assert_eq!(e.focused, Some(2));
        e.command("layout tiles vertical horizontal").unwrap();
        assert_eq!(
            e.workspaces["1"].tree.parent_layout(2),
            (Axis::Vertical, false)
        );
        let before = e.frames()[&2].height;
        e.command("resize smart +50").unwrap();
        assert!(e.frames()[&2].height > before);
        e.command("layout tiles vertical horizontal").unwrap();
        assert_eq!(
            e.workspaces["1"].tree.parent_layout(2),
            (Axis::Horizontal, false)
        );
        e.command("layout floating tiling").unwrap();
        assert!(e.windows[&2].floating);
        e.command("layout floating tiling").unwrap();
        assert!(!e.windows[&2].floating);
        e.command("layout h_accordion").unwrap();
        e.command("join right").unwrap();
        e.command("detach right").unwrap();
        assert_eq!(e.workspaces["1"].tree.ids().len(), 3);
    }
    #[test]
    fn accordion_keeps_fixed_strips_and_navigates_every_window() {
        let mut e = engine();
        e.app(10, (1..=8).map(window).collect(), true, Some(1));
        for (layout, forward, backward) in [
            ("v_accordion", "down", "up"),
            ("h_accordion", "right", "left"),
        ] {
            e.command(&format!("layout {layout}")).unwrap();
            let area = e.area(&e.workspaces["1"]);
            for id in 1..=8 {
                assert_eq!(e.focused, Some(id));
                let frames = e.frames();
                for r in frames.values() {
                    assert!(r.x >= area.x && r.y >= area.y);
                    assert!(r.x + r.width <= area.x + area.width + 0.01);
                    assert!(r.y + r.height <= area.y + area.height + 0.01);
                    assert!(r.width >= area.width - 60. && r.height >= area.height - 60.);
                }
                let current = frames[&id];
                let inset = if id == 1 { 0. } else { 30. };
                if layout == "v_accordion" {
                    assert_eq!(current.y, area.y + inset);
                } else {
                    assert_eq!(current.x, area.x + inset);
                }
                e.command(&format!("focus {forward}")).unwrap();
            }
            assert_eq!(e.focused, Some(8));
            for id in (1..8).rev() {
                e.command(&format!("focus {backward}")).unwrap();
                assert_eq!(e.focused, Some(id));
            }
        }
        // A nested tiled group remains reachable within an accordion.
        e.command("layout tiles").unwrap();
        e.command("join right").unwrap();
        e.command("layout v_accordion").unwrap();
        e.command("focus up").unwrap();
        assert_eq!(e.focused, Some(2));
        e.command("focus down").unwrap();
        assert_eq!(e.focused, Some(1));
    }
    #[test]
    fn monitor_names_gaps_relative_commands_and_move_follow() {
        let mut e = engine();
        let main = e.displays[0].clone();
        let mut external = main.clone();
        external.id = "external".into();
        external.index = 2;
        external.name = "Studio Display".into();
        external.built_in = false;
        external.frame.x = 1200.;
        external.visible.x = 1200.;
        e.config
            .workspace_monitors
            .insert("1".into(), "main".into());
        e.config
            .workspace_monitors
            .insert("2".into(), "name:studio display$".into());
        e.config
            .gaps
            .monitors
            .push(super::super::config::MonitorGap {
                monitor: "name:^built-in".into(),
                top: 26.,
            });
        e.screens(vec![main, external]);
        assert_eq!(e.workspaces["1"].monitor, "screen-a");
        assert_eq!(e.workspaces["2"].monitor, "external");
        assert_eq!(e.area(&e.workspaces["1"]).y, 51.);
        e.app(10, vec![window(1), window(2)], true, Some(1));
        e.command("move-to-monitor next").unwrap();
        assert_eq!(e.windows[&1].workspace, "2");
        assert_eq!(e.focused, Some(2));
        e.command("focus-monitor next").unwrap();
        assert_eq!(e.focused, Some(1));
        assert!(e.command("focus-monitor next").is_err());
        e.command("focus-monitor prev").unwrap();
        assert_eq!(e.focused, Some(2));
        e.command("move-to-workspace 2").unwrap();
        e.command("workspace 2").unwrap();
        assert_eq!(e.focused, Some(2));
        assert_eq!(e.workspaces["1"].focused, None);
        assert_eq!(e.workspaces["2"].focused, Some(2));
    }
    #[test]
    fn documents_remember_independent_workspaces() {
        let mut e = engine();
        e.app(10, vec![window(1), window(2)], true, Some(1));
        e.command("move-to-workspace 2").unwrap();
        e.focused = Some(2);
        e.command("move-to-workspace 3").unwrap();
        e.remove(1);
        e.remove(2);
        e.app(10, vec![window(1), window(2)], true, None);
        assert_eq!(e.windows[&1].workspace, "2");
        assert_eq!(e.windows[&2].workspace, "3");
    }
    #[test]
    fn incomplete_scan_cannot_destroy_layout_and_minimized_windows_are_untouched() {
        let mut e = engine();
        e.app(10, vec![window(1), window(2)], true, None);
        e.app(10, vec![], false, None);
        assert_eq!(e.windows.len(), 2);
        let mut w = window(1);
        w.minimized = true;
        e.app(10, vec![w, window(2)], true, None);
        assert_eq!(e.plan(false)["windows"].as_array().unwrap().len(), 1);
    }
    #[test]
    fn monitor_reconnection_restores_assignment() {
        let mut e = engine();
        let b = Display {
            id: "screen-b".into(),
            index: 2,
            name: "Studio Display".into(),
            built_in: false,
            frame: Rect {
                x: 1200.,
                y: 0.,
                width: 1200.,
                height: 800.,
            },
            visible: Rect {
                x: 1200.,
                y: 25.,
                width: 1200.,
                height: 775.,
            },
        };
        e.config
            .workspace_monitors
            .insert("3".into(), "screen-b".into());
        let a = e.displays[0].clone();
        e.screens(vec![a.clone(), b.clone()]);
        assert_eq!(e.workspaces["3"].monitor, "screen-b");
        e.screens(vec![a.clone()]);
        assert_eq!(e.workspaces["3"].monitor, "screen-a");
        e.screens(vec![a, b]);
        assert_eq!(e.workspaces["3"].monitor, "screen-b");
    }
    #[test]
    fn disabled_is_default_and_bad_bindings_are_rejected() {
        let mut config = Config::default();
        assert!(!config.enabled);
        config.validate().unwrap();
        config.mode.get_mut("main").unwrap().binding.insert(
            "alt-h".into(),
            super::super::config::Binding::One("focus sideways".into()),
        );
        assert!(config.validate().is_err());
    }
}
