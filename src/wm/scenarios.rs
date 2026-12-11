//! Regression and deterministic state-machine coverage for the window manager.
use super::{
    model::{
        Engine,
        tests::{engine, window},
    },
    tree::{Axis, Rect, Tree},
};
use std::collections::BTreeSet;

fn focus(e: &mut Engine, id: u64) {
    let w = e.windows[&id].clone();
    e.app(w.pid, vec![w], false, Some(id));
}
fn check(e: &Engine) {
    e.memory.validate().unwrap();
    let mut tiled = BTreeSet::new();
    for ws in e.workspaces.values() {
        for id in ws.tree.ids() {
            assert!(tiled.insert(id), "duplicate window {id}");
            assert_eq!(e.windows[&id].workspace, ws.name);
            assert!(!e.windows[&id].floating);
        }
        if let Some(id) = ws.focused {
            assert_eq!(e.windows[&id].workspace, ws.name);
            assert!(!e.windows[&id].minimized, "minimized workspace focus {id}");
        }
    }
    for w in e.windows.values() {
        assert_eq!(tiled.contains(&w.id), !w.floating);
    }
    let mut visible = BTreeSet::new();
    for (monitor, ws) in &e.visible {
        assert!(visible.insert(ws), "workspace visible twice");
        assert_eq!(&e.workspaces[ws].monitor, monitor);
    }
    if let Some(id) = e.focused {
        assert!(!e.windows[&id].minimized, "minimized global focus {id}");
        assert!(visible.contains(&e.windows[&id].workspace));
    }
    for r in e.frames().values() {
        assert!([r.x, r.y, r.width, r.height].iter().all(|v| v.is_finite()));
        assert!(r.width > 0. && r.height > 0.);
    }
}

#[test]
fn singleton_retains_vertical_layout_when_a_window_reopens() {
    let mut e = engine();
    e.app(10, vec![window(1), window(2)], true, Some(1));
    e.command("layout v_tiles").unwrap();
    e.remove(2);
    e.app(10, vec![window(3)], false, None);
    assert_eq!(
        e.workspaces["1"].tree.parent_layout(1),
        (Axis::Vertical, false)
    );
    let f = e.frames();
    assert_eq!(f[&1].x, f[&3].x);
    assert!(f[&3].y > f[&1].y);
}
#[test]
fn detach_from_root_group_creates_a_sibling_group() {
    let mut e = engine();
    e.app(10, (1..=3).map(window).collect(), true, Some(2));
    e.command("layout v_tiles").unwrap();
    e.command("detach right").unwrap();
    let t = &e.workspaces["1"].tree;
    if let Tree::Split { axis, children, .. } = t {
        assert_eq!(*axis, Axis::Horizontal);
        assert_eq!(children.len(), 2);
        assert_eq!(children[0].ids(), vec![1, 3]);
        assert_eq!(children[1].ids(), vec![2]);
    } else {
        panic!("expected split");
    }
    check(&e);
}
#[test]
fn closing_and_minimizing_focused_windows_choose_a_live_neighbor() {
    let mut e = engine();
    e.app(10, (1..=3).map(window).collect(), true, Some(2));
    e.remove(2);
    assert!(e.focused.is_some());
    check(&e);
    let id = e.focused.unwrap();
    let mut w = e.windows[&id].clone();
    w.minimized = true;
    e.app(10, vec![w], false, None);
    assert_ne!(e.focused, Some(id));
    check(&e);
    e.command("workspace 2").unwrap();
    e.command("workspace 1").unwrap();
    check(&e);
}
#[test]
fn floating_zoom_restores_original_frame() {
    let mut e = engine();
    let mut w = window(1);
    w.floating = true;
    let original = w.frame;
    e.app(10, vec![w], true, Some(1));
    e.command("fullscreen").unwrap();
    let zoom: Rect = serde_json::from_value(e.plan(false)["windows"][0]["frame"].clone()).unwrap();
    assert!(zoom.width > original.width && zoom.height > original.height);
    e.command("fullscreen").unwrap();
    let restored: Rect =
        serde_json::from_value(e.plan(false)["windows"][0]["frame"].clone()).unwrap();
    assert_eq!(restored, original);
}
#[test]
fn nested_resize_changes_the_requested_number_of_points() {
    let mut e = engine();
    e.app(10, (1..=3).map(window).collect(), true, Some(2));
    e.command("join right").unwrap();
    e.command("layout h_tiles").unwrap();
    let before = e.frames()[&2].width;
    e.command("resize width +50").unwrap();
    let difference = e.frames()[&2].width - before;
    assert!((difference - 50.).abs() < 0.01, "resized by {difference}");
}
#[test]
fn deterministic_mixed_window_scenarios() {
    let commands = [
        "layout h_tiles",
        "layout v_tiles",
        "layout h_accordion",
        "layout v_accordion",
        "layout floating tiling",
        "join left",
        "join right",
        "join up",
        "join down",
        "detach left",
        "detach right",
        "detach up",
        "detach down",
        "move left",
        "move right",
        "focus left",
        "focus right",
        "focus up",
        "focus down",
        "resize width +1000",
        "resize height -1000",
        "resize smart +50",
        "balance",
        "flatten",
        "fullscreen",
        "workspace 1",
        "workspace 2",
        "workspace 3",
        "move-to-workspace 1",
        "move-to-workspace 2",
    ];
    for seed in 1..=40_u64 {
        let mut random = seed;
        let mut e = engine();
        e.app(10, (1..=12).map(window).collect(), true, Some(1));
        for step in 0..1000 {
            random = random
                .wrapping_mul(6364136223846793005)
                .wrapping_add(1442695040888963407);
            let choice = (random >> 32) as usize;
            if choice.is_multiple_of(13) {
                let id = (choice % 12 + 1) as u64;
                if let Some(mut w) = e.windows.get(&id).cloned() {
                    w.minimized = !w.minimized;
                    e.app(10, vec![w], false, None);
                } else {
                    e.app(10, vec![window(id)], false, None);
                }
            } else if choice.is_multiple_of(17) {
                e.remove((choice % 12 + 1) as u64);
            } else if choice.is_multiple_of(19) {
                if let Some(id) = e
                    .windows
                    .values()
                    .find(|w| !w.minimized && !w.fullscreen)
                    .map(|w| w.id)
                {
                    focus(&mut e, id);
                }
            } else {
                let _ = e.command(commands[choice % commands.len()]);
            }
            let result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| check(&e)));
            assert!(
                result.is_ok(),
                "seed {seed} step {step}, state {}",
                e.snapshot()
            );
        }
    }
}

#[test]
fn move_workspace_to_empty_monitor_does_not_duplicate_visibility() {
    let mut e = engine();
    e.config.workspaces = vec!["1".into()];
    e.workspaces.retain(|name, _| name == "1");
    let a = e.displays[0].clone();
    let mut b = a.clone();
    b.id = "screen-b".into();
    b.index = 2;
    b.frame.x = 1200.;
    b.visible.x = 1200.;
    e.screens(vec![a, b]);
    e.app(10, vec![window(1)], true, Some(1));
    e.command("move-workspace-to-monitor 2").unwrap();
    check(&e);
    assert_eq!(e.visible.len(), 1);
    assert_eq!(e.visible["screen-b"], "1");
}
#[test]
fn mixed_monitor_transitions_keep_visible_workspaces_consistent() {
    let mut e = engine();
    let a = e.displays[0].clone();
    let mut b = a.clone();
    b.id = "screen-b".into();
    b.index = 2;
    b.frame.x = -1200.;
    b.visible.x = -1200.;
    e.app(10, (1..=6).map(window).collect(), true, Some(1));
    for n in 0..60 {
        e.screens(vec![a.clone(), b.clone()]);
        check(&e);
        e.command("move-workspace-to-monitor 2").unwrap();
        check(&e);
        e.command("workspace 3").unwrap();
        check(&e);
        e.screens(vec![a.clone()]);
        check(&e);
        e.command(if n % 2 == 0 {
            "workspace 1"
        } else {
            "workspace 2"
        })
        .unwrap();
        check(&e);
    }
}
#[test]
fn rejected_commands_do_not_change_state() {
    let mut e = engine();
    e.app(10, vec![window(1), window(2)], true, Some(1));
    for command in [
        "workspace unknown",
        "move-to-workspace unknown",
        "focus diagonal",
        "layout invalid",
        "mode unknown",
        "resize width NaN",
        "resize height inf",
        "resize width 1001",
        "focus-monitor 999",
        "move-to-monitor 999",
        "close extra",
    ] {
        let before = e.snapshot();
        assert!(e.command(command).is_err(), "{command}");
        assert_eq!(e.snapshot(), before, "{command}");
    }
}
#[test]
fn layout_transitions_preserve_every_window_and_tile_bounds() {
    for count in [1, 2, 3, 8] {
        let mut e = engine();
        e.app(10, (1..=count).map(window).collect(), true, Some(1));
        for source in [
            "h_tiles",
            "v_tiles",
            "h_accordion",
            "v_accordion",
            "floating",
        ] {
            for destination in [
                "h_tiles",
                "v_tiles",
                "h_accordion",
                "v_accordion",
                "floating",
            ] {
                e.command(&format!("layout {source}")).unwrap();
                e.command(&format!("layout {destination}")).unwrap();
                check(&e);
                assert_eq!(e.windows[&1].floating, destination == "floating");
                if destination != "floating" {
                    assert_eq!(
                        e.workspaces["1"].tree.parent_layout(1),
                        (
                            if destination.starts_with('h') {
                                Axis::Horizontal
                            } else {
                                Axis::Vertical
                            },
                            destination.ends_with("accordion")
                        )
                    );
                }
            }
        }
    }
}
#[test]
fn floating_focus_can_reach_a_tiled_neighbor() {
    let mut e = engine();
    let mut floating = window(2);
    floating.floating = true;
    floating.frame.x = 950.;
    floating.frame.width = 200.;
    e.app(10, vec![window(1), floating], true, Some(2));
    e.command("focus left").unwrap();
    assert_eq!(e.focused, Some(1));
    e.command("focus right").unwrap();
    assert_eq!(e.focused, Some(2));
}
#[test]
fn native_fullscreen_is_never_repositioned_or_grouped() {
    let mut e = engine();
    let mut w = window(1);
    w.fullscreen = true;
    e.app(10, vec![w, window(2)], true, Some(1));
    assert!(
        e.plan(false)["windows"]
            .as_array()
            .unwrap()
            .iter()
            .all(|w| w["id"] != 1)
    );
    let tree = e.workspaces["1"].tree.clone();
    assert!(e.command("join right").is_err());
    assert_eq!(tree, e.workspaces["1"].tree);
}
#[test]
fn zoomed_floating_observation_preserves_restore_bounds() {
    let mut e = engine();
    let mut w = window(1);
    w.floating = true;
    let original = w.frame;
    e.app(10, vec![w.clone()], true, Some(1));
    e.command("fullscreen").unwrap();
    w.frame = serde_json::from_value(e.plan(false)["windows"][0]["frame"].clone()).unwrap();
    e.app(10, vec![w], true, Some(1));
    e.command("fullscreen").unwrap();
    assert_eq!(e.windows[&1].frame, original);
}

#[test]
fn automatic_floating_defaults_respect_rules_and_manual_changes() {
    use super::config::Rule;
    for explicit in [None, Some(false), Some(true)] {
        let mut e = engine();
        e.config.rules.push(Rule {
            app_id: "com.apple.systempreferences".into(),
            workspace: Some("2".into()),
            floating: explicit,
            ..Rule::default()
        });
        let mut settings = window(1);
        settings.app_id = "com.apple.systempreferences".into();
        settings.floating = true; // Native capability classifier's default.
        e.app(10, vec![settings.clone()], true, Some(1));
        assert_eq!(e.windows[&1].workspace, "2");
        assert_eq!(e.windows[&1].floating, explicit.unwrap_or(true));
        e.command("layout tiling").unwrap();
        e.app(10, vec![settings.clone()], true, Some(1));
        assert!(!e.windows[&1].floating); // Subsequent scans do not undo a manual choice.
        e.command("layout floating").unwrap();
        settings.floating = false;
        e.app(10, vec![settings], true, Some(1));
        assert!(e.windows[&1].floating);
    }
}

#[test]
fn floating_preferences_round_trip_validate_and_override_native_defaults() {
    use super::config::{Config, Rule};
    let config: Config = toml::from_str(
        r#"
        [floating]
        automatic = true
        apps = ["example.Editor"]
        tiled_apps = ["com.apple.systempreferences"]
    "#,
    )
    .unwrap();
    config.validate().unwrap();
    assert_eq!(
        config,
        toml::from_str(&toml::to_string(&config).unwrap()).unwrap()
    );
    for automatic in [false, true] {
        for native in [false, true] {
            for (app, exception) in [
                ("example.Editor", Some(true)),
                ("com.apple.systempreferences", Some(false)),
                ("example.Other", None),
            ] {
                for rule in [None, Some(false), Some(true)] {
                    let mut e = engine();
                    e.config.floating = config.floating.clone();
                    e.config.floating.automatic = automatic;
                    e.config.rules.push(Rule {
                        app_id: app.into(),
                        floating: rule,
                        workspace: Some("2".into()),
                        ..Rule::default()
                    });
                    let mut w = window(1);
                    w.app_id = app.into();
                    w.floating = native;
                    e.app(10, vec![w.clone()], true, Some(1));
                    let expected = rule.or(exception).unwrap_or(automatic && native);
                    assert_eq!(e.windows[&1].floating, expected);
                    assert_eq!(e.windows[&1].workspace, "2");
                    e.command(if expected {
                        "layout tiling"
                    } else {
                        "layout floating"
                    })
                    .unwrap();
                    e.app(10, vec![w], true, Some(1));
                    assert_eq!(e.windows[&1].floating, !expected);
                }
            }
        }
    }
    for invalid in [
        vec![""],
        vec!["bad app"],
        vec!["bad\0id"],
        vec!["duplicate", "duplicate"],
    ] {
        let mut c = Config::default();
        c.floating.apps = invalid.into_iter().map(String::from).collect();
        assert!(c.validate().is_err());
    }
    let mut conflict = config.clone();
    conflict
        .floating
        .apps
        .push("com.apple.systempreferences".into());
    assert!(conflict.validate().is_err());
    let mut oversized = config;
    oversized.floating.apps = (0..257).map(|i| format!("example.{i}")).collect();
    assert!(oversized.validate().is_err());
    assert!(toml::from_str::<Config>("[floating]\nautomtic = true").is_err());
}

#[test]
fn focus_events_update_managed_windows_without_a_geometry_scan() {
    let mut e = engine();
    e.app(10, vec![window(1), window(2)], true, Some(1));
    let windows = e.windows.clone();
    e.command("focus right").unwrap();
    assert_eq!(e.focused, Some(2));
    e.observe_focus(10, Some(1)); // Click back before a keyboard focus change was observed.
    assert_eq!(e.focused, Some(1));
    e.observe_focus(10, Some(2));
    assert_eq!(e.focused, Some(2));
    assert_eq!(e.workspaces["1"].focused, Some(2));
    assert_eq!(
        serde_json::to_value(&e.windows).unwrap(),
        serde_json::to_value(windows).unwrap()
    );
    e.observe_focus(11, Some(1)); // Wrong process / reused window ID.
    e.observe_focus(10, Some(999));
    e.observe_focus(10, None);
    assert_eq!(e.focused, Some(2));
    e.command("move-to-workspace 2").unwrap();
    e.command("workspace 1").unwrap();
    e.observe_focus(10, Some(1));
    e.observe_focus(10, Some(2));
    assert_eq!(e.visible[&e.monitor], "2");
    assert_eq!(e.focused, Some(2));
    e.windows.get_mut(&1).unwrap().minimized = true;
    e.observe_focus(10, Some(1));
    assert_eq!(e.focused, Some(2));
}

#[test]
fn invisible_windows_release_tiles_without_losing_saved_groups() {
    let mut e = engine();
    e.app(10, vec![window(1), window(2), window(3)], true, Some(2));
    e.command("join right").unwrap();
    let original = e.workspaces["1"].tree.clone();
    let frames = e.frames();
    let memory = e.memory.clone();
    e.availability(99, &[(2, true)]);
    assert!(!e.windows[&2].unavailable);
    e.availability(10, &[(2, true), (9999, true)]);
    assert!(!e.frames().contains_key(&2));
    assert_ne!(e.focused, Some(2));
    assert!(
        !e.plan(false)["windows"]
            .as_array()
            .unwrap()
            .iter()
            .any(|w| w["id"] == 2)
    );
    e.app(10, vec![window(2)], false, Some(2));
    assert!(e.windows[&2].unavailable); // A stale AX snapshot cannot put a ghost back in the layout.
    assert_eq!(e.workspaces["1"].tree, original);
    assert_eq!(e.memory.layouts, memory.layouts);
    e.availability(10, &[(2, false)]);
    e.observe_focus(10, Some(2));
    assert_eq!(e.frames(), frames);
    assert_eq!(e.workspaces["1"].tree, original);
    e.command("fullscreen").unwrap();
    e.availability(10, &[(2, true)]);
    assert!(!e.frames().contains_key(&2));
}
#[test]
fn minimize_targets_a_specific_window_without_switching_workspace_or_assuming_success() {
    let mut e = engine();
    e.app(10, vec![window(1), window(2)], true, Some(1));
    e.command("move-to-workspace 2").unwrap();
    let before = e.snapshot();
    let result = e.command("minimize-window 1").unwrap();
    assert_eq!(result["minimize"], serde_json::json!({"id":1,"pid":10}));
    assert_eq!(e.snapshot(), before);
    for command in [
        "minimize-window 0",
        "minimize-window -1",
        "minimize-window 4294967296",
        "minimize-window 999",
        "minimize-window 1 extra",
    ] {
        assert!(e.command(command).is_err());
    }
    let mut w = e.windows[&1].clone();
    w.minimized = true;
    e.app(10, vec![w], false, None);
    assert!(!e.frames().contains_key(&1));
}
