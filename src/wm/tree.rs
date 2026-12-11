use serde::{Deserialize, Serialize};
#[derive(Clone, Copy, Debug, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "snake_case")]
pub enum Axis {
    Horizontal,
    Vertical,
}
#[derive(Clone, Copy, Debug, Default, Serialize, Deserialize, PartialEq)]
pub struct Rect {
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
}
#[derive(Clone, Debug, Serialize, Deserialize, PartialEq)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum Tree {
    Window {
        id: u64,
    },
    Split {
        axis: Axis,
        #[serde(default)]
        accordion: bool,
        children: Vec<Tree>,
        weights: Vec<f64>,
    },
}
impl Default for Tree {
    fn default() -> Self {
        Self::Split {
            axis: Axis::Horizontal,
            accordion: false,
            children: vec![],
            weights: vec![],
        }
    }
}
impl Tree {
    pub fn project(&self, mapping: &std::collections::BTreeMap<u64, u64>) -> Option<Self> {
        match self {
            Self::Window { id } => mapping.get(id).map(|id| Self::Window { id: *id }),
            Self::Split {
                axis,
                accordion,
                children,
                weights,
            } => {
                let (children, weights): (Vec<_>, Vec<_>) = children
                    .iter()
                    .zip(weights)
                    .filter_map(|(child, weight)| {
                        child.project(mapping).map(|child| (child, *weight))
                    })
                    .unzip();
                Some(Self::Split {
                    axis: *axis,
                    accordion: *accordion,
                    children,
                    weights,
                })
                .filter(|tree| !tree.ids().is_empty())
            }
        }
    }
    pub fn ids(&self) -> Vec<u64> {
        match self {
            Self::Window { id } => vec![*id],
            Self::Split { children, .. } => children.iter().flat_map(Self::ids).collect(),
        }
    }
    pub fn contains(&self, id: u64) -> bool {
        match self {
            Self::Window { id: i } => *i == id,
            Self::Split { children, .. } => children.iter().any(|c| c.contains(id)),
        }
    }
    pub fn append(&mut self, id: u64) {
        match self {
            Self::Split {
                children, weights, ..
            } => {
                children.push(Self::Window { id });
                weights.push(1.);
            }
            Self::Window { .. } => {
                *self = Self::Split {
                    axis: Axis::Horizontal,
                    accordion: false,
                    children: vec![self.clone(), Self::Window { id }],
                    weights: vec![1., 1.],
                };
            }
        }
    }
    pub fn remove(&mut self, id: u64) -> bool {
        self.remove_inner(id, true)
    }
    fn remove_inner(&mut self, id: u64, root: bool) -> bool {
        if matches!(self,Self::Window{id:i} if *i==id) {
            *self = Self::default();
            return true;
        }
        if let Self::Split {
            children, weights, ..
        } = self
        {
            let Some(i) = children.iter().position(|c| c.contains(id)) else {
                return false;
            };
            children[i].remove_inner(id, false);
            if children[i].ids().is_empty() {
                children.remove(i);
                weights.remove(i);
            }
            if !root && children.len() == 1 {
                *self = children.remove(0);
            }
            return true;
        }
        false
    }
    pub fn frames(
        &self,
        rect: Rect,
        gap: f64,
        padding: Option<f64>,
        focused: Option<u64>,
        out: &mut std::collections::BTreeMap<u64, Rect>,
    ) {
        match self {
            Self::Window { id } => {
                out.insert(*id, rect);
            }
            Self::Split {
                axis,
                children,
                weights,
                accordion,
            } => {
                if children.is_empty() {
                    return;
                }
                let horizontal = *axis == Axis::Horizontal;
                let length = if horizontal { rect.width } else { rect.height };
                if *accordion && let Some(padding) = padding {
                    let step = padding.min(((length - 1.) / 2.).max(0.));
                    let selected = children
                        .iter()
                        .position(|c| focused.is_some_and(|id| c.contains(id)))
                        .unwrap_or(0);
                    for (index, child) in children.iter().enumerate() {
                        // Keep a fixed strip at each edge, regardless of the stack's length.
                        let (before, after) = if children.len() == 1 {
                            (0., 0.)
                        } else if index == 0 {
                            (0., step)
                        } else if index == children.len() - 1 {
                            (step, 0.)
                        } else if index + 1 == selected {
                            (0., step * 2.)
                        } else if index == selected + 1 {
                            (step * 2., 0.)
                        } else {
                            (step, step)
                        };
                        let size = (length - before - after).max(1.);
                        let r = if horizontal {
                            Rect {
                                x: rect.x + before,
                                width: size,
                                ..rect
                            }
                        } else {
                            Rect {
                                y: rect.y + before,
                                height: size,
                                ..rect
                            }
                        };
                        child.frames(r, gap, Some(padding), focused, out);
                    }
                    return;
                }
                let gap = gap.min(length / (children.len() * 2) as f64);
                let available = (length - gap * (children.len() - 1) as f64).max(1.);
                let total: f64 = weights.iter().sum();
                let mut offset = 0.;
                for (child, weight) in children.iter().zip(weights) {
                    let size = available * weight / total;
                    let r = if horizontal {
                        Rect {
                            x: rect.x + offset,
                            width: size,
                            ..rect
                        }
                    } else {
                        Rect {
                            y: rect.y + offset,
                            height: size,
                            ..rect
                        }
                    };
                    child.frames(r, gap, padding, focused, out);
                    offset += size + gap;
                }
            }
        }
    }
    pub fn path(&self, id: u64) -> Option<Vec<usize>> {
        match self {
            Self::Window { id: i } => {
                if *i == id {
                    Some(vec![])
                } else {
                    None
                }
            }
            Self::Split { children, .. } => children.iter().enumerate().find_map(|(i, c)| {
                c.path(id).map(|mut p| {
                    p.insert(0, i);
                    p
                })
            }),
        }
    }
    fn at_mut(&mut self, path: &[usize]) -> &mut Self {
        if path.is_empty() {
            return self;
        }
        match self {
            Self::Split { children, .. } => children[path[0]].at_mut(&path[1..]),
            _ => unreachable!(),
        }
    }
    pub fn join(&mut self, id: u64, target: u64, axis: Axis) -> bool {
        if id == target || !self.contains(id) || !self.contains(target) {
            return false;
        }
        self.remove(id);
        let path = self.path(target).unwrap();
        let node = self.at_mut(&path);
        *node = Self::Split {
            axis,
            accordion: false,
            children: vec![node.clone(), Self::Window { id }],
            weights: vec![1., 1.],
        };
        true
    }
    pub fn detach(&mut self, id: u64, axis: Axis, after: bool) -> bool {
        let Some(path) = self.path(id) else {
            return false;
        };
        if path.is_empty() || self.ids().len() < 2 {
            return false;
        }
        if path.len() == 1 {
            self.remove(id);
            if let Self::Split {
                axis: root_axis,
                children,
                weights,
                ..
            } = self
                && *root_axis == axis
            {
                let index = if after { children.len() } else { 0 };
                children.insert(index, Self::Window { id });
                weights.insert(index, 1.);
            } else {
                let remaining = self.clone();
                *self = Self::Split {
                    axis,
                    accordion: false,
                    children: if after {
                        vec![remaining, Self::Window { id }]
                    } else {
                        vec![Self::Window { id }, remaining]
                    },
                    weights: vec![1., 1.],
                };
            }
            return true;
        }
        let parent_index = path[path.len() - 2];
        let grand = self.at_mut(&path[..path.len() - 2]);
        if let Self::Split {
            axis: grand_axis,
            children,
            weights,
            ..
        } = grand
        {
            if *grand_axis == axis {
                children[parent_index].remove_inner(id, false);
                let index = parent_index + usize::from(after);
                children.insert(index, Self::Window { id });
                weights.insert(index, 1.);
            } else {
                let group = &mut children[parent_index];
                group.remove_inner(id, false);
                let nodes = if after {
                    vec![group.clone(), Self::Window { id }]
                } else {
                    vec![Self::Window { id }, group.clone()]
                };
                *group = Self::Split {
                    axis,
                    accordion: false,
                    children: nodes,
                    weights: vec![1., 1.],
                };
            }
        }
        true
    }
    pub fn swap(&mut self, a: u64, b: u64) {
        match self {
            Self::Window { id } => {
                if *id == a {
                    *id = b;
                } else if *id == b {
                    *id = a;
                }
            }
            Self::Split { children, .. } => {
                for c in children {
                    c.swap(a, b);
                }
            }
        }
    }
    pub fn parent_layout(&self, id: u64) -> (Axis, bool) {
        match self {
            Self::Split {
                axis,
                accordion,
                children,
                ..
            } => children
                .iter()
                .find(|c| c.contains(id))
                .map(|c| {
                    if matches!(c, Self::Window { .. }) {
                        (*axis, *accordion)
                    } else {
                        c.parent_layout(id)
                    }
                })
                .unwrap_or((*axis, *accordion)),
            _ => (Axis::Horizontal, false),
        }
    }
    pub fn layout(&mut self, id: u64, axis: Option<Axis>, accordion: Option<bool>) {
        if matches!(self, Self::Window { .. }) {
            *self = Self::Split {
                axis: Axis::Horizontal,
                accordion: false,
                children: vec![self.clone()],
                weights: vec![1.],
            };
        }
        let path = self.path(id).unwrap_or_default();
        let parent = self.at_mut(&path[..path.len().saturating_sub(1)]);
        if let Self::Split {
            axis: a,
            accordion: style,
            ..
        } = parent
        {
            if let Some(axis) = axis {
                *a = axis;
            }
            if let Some(accordion) = accordion {
                *style = accordion;
            }
        }
    }
    pub fn balance(&mut self) {
        if let Self::Split {
            children, weights, ..
        } = self
        {
            weights.fill(1.);
            for c in children {
                c.balance();
            }
        }
    }
    pub fn resize(&mut self, id: u64, axis: Axis, delta: f64, extent: f64, gap: f64) -> bool {
        let Some(path) = self.path(id) else {
            return false;
        };
        let mut extents = Vec::new();
        let mut node = &*self;
        let mut available = extent;
        for index in &path {
            if let Self::Split {
                axis: node_axis,
                weights,
                children,
                ..
            } = node
            {
                if *node_axis == axis {
                    available -= gap.min(available / (children.len() * 2) as f64)
                        * children.len().saturating_sub(1) as f64;
                }
                extents.push(available);
                if *node_axis == axis {
                    available *= weights[*index] / weights.iter().sum::<f64>();
                }
                node = &children[*index];
            }
        }
        for depth in (0..path.len()).rev() {
            if let Self::Split {
                axis: a, weights, ..
            } = self.at_mut(&path[..depth])
            {
                if *a != axis || weights.len() < 2 {
                    continue;
                }
                let i = path[depth];
                let j = if i + 1 < weights.len() { i + 1 } else { i - 1 };
                let total: f64 = weights.iter().sum();
                let d = (delta / extents[depth].max(1.) * total)
                    .clamp(-weights[i] + 0.05, weights[j] - 0.05);
                weights[i] += d;
                weights[j] -= d;
                return true;
            }
        }
        false
    }
}
pub fn direction(value: &str) -> (Axis, bool) {
    match value {
        "left" => (Axis::Horizontal, false),
        "right" => (Axis::Horizontal, true),
        "up" => (Axis::Vertical, false),
        _ => (Axis::Vertical, true),
    }
}
pub fn neighbor(id: u64, dir: &str, frames: &std::collections::BTreeMap<u64, Rect>) -> Option<u64> {
    let origin = frames.get(&id)?;
    let (axis, after) = direction(dir);
    let x = origin.x + origin.width / 2.;
    let y = origin.y + origin.height / 2.;
    frames
        .iter()
        .filter(|(other, _)| **other != id)
        .filter_map(|(other, r)| {
            let dx = r.x + r.width / 2. - x;
            let dy = r.y + r.height / 2. - y;
            let (along, across) = if axis == Axis::Horizontal {
                (dx, dy)
            } else {
                (dy, dx)
            };
            if (after && along > 1.) || (!after && along < -1.) {
                Some((*other, along.abs() + across.abs() * 2.))
            } else {
                None
            }
        })
        .min_by(|a, b| a.1.total_cmp(&b.1))
        .map(|(i, _)| i)
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn group_and_extract_preserve_order() {
        let mut t = Tree::default();
        for i in 1..=3 {
            t.append(i);
        }
        assert!(t.join(2, 3, Axis::Vertical));
        assert_eq!(t.ids(), vec![1, 3, 2]);
        assert!(t.detach(2, Axis::Horizontal, true));
        assert_eq!(t.ids(), vec![1, 3, 2]);
        if let Tree::Split { children, .. } = t {
            assert!(children.iter().all(|c| matches!(c, Tree::Window { .. })));
        } else {
            panic!()
        }
    }
    #[test]
    fn removal_collapses_and_resize_preserves_bounds() {
        let mut t = Tree::default();
        for i in 1..=3 {
            t.append(i);
        }
        t.join(2, 3, Axis::Vertical);
        t.remove(3);
        assert_eq!(t.ids(), vec![1, 2]);
        t.resize(1, Axis::Horizontal, 100., 1000., 8.);
        let mut out = Default::default();
        t.frames(
            Rect {
                x: 0.,
                y: 0.,
                width: 1000.,
                height: 600.,
            },
            8.,
            Some(30.),
            None,
            &mut out,
        );
        assert!(out[&1].width > out[&2].width);
        assert!((out[&2].x + out[&2].width - 1000.).abs() < 0.01);
        assert_eq!(neighbor(1, "right", &out), Some(2));
        assert_eq!(neighbor(2, "down", &out), None);
    }
    #[test]
    fn repeated_mutations_never_duplicate_or_lose_windows() {
        let mut t = Tree::default();
        for i in 1..=30 {
            t.append(i);
        }
        for i in 1..30 {
            t.join(
                i,
                i + 1,
                if i % 2 == 0 {
                    Axis::Vertical
                } else {
                    Axis::Horizontal
                },
            );
            t.detach(i, Axis::Horizontal, i % 2 == 0);
            let mut ids = t.ids();
            ids.sort();
            assert_eq!(ids, (1..=30).collect::<Vec<_>>());
        }
        for i in 1..=30 {
            assert!(t.remove(i));
        }
        assert!(t.ids().is_empty());
    }
}
