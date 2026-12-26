//! Lattice placement — the circle primitive and a pass that gives every node a
//! position (docs/structure.md#d-circle-primitive, docs/ptopmap.md#d-pipeline
//! `place`). Done in the window (Rust), where the geometry meets the drawing.
//!
//! A node's `within` children seat on a ring around it (containment inside); the
//! rest fall back to a grid or to the average of their placed neighbours. Every
//! position is in lattice units (col, row) and is computed, not stored: nodes
//! that already carry an `at` are kept fixed, the others are placed around them.

use std::collections::{HashMap, HashSet};
use std::f64::consts::{FRAC_PI_2, TAU};

/// How far (in cells) a parent's children ring sits from it.
const RING_RADIUS: f64 = 1.6;
/// Grid fallback wraps to a new row after this many columns.
const GRID_WIDTH: i64 = 6;
/// Two nodes nearer than this (in cells) hide one another.
const CLEAR: f64 = 0.5;

/// Point `k` of `n` equidistant on a circle, from a centre and radius. `k = 0`
/// is at the top; they go clockwise.
pub fn ring_point(center: (f64, f64), radius: f64, k: usize, n: usize) -> (f64, f64) {
    let n = n.max(1);
    let a = TAU * (k as f64) / (n as f64) - FRAC_PI_2;
    (center.0 + radius * a.cos(), center.1 + radius * a.sin())
}

/// Give every id a lattice position. `fixed` are the nodes that already have an
/// `at`; `within` maps child → parent; `arcs` are `(from, to)`.
pub fn place(
    ids: &[String],
    within: &HashMap<String, String>,
    arcs: &[(String, String)],
    fixed: &HashMap<String, (f64, f64)>,
) -> HashMap<String, (f64, f64)> {
    let mut pos = fixed.clone();
    let mut averaged: Vec<&String> = Vec::new();
    let mut occupied: HashSet<(i64, i64)> = pos
        .values()
        .map(|&(c, r)| (c.round() as i64, r.round() as i64))
        .collect();

    // children grouped by parent, in id order (stable ring angles)
    let mut children: HashMap<&str, Vec<&str>> = HashMap::new();
    for id in ids {
        if let Some(p) = within.get(id) {
            children.entry(p.as_str()).or_default().push(id.as_str());
        }
    }

    // Relative passes: a child rings around its (placed) parent; any other node
    // with placed arc-neighbours lands at their average. Repeated so chains and
    // nesting resolve inward from the fixed nodes.
    for _ in 0..12 {
        let mut changed = false;
        for id in ids {
            if pos.contains_key(id) {
                continue;
            }
            if let Some(parent) = within.get(id) {
                if let Some(&center) = pos.get(parent) {
                    let sibs = &children[parent.as_str()];
                    let k = sibs.iter().position(|s| *s == id.as_str()).unwrap_or(0);
                    pos.insert(id.clone(), ring_point(center, RING_RADIUS, k, sibs.len()));
                    changed = true;
                }
                continue; // a child waits for its parent, it is not averaged
            }
            if let Some(p) = neighbours_mean(id, arcs, &pos) {
                pos.insert(id.clone(), p);
                averaged.push(id);
                changed = true;
            }
        }
        if !changed {
            break;
        }
    }

    // The first averages knew only the neighbours placed so far (a relation into
    // a merge sat right on its source): settle them with all known.
    for _ in 0..50 {
        for id in &averaged {
            if let Some(p) = neighbours_mean(id, arcs, &pos) {
                pos.insert((*id).clone(), p);
            }
        }
    }

    // whatever is left has no anchor (an isolated node, or a cluster with no
    // fixed member) → a grid
    let mut scan = (0i64, 0i64);
    for id in ids {
        if !pos.contains_key(id) {
            let cell = next_free(&mut scan, &occupied);
            occupied.insert(cell);
            pos.insert(id.clone(), (cell.0 as f64, cell.1 as f64));
        }
    }

    // An averaged node may still hide another (a lone neighbour, two relations
    // between one pair): step it aside. A container is a region, not in the way.
    let mut seated: Vec<(f64, f64)> = ids
        .iter()
        .filter(|id| !averaged.contains(id) && !children.contains_key(id.as_str()))
        .map(|id| pos[id])
        .collect();
    for id in averaged {
        let at = pos[id];
        let free = |p: &(f64, f64)| seated.iter().all(|q| (p.0 - q.0).hypot(p.1 - q.1) >= CLEAR);
        let aside = (1..=4).flat_map(|r| (0..8).map(move |k| ring_point(at, r as f64, k, 8)));
        let p = std::iter::once(at).chain(aside).find(free).unwrap_or(at);
        pos.insert(id.clone(), p);
        seated.push(p);
    }

    pos
}

/// The average place of a node's placed arc-neighbours, if it has any.
fn neighbours_mean(
    id: &str,
    arcs: &[(String, String)],
    pos: &HashMap<String, (f64, f64)>,
) -> Option<(f64, f64)> {
    let near: Vec<(f64, f64)> = arcs
        .iter()
        .filter_map(|(a, b)| match (a == id, b == id) {
            (true, false) => pos.get(b).copied(),
            (false, true) => pos.get(a).copied(),
            _ => None,
        })
        .collect();
    let n = near.len() as f64;
    (n > 0.0).then(|| (near.iter().map(|p| p.0).sum::<f64>() / n, near.iter().map(|p| p.1).sum::<f64>() / n))
}

/// The next grid cell not in `occupied`, scanning rows of `GRID_WIDTH`.
fn next_free(scan: &mut (i64, i64), occupied: &HashSet<(i64, i64)>) -> (i64, i64) {
    loop {
        let cell = *scan;
        scan.0 += 1;
        if scan.0 >= GRID_WIDTH {
            scan.0 = 0;
            scan.1 += 1;
        }
        if !occupied.contains(&cell) {
            return cell;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ids(v: &[&str]) -> Vec<String> {
        v.iter().map(|s| s.to_string()).collect()
    }

    #[test]
    fn a_ring_point_is_on_the_circle() {
        let (cx, cy, r) = (10.0, 10.0, 2.0);
        for (k, n) in [(0, 4), (1, 4), (2, 4), (3, 4)] {
            let (x, y) = ring_point((cx, cy), r, k, n);
            let d = ((x - cx).powi(2) + (y - cy).powi(2)).sqrt();
            assert!((d - r).abs() < 1e-9, "point {k}/{n} is radius r from centre");
        }
    }

    #[test]
    fn keeps_fixed_and_places_the_rest() {
        let ids = ids(&["a", "b", "svc", "ord"]);
        let within: HashMap<String, String> = [("ord".to_string(), "svc".to_string())].into();
        let arcs = vec![("a".to_string(), "b".to_string())];
        let fixed: HashMap<String, (f64, f64)> = [("a".to_string(), (1.0, 1.0))].into();

        let pos = place(&ids, &within, &arcs, &fixed);

        assert_eq!(pos.len(), ids.len(), "every node is placed");
        assert_eq!(pos["a"], (1.0, 1.0), "a fixed node keeps its at");
        let d = ((pos["ord"].0 - pos["svc"].0).powi(2) + (pos["ord"].1 - pos["svc"].1).powi(2)).sqrt();
        assert!(d <= RING_RADIUS + 0.01, "ord rings around its parent svc (d={d})");
    }

    #[test]
    fn no_placed_node_hides_another() {
        // the orders map after `direct`, a lone neighbour, and a doubled relation
        let ids = ids(&["acc", "place", "b", "acc_place", "b_place", "place_merge", "new", "r1", "r2"]);
        let arcs: Vec<(String, String)> = [
            ("acc", "acc_place"), ("acc_place", "place_merge"),
            ("b", "b_place"), ("b_place", "place_merge"), ("place_merge", "place"),
            ("b", "new"),
            ("acc", "r1"), ("r1", "b"), ("acc", "r2"), ("r2", "b"),
        ]
        .iter()
        .map(|(a, b)| (a.to_string(), b.to_string()))
        .collect();
        let fixed: HashMap<String, (f64, f64)> =
            [("acc", (1.0, 1.0)), ("place", (4.0, 1.0)), ("b", (1.0, 5.0))]
                .map(|(id, p)| (id.to_string(), p))
                .into();

        let pos = place(&ids, &HashMap::new(), &arcs, &fixed);

        for (i, a) in ids.iter().enumerate() {
            for b in &ids[i + 1..] {
                let d = (pos[a].0 - pos[b].0).hypot(pos[a].1 - pos[b].1);
                assert!(d >= CLEAR, "{a} {:?} hides {b} {:?}", pos[a], pos[b]);
            }
        }
        assert_eq!(pos["acc"], (1.0, 1.0));
    }

    #[test]
    fn a_reified_node_lands_between_its_neighbours() {
        // x -> r -> y, with x and y fixed; r should land between them
        let ids = ids(&["x", "y", "r"]);
        let within = HashMap::new();
        let arcs = vec![
            ("x".to_string(), "r".to_string()),
            ("r".to_string(), "y".to_string()),
        ];
        let fixed: HashMap<String, (f64, f64)> =
            [("x".to_string(), (0.0, 0.0)), ("y".to_string(), (4.0, 0.0))].into();

        let pos = place(&ids, &within, &arcs, &fixed);

        assert!((pos["r"].0 - 2.0).abs() < 0.01 && pos["r"].1.abs() < 0.01, "r at midpoint, got {:?}", pos["r"]);
    }
}
