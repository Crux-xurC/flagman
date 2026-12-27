//! The way an arc takes: straight, unless that would lead it through another node
//! (it would read as an arc to it) or along the arc that comes back. Then it is
//! bent, no more than it needs. Computed for each drawing, never stored.

type Point = (f64, f64);

/// An arc's line keeps this far from the centre of a node it does not join.
const CLEAR: f64 = crate::NODE_R + 5.0;
/// How far from the straight line its middle may go, tried in this order.
const BENDS: [f64; 13] = [0.0, 14.0, 28.0, -28.0, 46.0, -46.0, 70.0, -70.0, 100.0, -100.0, 140.0, -140.0, 190.0];

/// How far arcs between the same two nodes are apart.
const STEP: f64 = 14.0;

/// The line, centre to centre, as points along it.
pub struct Route(Vec<Point>);

/// From `p` to `q`, past `others`; `aside` of the straight line by so many steps,
/// as there are other arcs between the two.
pub fn route(p: Point, q: Point, others: &[Point], aside: usize) -> Route {
    let len = dist(p, q);
    if len < 1.0 {
        return looped(p, 1.0 + 0.35 * aside as f64);
    }
    // only a node near enough to be reached by some bend matters
    let near: Vec<Point> =
        others.iter().filter(|o| from_line(**o, p, q) < 190.0 + CLEAR).copied().collect();
    let hits = |r: &Route| {
        near.iter().filter(|o| r.0.windows(2).any(|s| from_line(**o, s[0], s[1]) < CLEAR)).count()
    };
    // aside, all bend to one side: the arcs that come back have the other
    let least = STEP * aside as f64;
    let bends = BENDS.iter().copied().filter(|b| aside == 0 || *b > least);
    let tried = std::iter::once(least).chain(bends).map(|b| bent(p, q, b)).map(|r| (hits(&r), r));
    let mut best: Option<(usize, Route)> = None;
    for (n, r) in tried {
        if best.as_ref().is_none_or(|(least, _)| n < *least) {
            best = Some((n, r));
        }
        if n == 0 {
            break;
        }
    }
    best.expect("there are bends").1
}

fn bent(p: Point, q: Point, by: f64) -> Route {
    if by == 0.0 {
        return Route(vec![p, q]);
    }
    let len = dist(p, q);
    let (nx, ny) = (-(q.1 - p.1) / len, (q.0 - p.0) / len);
    // a quadratic curve goes half as far as its control point
    let c = ((p.0 + q.0) / 2.0 - nx * by * 2.0, (p.1 + q.1) / 2.0 - ny * by * 2.0);
    let at = |i: i32| {
        let t = i as f64 / 24.0;
        let (a, b, d) = ((1.0 - t) * (1.0 - t), 2.0 * t * (1.0 - t), t * t);
        (a * p.0 + b * c.0 + d * q.0, a * p.1 + b * c.1 + d * q.1)
    };
    Route((0..=24).map(at).collect())
}

/// Back to where it starts: a loop over the node, the larger for another one.
pub fn looped((x, y): Point, size: f64) -> Route {
    let r = crate::NODE_R * size;
    let at = |i: i32| {
        let t = std::f64::consts::TAU * i as f64 / 24.0;
        (x + r * 0.85 * t.sin(), y - r * 1.25 * (1.0 - t.cos()))
    };
    Route((0..=24).map(at).collect())
}

impl Route {
    /// The same way, so many times as large.
    pub fn grown(mut self, by: f64) -> Route {
        self.0.iter_mut().for_each(|p| *p = (p.0 * by, p.1 * by));
        self
    }

    pub fn length(&self) -> f64 {
        self.0.windows(2).map(|s| dist(s[0], s[1])).sum()
    }

    /// The corners of what it takes up.
    pub fn extent(&self) -> (Point, Point) {
        let all = |(a, b): (Point, Point), p: &Point| ((a.0.min(p.0), a.1.min(p.1)), (b.0.max(p.0), b.1.max(p.1)));
        self.0.iter().fold((self.0[0], self.0[0]), all)
    }

    /// The point `d` along the line, and the direction there.
    pub fn at(&self, d: f64) -> (Point, Point) {
        let mut left = d.max(0.0);
        let mut last = (self.0[0], (1.0, 0.0));
        for s in self.0.windows(2) {
            let len = dist(s[0], s[1]);
            if len < 1e-9 {
                continue;
            }
            let u = ((s[1].0 - s[0].0) / len, (s[1].1 - s[0].1) / len);
            if left <= len {
                return ((s[0].0 + u.0 * left, s[0].1 + u.1 * left), u);
            }
            left -= len;
            last = (s[1], u);
        }
        last
    }

    /// The part of the line that is clear of both ends, as these say of a point told
    /// from the centre there.
    pub fn between(&self, start: impl Fn(Point) -> bool, end: impl Fn(Point) -> bool) -> Vec<Point> {
        let told = |a: Point, c: Point| (a.0 - c.0, a.1 - c.1);
        let (p, q) = (self.0[0], self.0[self.0.len() - 1]);
        let len = self.length();
        let step = 1.0_f64.min(len / 8.0);
        let walk = |far: &dyn Fn(f64) -> bool| {
            let mut d = 0.0;
            while d < len && !far(d) {
                d += step;
            }
            d
        };
        let mut a = walk(&|d| start(told(self.at(d).0, p)));
        let mut b = len - walk(&|d| end(told(self.at(len - d).0, q)));
        if a > b {
            (a, b) = (a.min(len / 2.0), b.max(len / 2.0)); // the ends meet: there is no line between
        }
        let mut out = vec![self.at(a).0];
        let mut d = 0.0;
        for s in self.0.windows(2) {
            d += dist(s[0], s[1]);
            if d > a + 0.5 && d < b - 0.5 {
                out.push(s[1]);
            }
        }
        out.push(self.at(b).0);
        out
    }
}

fn dist(a: Point, b: Point) -> f64 {
    (a.0 - b.0).hypot(a.1 - b.1)
}

/// How far `c` is from the line between `p` and `q`.
fn from_line(c: Point, p: Point, q: Point) -> f64 {
    let (dx, dy) = (q.0 - p.0, q.1 - p.1);
    let t = ((c.0 - p.0) * dx + (c.1 - p.1) * dy) / (dx * dx + dy * dy).max(1e-9);
    let t = t.clamp(0.0, 1.0);
    dist(c, (p.0 + t * dx, p.1 + t * dy))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn an_arc_is_straight_unless_a_node_or_its_return_is_in_the_way() {
        let (p, q) = ((0.0, 0.0), (300.0, 0.0));
        assert_eq!(route(p, q, &[(150.0, 90.0)], 0).0, [p, q]);
        for others in [vec![(150.0, 0.0)], vec![(100.0, 3.0), (200.0, -3.0)], vec![(150.0, 0.0), (150.0, -70.0)]] {
            let r = route(p, q, &others, 0);
            assert_eq!((r.0[0], *r.0.last().unwrap()), (p, q));
            for o in others {
                assert!(r.0.windows(2).all(|s| from_line(o, s[0], s[1]) >= CLEAR));
            }
        }
        // there and back lie on two sides
        let (there, back) = (route(p, q, &[], 1).at(150.0).0, route(q, p, &[], 1).at(150.0).0);
        assert!(there.1 * back.1 < 0.0);
        // and several lie apart, however many
        let mut last = -20.0;
        for n in 0..20 {
            let y = -route(p, q, &[], n).at(route(p, q, &[], n).length() / 2.0).0.1;
            assert!(y > last + 10.0);
            last = y;
        }
    }

    #[test]
    fn an_arc_ends_at_the_rims_and_a_loop_is_seen() {
        let far = |r: f64| move |(x, y): Point| x.hypot(y) >= r;
        let line = route((0.0, 0.0), (300.0, 0.0), &[], 0).between(far(16.0), far(22.0));
        assert!((line[0].0 - 16.0).abs() <= 1.0 && (line[line.len() - 1].0 - 278.0).abs() <= 1.0);
        let r = route((5.0, 5.0), (5.0, 5.0), &[], 0);
        assert!(r.length() > 60.0 && r.between(far(16.0), far(22.0)).len() > 4);
    }
}
