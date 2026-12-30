//! The guide: a layer drawn under the map, and the points `c` snaps to.
//!
//! It knows nothing of the nodes, and no node's place depends on it: an `at` is
//! in cells, `[across, down]`, whichever guide is shown. So changing the guide
//! moves nothing, and what works on one guide works on all.

use gtk::cairo::Context;
use std::f64::consts::{FRAC_PI_2, TAU};

use crate::rings;

/// The middle of the rings, in cells. Fixed, so a new node does not shift them.
const CENTRE: f64 = 6.0;

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Guide {
    Grid,
    /// this many rings, with this many dots on each
    Rings(usize),
}

impl Guide {
    /// The rings are sized to the map: its objects could line up straight, with a
    /// cell of margin each end (decided with Crux).
    pub fn new(lattice: &str, objects: usize) -> Guide {
        if lattice == "concentric" { Guide::Rings(objects + 2) } else { Guide::Grid }
    }

    /// The `at` of a dot `[ring, index]`, short enough to read in the table.
    pub fn dot(short: usize, dot: [f64; 2]) -> [f64; 2] {
        let (x, y) = rings::dot(dot, short);
        [x, y].map(|v| ((CENTRE + v) * 1000.0).round() / 1000.0)
    }

    /// The guide's point nearest to `at`.
    pub fn snap(self, at: [f64; 2]) -> [f64; 2] {
        match self {
            Guide::Grid => at.map(f64::round),
            Guide::Rings(short) => {
                let (x, y) = (at[0] - CENTRE, at[1] - CENTRE);
                let ring = x.hypot(y).round().clamp(1.0, short as f64);
                let turn = (y.atan2(x) + FRAC_PI_2) / TAU * short as f64;
                Guide::dot(short, [ring, turn.round().rem_euclid(short as f64)])
            }
        }
    }

    /// The corners of what a picture of the whole guide takes up, in cells; the
    /// grid has no end.
    pub fn reach(self) -> Option<([f64; 2], [f64; 2])> {
        match self {
            Guide::Grid => None,
            Guide::Rings(short) => {
                Some(([CENTRE - short as f64; 2], [CENTRE + short as f64; 2]))
            }
        }
    }

    /// Draw it where `px` puts a place in cells, over the pixels `from`..`to`.
    pub fn draw(
        self,
        cr: &Context,
        px: impl Fn([f64; 2]) -> (f64, f64),
        (from, to): ((f64, f64), (f64, f64)),
        zoom: f64,
    ) {
        let origin = px([0.0, 0.0]);
        let one = px([1.0, 1.0]);
        let (cw, ch) = (one.0 - origin.0, one.1 - origin.1);
        cr.set_line_width(1.0 / zoom);
        match self {
            // many lines, so fainter than the rings
            Guide::Grid => {
                cr.set_source_rgb(0.098, 0.165, 0.137);
                let mut x = origin.0 + ((from.0 - origin.0) / cw).floor() * cw;
                while x < to.0 {
                    cr.move_to(x, from.1);
                    cr.line_to(x, to.1);
                    x += cw;
                }
                let mut y = origin.1 + ((from.1 - origin.1) / ch).floor() * ch;
                while y < to.1 {
                    cr.move_to(from.0, y);
                    cr.line_to(to.0, y);
                    y += ch;
                }
                let _ = cr.stroke();
            }
            Guide::Rings(short) => {
                cr.set_source_rgb(0.180, 0.330, 0.260);
                let (cx, cy) = px([CENTRE, CENTRE]);
                for ring in 1..=short {
                    cr.new_sub_path();
                    cr.arc(cx, cy, ring as f64 * cw, 0.0, TAU);
                    let _ = cr.stroke();
                    for k in 0..short {
                        let (x, y) = px(Guide::dot(short, [ring as f64, k as f64]));
                        cr.new_sub_path();
                        cr.arc(x, y, 2.5 / zoom, 0.0, TAU);
                        let _ = cr.fill();
                    }
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn snap_gives_the_nearest_point_and_keeps_one_already_on_it() {
        assert_eq!(Guide::Grid.snap([1.4, 2.6]), [1.0, 3.0]);
        let g = Guide::new("concentric", 6);
        let Guide::Rings(short) = g else { panic!() };
        let dots: Vec<_> = (1..=short)
            .flat_map(|r| (0..short).map(move |k| Guide::dot(short, [r as f64, k as f64])))
            .collect();
        let far = |a: [f64; 2], b: [f64; 2]| (a[0] - b[0]).hypot(a[1] - b[1]);
        for d in &dots {
            assert_eq!(g.snap(*d), *d);
        }
        for i in 0..400 {
            let at = [(i % 20) as f64 * 0.61, (i / 20) as f64 * 0.61];
            let got = g.snap(at);
            assert!(dots.contains(&got));
            // the nearest dot of the nearest ring: no dot of that ring is nearer
            let ring = |d: [f64; 2]| far(d, [CENTRE; 2]).round();
            let best = dots.iter().filter(|d| ring(**d) == ring(got)).map(|d| far(*d, at));
            assert!(far(got, at) <= best.fold(f64::MAX, f64::min) + 1e-9);
        }
    }
}
