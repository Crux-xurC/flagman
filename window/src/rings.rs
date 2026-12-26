//! Placement on the concentric guide, by structure (docs/ptopmap.md#d-lattices).
//!
//! Containment radiates inward and relation outward: the deeper a node is nested,
//! the further in its ring, and the relation and merge nodes that lie in no
//! container take the outermost. Along the rings the nodes are then moved from
//! dot to dot while that makes the picture simpler: fewer arcs crossing or running
//! through a node, no two nodes too near, no node in a region it does not belong
//! to, siblings together, arcs short. A pure function of the graph, so the same map always gives the same picture.

use std::collections::{HashMap, HashSet, VecDeque};
use std::f64::consts::{FRAC_PI_2, TAU};

type Point = (f64, f64);

/// What a fault costs, against arc length (in ring spacings).
const CROSSING: f64 = 10.0;
const THROUGH: f64 = 10.0;
const NEAR: f64 = 30.0;
const SIBLING: f64 = 0.5;
const INTRUDER: f64 = 25.0;
/// How far a container's region reaches beyond the nodes it holds.
const REGION: f64 = 0.6;
/// Nearer than this, two nodes are too near; an arc this close runs through one.
const ROOM: f64 = 0.95;
const TOUCH: f64 = 0.3;
/// The work the search may do (arc and node tests), so a large map stays quick.
const BUDGET: usize = 10_000_000;

#[derive(Clone, PartialEq)]
pub struct Graph {
    pub ids: Vec<String>,
    /// child → parent
    pub within: HashMap<String, String>,
    /// the relation and merge nodes
    pub derived: HashSet<String>,
    pub arcs: Vec<(String, String)>,
}

/// Where dot `at` = `[ring, index]` lies, the centre at the origin, in ring
/// spacings, with `short` dots on a ring.
pub fn dot(at: [f64; 2], short: usize) -> Point {
    let a = TAU * at[1] / short as f64 - FRAC_PI_2;
    (at[0] * a.cos(), at[0] * a.sin())
}

/// `[ring, index]` for every id. A container, drawn as a region, has the middle
/// of what it holds (so not a dot).
pub fn place(g: &Graph, short: usize) -> HashMap<String, [f64; 2]> {
    let holds: HashSet<&str> = g.within.values().map(String::as_str).collect();
    let drawn: Vec<&str> = g.ids.iter().map(String::as_str).filter(|id| !holds.contains(id)).collect();
    let index: HashMap<&str, usize> = drawn.iter().enumerate().map(|(i, id)| (*id, i)).collect();

    let mut s = Search::new(g, &drawn, &index, short);
    s.start();
    s.improve();

    let mut out: HashMap<String, [f64; 2]> = HashMap::new();
    for (i, id) in drawn.iter().enumerate() {
        out.insert(id.to_string(), [s.ring[i] as f64, s.slot[i] as f64]);
    }
    for id in g.ids.iter().filter(|id| holds.contains(id.as_str())) {
        let inside: Vec<Point> =
            drawn.iter().enumerate().filter(|(_, d)| ancestors(g, d).contains(&id.as_str())).map(|(i, _)| s.at[i]).collect();
        let n = inside.len().max(1) as f64;
        let (x, y) = (inside.iter().map(|p| p.0).sum::<f64>() / n, inside.iter().map(|p| p.1).sum::<f64>() / n);
        let turn = (y.atan2(x) + FRAC_PI_2) / TAU * short as f64;
        out.insert(id.clone(), [x.hypot(y), turn]);
    }
    out
}

/// The containers around a node, nearest first (a loop in the data ends it).
fn ancestors<'a>(g: &'a Graph, id: &str) -> Vec<&'a str> {
    let mut up: Vec<&str> = Vec::new();
    let mut at = g.within.get(id);
    while let Some(p) = at {
        if p == id || up.contains(&p.as_str()) {
            break;
        }
        up.push(p);
        at = g.within.get(p);
    }
    up
}

struct Search {
    short: usize,
    ring: Vec<usize>,
    slot: Vec<usize>,
    at: Vec<Point>,
    arcs: Vec<(usize, usize)>,
    /// each node's arcs, by index
    of: Vec<Vec<usize>>,
    siblings: Vec<Vec<usize>>,
    /// for each container, whether it holds each node, at any depth
    regions: Vec<Vec<bool>>,
    /// which node is on a dot
    taken: HashMap<(usize, usize), usize>,
    work: usize,
}

impl Search {
    fn new(g: &Graph, drawn: &[&str], index: &HashMap<&str, usize>, short: usize) -> Search {
        // an arc of a container is taken to the first node it holds
        let end = |id: &str| -> Option<usize> {
            index.get(id).copied().or_else(|| drawn.iter().position(|d| ancestors(g, d).contains(&id)))
        };
        let mut arcs: Vec<(usize, usize)> = Vec::new();
        for (a, b) in &g.arcs {
            if g.within.get(b) == Some(a) {
                continue; // containment: the region shows it
            }
            if let (Some(u), Some(v)) = (end(a), end(b)) {
                if u != v && !arcs.contains(&(u, v)) {
                    arcs.push((u, v));
                }
            }
        }
        let mut of = vec![Vec::new(); drawn.len()];
        for (k, &(u, v)) in arcs.iter().enumerate() {
            of[u].push(k);
            of[v].push(k);
        }
        let parent: Vec<Option<&String>> = drawn.iter().map(|d| g.within.get(*d)).collect();
        let siblings = (0..drawn.len())
            .map(|i| (0..drawn.len()).filter(|&j| j != i && parent[i].is_some() && parent[i] == parent[j]).collect())
            .collect();

        let mut holders: Vec<&String> = g.within.values().collect();
        holders.sort();
        holders.dedup();
        let regions = holders
            .iter()
            .map(|h| drawn.iter().map(|d| ancestors(g, d).contains(&h.as_str())).collect::<Vec<bool>>())
            .filter(|held| held.contains(&true))
            .collect();

        // levels from the centre out: the deepest first, free relations last
        let depth: Vec<usize> = drawn.iter().map(|d| ancestors(g, d).len()).collect();
        let deepest = depth.iter().copied().max().unwrap_or(0);
        let level: Vec<usize> = (0..drawn.len())
            .map(|i| if depth[i] == 0 && g.derived.contains(drawn[i]) { deepest + 1 } else { deepest - depth[i] })
            .collect();
        let mut ring = vec![1; drawn.len()];
        let mut next = 1;
        for l in 0..=deepest + 1 {
            let count = level.iter().filter(|&&x| x == l).count();
            if count == 0 {
                continue;
            }
            // far enough out that its nodes, spread over the dots, have room
            let apart = (short / count).max(1) as f64 / short as f64;
            let chord = 2.0 * (TAU / 2.0 * apart.min(0.5)).sin();
            let r = next.max((ROOM / chord).ceil() as usize).min(short);
            for i in (0..drawn.len()).filter(|&i| level[i] == l) {
                ring[i] = r;
            }
            next = r + 1;
        }

        Search {
            short,
            ring,
            slot: vec![0; drawn.len()],
            at: vec![(0.0, 0.0); drawn.len()],
            arcs,
            of,
            siblings,
            regions,
            taken: HashMap::new(),
            work: 0,
        }
    }

    /// Seat everyone once: along the graph, so that what is joined starts near,
    /// evenly round each ring.
    fn start(&mut self) {
        let n = self.ring.len();
        let mut order = Vec::new();
        let mut seen = vec![false; n];
        for first in 0..n {
            let mut queue = VecDeque::from([first]);
            while let Some(i) = queue.pop_front() {
                if std::mem::replace(&mut seen[i], true) {
                    continue;
                }
                order.push(i);
                let near = self.of[i].iter().map(|&k| if self.arcs[k].0 == i { self.arcs[k].1 } else { self.arcs[k].0 });
                queue.extend(self.siblings[i].iter().copied().chain(near));
            }
        }
        let mut on: HashMap<usize, Vec<usize>> = HashMap::new();
        for i in order {
            on.entry(self.ring[i]).or_default().push(i);
        }
        for nodes in on.values() {
            for (k, &i) in nodes.iter().enumerate() {
                self.seat(i, k * self.short / nodes.len());
            }
        }
    }

    fn seat(&mut self, i: usize, slot: usize) {
        self.slot[i] = slot;
        self.at[i] = dot([self.ring[i] as f64, slot as f64], self.short);
        self.taken.insert((self.ring[i], slot), i);
    }

    fn unseat(&mut self, i: usize) {
        self.taken.remove(&(self.ring[i], self.slot[i]));
    }

    /// Move node after node to its best dot (or change places with who is there)
    /// until nothing gets better.
    fn improve(&mut self) {
        for _ in 0..30 {
            let mut better = false;
            for i in 0..self.ring.len() {
                let home = self.slot[i];
                let mut best = (1e-6, home);
                for slot in (0..self.short).filter(|&s| s != home) {
                    if self.work > BUDGET {
                        return;
                    }
                    let gain = self.try_move(i, home, slot);
                    if gain > best.0 {
                        best = (gain, slot);
                    }
                }
                if best.1 != home {
                    self.exchange(i, best.1);
                    better = true;
                }
            }
            if !better {
                return;
            }
        }
    }

    /// What going to `slot` would save; leaves everything as it was.
    fn try_move(&mut self, i: usize, home: usize, slot: usize) -> f64 {
        let other = self.taken.get(&(self.ring[i], slot)).copied();
        let cost = |s: &mut Search| s.cost(i) + other.map_or(0.0, |j| s.cost(j)) + s.intrusions();
        let before = cost(self);
        self.exchange(i, slot);
        let after = cost(self);
        self.exchange(i, home);
        before - after
    }

    fn exchange(&mut self, i: usize, slot: usize) {
        let home = self.slot[i];
        let other = self.taken.get(&(self.ring[i], slot)).copied();
        self.unseat(i);
        if let Some(j) = other {
            self.unseat(j);
            self.seat(j, home);
        }
        self.seat(i, slot);
    }

    /// Nodes in the region of a container that does not hold them, and regions
    /// that overlap though neither is in the other.
    fn intrusions(&mut self) -> f64 {
        self.work += self.regions.len() * (self.at.len() + self.regions.len());
        let boxes: Vec<(Point, Point)> = self
            .regions
            .iter()
            .map(|held| {
                let inside = self.at.iter().zip(held).filter(|(_, h)| **h).map(|(p, _)| *p);
                let (low, high) = inside.fold(((f64::MAX, f64::MAX), (f64::MIN, f64::MIN)), |(l, h), p| {
                    ((l.0.min(p.0), l.1.min(p.1)), (h.0.max(p.0), h.1.max(p.1)))
                });
                ((low.0 - REGION, low.1 - REGION), (high.0 + REGION, high.1 + REGION))
            })
            .collect();
        let mut faults = 0;
        for (k, (low, high)) in boxes.iter().enumerate() {
            let held = &self.regions[k];
            faults += (0..self.at.len())
                .filter(|&i| !held[i])
                .filter(|&i| {
                    let p = self.at[i];
                    p.0 > low.0 && p.0 < high.0 && p.1 > low.1 && p.1 < high.1
                })
                .count();
            for (j, (l, h)) in boxes.iter().enumerate().skip(k + 1) {
                let nested = held.iter().zip(&self.regions[j]).any(|(a, b)| *a && *b);
                faults += (!nested && low.0 < h.0 && l.0 < high.0 && low.1 < h.1 && l.1 < high.1) as usize;
            }
        }
        INTRUDER * faults as f64
    }

    /// The faults and lengths one node has a part in.
    fn cost(&mut self, i: usize) -> f64 {
        self.work += (self.of[i].len() + 1) * (self.arcs.len() + self.at.len());
        let mut sum = 0.0;
        for &k in &self.of[i] {
            let (u, v) = self.arcs[k];
            let (p, q) = (self.at[u], self.at[v]);
            sum += distance(p, q);
            for &(a, b) in &self.arcs {
                if a != u && a != v && b != u && b != v && cross(p, q, self.at[a], self.at[b]) {
                    sum += CROSSING;
                }
            }
            for (j, &c) in self.at.iter().enumerate() {
                if j != u && j != v && from_arc(c, p, q) < TOUCH {
                    sum += THROUGH;
                }
            }
        }
        for &(a, b) in &self.arcs {
            if a != i && b != i && from_arc(self.at[i], self.at[a], self.at[b]) < TOUCH {
                sum += THROUGH;
            }
        }
        for (j, &c) in self.at.iter().enumerate() {
            if j != i && distance(self.at[i], c) < ROOM {
                sum += NEAR;
            }
        }
        sum + self.siblings[i].iter().map(|&j| SIBLING * distance(self.at[i], self.at[j])).sum::<f64>()
    }
}

fn distance(a: Point, b: Point) -> f64 {
    (a.0 - b.0).hypot(a.1 - b.1)
}

fn cross(p: Point, q: Point, a: Point, b: Point) -> bool {
    let side = |o: Point, d: Point, x: Point| (d.0 - o.0) * (x.1 - o.1) - (d.1 - o.1) * (x.0 - o.0) > 0.0;
    side(p, q, a) != side(p, q, b) && side(a, b, p) != side(a, b, q)
}

/// How far a point is from the segment `p`–`q`.
fn from_arc(c: Point, p: Point, q: Point) -> f64 {
    let (dx, dy) = (q.0 - p.0, q.1 - p.1);
    let len2 = dx * dx + dy * dy;
    if len2 == 0.0 {
        return distance(c, p);
    }
    let t = (((c.0 - p.0) * dx + (c.1 - p.1) * dy) / len2).clamp(0.0, 1.0);
    distance(c, (p.0 + t * dx, p.1 + t * dy))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn graph(ids: &[&str], within: &[(&str, &str)], derived: &[&str], arcs: &[(&str, &str)]) -> Graph {
        let s = |x: &&str| x.to_string();
        let pair = |(a, b): &(&str, &str)| (a.to_string(), b.to_string());
        Graph {
            ids: ids.iter().map(s).collect(),
            within: within.iter().map(pair).collect(),
            derived: derived.iter().map(s).collect(),
            arcs: arcs.iter().map(pair).collect(),
        }
    }

    /// The orders map after `direct`.
    fn orders() -> Graph {
        graph(
            &["acc", "place", "b", "ord", "svc", "acc_place", "place_ord", "b_place", "place_merge"],
            &[("ord", "svc")],
            &["acc_place", "place_ord", "b_place", "place_merge"],
            &[
                ("acc", "acc_place"), ("acc_place", "place_merge"), ("place", "place_ord"), ("place_ord", "ord"),
                ("b", "b_place"), ("b_place", "place_merge"), ("place_merge", "place"), ("svc", "ord"),
            ],
        )
    }

    fn crossings(g: &Graph, at: &HashMap<String, [f64; 2]>, short: usize) -> usize {
        let p = |id: &String| dot(at[id], short);
        let arcs: Vec<_> = g.arcs.iter().filter(|(a, b)| g.within.get(b) != Some(a)).collect();
        let mut n = 0;
        for (k, (a, b)) in arcs.iter().enumerate() {
            for (c, d) in &arcs[k + 1..] {
                let apart = a != c && a != d && b != c && b != d;
                n += (apart && cross(p(a), p(b), p(c), p(d))) as usize;
            }
        }
        n
    }

    #[test]
    fn containment_goes_inward_and_relation_outward() {
        let g = orders();
        let short = g.ids.len() + 2;
        let at = place(&g, short);
        assert!(at["ord"][0] < at["acc"][0], "a nested node is further in");
        for source in ["acc", "place", "b"] {
            assert_eq!(at[source][0], at["acc"][0], "one depth, one ring");
        }
        for r in ["acc_place", "place_ord", "b_place", "place_merge"] {
            assert!(at[r][0] > at["acc"][0], "a relation is further out");
        }
        let (svc, ord) = (dot(at["svc"], short), dot(at["ord"], short));
        assert!(distance(svc, ord) < 1e-9, "a container is in the middle of what it holds");
        assert_eq!(crossings(&g, &at, short), 0);
        assert!(at == place(&g, short), "the same map, the same picture");
    }

    #[test]
    fn everyone_has_a_dot_of_their_own_with_room() {
        // three containers of four, chained inside, with links between them
        let ids: Vec<String> = (0..3).flat_map(|c| (0..4).map(move |k| format!("n{c}{k}"))).collect();
        let mut arcs: Vec<(String, String)> = Vec::new();
        for c in 0..3 {
            for k in 0..3 {
                arcs.push((format!("n{c}{k}"), format!("n{c}{}", k + 1)));
            }
            arcs.push((format!("n{c}3"), format!("n{}0", (c + 1) % 3)));
        }
        let within = ids.iter().map(|id| (id.clone(), format!("box{}", &id[1..2]))).collect();
        let all: Vec<String> = ids.iter().cloned().chain((0..3).map(|c| format!("box{c}"))).collect();
        let g = Graph { ids: all, within, derived: HashSet::new(), arcs };
        let short = g.ids.len() + 2;
        let at = place(&g, short);
        for (i, a) in ids.iter().enumerate() {
            for b in &ids[i + 1..] {
                let d = distance(dot(at[a], short), dot(at[b], short));
                assert!(d >= ROOM, "{a} and {b} are {d} apart");
            }
        }
        assert_eq!(crossings(&g, &at, short), 0);
    }

    #[test]
    fn no_node_is_in_a_region_it_does_not_belong_to() {
        let g = graph(
            &["web", "app", "cli", "auth", "cart", "pay", "users", "items", "log", "core", "data"],
            &[("auth", "core"), ("cart", "core"), ("pay", "core"), ("users", "data"), ("items", "data"), ("log", "data")],
            &[],
            &[
                ("web", "auth"), ("app", "auth"), ("web", "cart"), ("app", "cart"), ("cli", "log"),
                ("auth", "users"), ("cart", "items"), ("cart", "pay"), ("pay", "log"),
            ],
        );
        let drawn: Vec<&str> = g.ids[..9].iter().map(String::as_str).collect();
        let index = drawn.iter().enumerate().map(|(i, id)| (*id, i)).collect();
        let mut s = Search::new(&g, &drawn, &index, 13);
        s.start();
        s.improve();
        assert_eq!(s.intrusions(), 0.0);
    }

    #[test]
    fn a_loop_of_containers_and_an_empty_map_end() {
        let g = graph(&["a", "b", "c"], &[("a", "b"), ("b", "a")], &[], &[("a", "c")]);
        assert_eq!(place(&g, 5).len(), 3);
        assert!(place(&graph(&[], &[], &[], &[]), 2).is_empty());
    }

    #[test]
    fn a_large_map_stays_quick() {
        let ids: Vec<String> = (0..200).map(|i| format!("n{i}")).collect();
        let arcs = (0..300).map(|i| (ids[i * 7 % 200].clone(), ids[(i * 13 + 5) % 200].clone())).collect();
        let g = Graph { ids, within: HashMap::new(), derived: HashSet::new(), arcs };
        let begun = std::time::Instant::now();
        assert_eq!(place(&g, 202).len(), 200);
        eprintln!("200 nodes: {:?}", begun.elapsed());
        assert!(begun.elapsed().as_secs() < 5);
    }
}
