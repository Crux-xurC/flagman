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

/// Every id on the grid, box by box down the page and, in each, along the flow of
/// the arcs, so that the boxes keep apart and most arcs lead onward. An inner box
/// comes under the nodes its outer one holds itself. A container has the middle
/// of what it holds.
pub fn by_boxes(
    ids: &[String],
    within: &HashMap<String, String>,
    arcs: &[(String, String)],
) -> HashMap<String, (f64, f64)> {
    let rank = flow(ids, arcs);
    let known: HashSet<&str> = ids.iter().map(String::as_str).collect();
    let mut held: HashMap<Option<&str>, Vec<&str>> = HashMap::new();
    for id in ids {
        // a loop of containers has no outermost one: take its members as loose
        let up = |id: &str| within.get(id).map(String::as_str).filter(|p| known.contains(p));
        let looped = std::iter::successors(up(id), |p| up(p)).take(ids.len()).any(|p| p == id);
        held.entry(if looped { None } else { up(id) }).or_default().push(id);
    }
    let mut pos = HashMap::new();
    seat(None, &held, &rank, &mut 0, &mut pos);
    pos
}

/// Seat what `of` holds from row `next` down; how deep the boxes in it nest.
fn seat<'a>(
    of: Option<&'a str>,
    held: &HashMap<Option<&'a str>, Vec<&'a str>>,
    rank: &HashMap<&str, usize>,
    next: &mut i64,
    pos: &mut HashMap<String, (f64, f64)>,
) -> i64 {
    let Some(kids) = held.get(&of) else { return 0 };
    let (inner, mut own): (Vec<&str>, Vec<&str>) = kids.iter().partition(|k| held.contains_key(&Some(**k)));
    own.sort_by_key(|k| rank[k]); // stable: else as listed
    let from = *next;
    for (i, id) in own.iter().enumerate() {
        let i = i as i64;
        pos.insert(id.to_string(), ((i % GRID_WIDTH) as f64, (from + i / GRID_WIDTH) as f64));
    }
    *next += (own.len() as i64 + GRID_WIDTH - 1) / GRID_WIDTH;
    let mut depth = 0;
    for id in inner {
        let blank = if *next > from { 1 + depth / 2 } else { 0 };
        *next += blank;
        let first = *next;
        let below = seat(Some(id), held, rank, next, pos);
        // a deeper one has more borders above it, too
        if first > 0 && below > 1 {
            let more = below / 2;
            for p in pos.values_mut().filter(|p| p.1 >= first as f64) {
                p.1 += more as f64;
            }
            *next += more;
        }
        depth = depth.max(below);
    }
    if let Some(id) = of {
        let all: Vec<(f64, f64)> = kids.iter().filter_map(|k| pos.get(*k).copied()).collect();
        let mid = |v: fn(&(f64, f64)) -> f64| {
            let (lo, hi) = all.iter().map(v).fold((f64::MAX, f64::MIN), |(a, b), x| (a.min(x), b.max(x)));
            (lo + hi) / 2.0
        };
        pos.insert(id.to_string(), (mid(|p| p.0), mid(|p| p.1)));
    }
    depth + 1
}

/// How far down the flow each id is: past everything that leads to it, but for
/// arcs that close a loop.
fn flow<'a>(ids: &'a [String], arcs: &'a [(String, String)]) -> HashMap<&'a str, usize> {
    let mut rank: HashMap<&str, usize> = ids.iter().map(|id| (id.as_str(), 0)).collect();
    let mut into: HashMap<&str, usize> = HashMap::new();
    let mut out: HashMap<&str, Vec<&str>> = HashMap::new();
    for (a, b) in arcs.iter().filter(|(a, b)| a != b) {
        *into.entry(b).or_default() += 1;
        out.entry(a).or_default().push(b);
    }
    let mut left: Vec<&str> = ids.iter().map(String::as_str).collect();
    while !left.is_empty() {
        // the first that nothing left leads to, or, in a loop, the first
        let i = left.iter().position(|id| into.get(id).is_none_or(|n| *n == 0)).unwrap_or(0);
        let id = left.remove(i);
        let next = rank[id] + 1;
        for b in out.remove(id).unwrap_or_default() {
            if let Some(n) = into.get_mut(b) {
                *n = n.saturating_sub(1);
            }
            if left.contains(&b) {
                let r = rank.entry(b).or_default();
                *r = next.max(*r);
            }
        }
    }
    rank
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

    #[test]
    fn boxes_are_seated_apart_and_along_the_flow() {
        let all = ids(&["c", "p", "b", "a", "q", "x", "y", "loose"]);
        let within: HashMap<String, String> =
            [("a", "p"), ("b", "p"), ("c", "p"), ("q", "p"), ("x", "q"), ("y", "q")]
                .map(|(k, v)| (k.to_string(), v.to_string()))
                .into();
        // a loop back from c does not upset the order
        let arcs = [("a", "b"), ("b", "c"), ("c", "a"), ("y", "x"), ("x", "x")]
            .map(|(a, b)| (a.to_string(), b.to_string()));
        let at = by_boxes(&all, &within, &arcs);
        assert_eq!(at.len(), all.len());
        assert!(at["b"].0 != at["c"].0 && at["y"].0 < at["x"].0);
        // rows: loose, then p's own, then q's, a row free between them
        let rows = |ids: &[&str]| ids.iter().map(|i| at[*i].1).collect::<Vec<_>>();
        assert_eq!(rows(&["a", "b", "c"]), [at["a"].1; 3]);
        assert!(at["a"].1 >= at["loose"].1 + 2.0 && at["x"].1 >= at["a"].1 + 2.0);
        assert_eq!(at["q"], ((at["x"].0 + at["y"].0) / 2.0, at["x"].1));
        // containers in a loop do not hang it, and everyone has a place
        let round = [("a", "b"), ("b", "a")].map(|(k, v)| (k.to_string(), v.to_string())).into();
        assert_eq!(by_boxes(&ids(&["a", "b"]), &round, &[]).len(), 2);
    }
}
