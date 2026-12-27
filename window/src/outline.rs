//! What a node's line goes round: the circle, or in `text` the least rectangle that
//! holds its words (docs/ptopmap.md#d-candidates). All that must know how far a node
//! reaches asks here: where an arrow comes out, what a click hits, the ring around it.

use crate::{text_width, wrap, LINE, NODE_R};
use gtk::cairo::Context;
use std::f64::consts::TAU;

/// Between the words and the line, across and down (both sides together).
const PAD: [f64; 2] = [14.0, 8.0];
/// The narrowest: the line needs room for its head.
const NARROW: f64 = 28.0;
/// Half the gap in the top side, where the line begins and ends.
const GAP: f64 = 6.0;

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Outline {
    Circle,
    /// half of its width and height
    Box([f64; 2]),
}

/// The least rectangle for these words, broken into lines as elsewhere.
pub fn text_size(cr: &Context, font: &str, words: &str) -> [f64; 2] {
    let lines = wrap(cr, font, words, true);
    let widest = lines.iter().map(|l| text_width(cr, font, l, true)).fold(0.0, f64::max);
    [(widest + PAD[0]).max(NARROW).ceil(), LINE * lines.len() as f64 + PAD[1]]
}

impl Outline {
    pub fn of_size([w, h]: [f64; 2]) -> Outline {
        Outline::Box([w / 2.0, h / 2.0])
    }

    /// How far it goes from its centre, across and down.
    pub fn half(self) -> [f64; 2] {
        match self {
            Outline::Circle => [NODE_R; 2],
            Outline::Box(half) => half,
        }
    }

    /// Is the point, told from the centre, outside, by `gap` at least?
    pub fn clear(self, (x, y): (f64, f64), gap: f64) -> bool {
        match self {
            Outline::Circle => x.hypot(y) >= NODE_R + gap,
            Outline::Box([w, h]) => x.abs() >= w + gap || y.abs() >= h + gap,
        }
    }

    /// From the centre to the line, that way (a unit vector).
    pub fn reach(self, (ux, uy): (f64, f64)) -> f64 {
        match self {
            Outline::Circle => NODE_R,
            Outline::Box([w, h]) => (w / ux.abs().max(1e-9)).min(h / uy.abs().max(1e-9)),
        }
    }

    /// Lay the closed line on `cr`, `more` outside it.
    pub fn trace(self, cr: &Context, (x, y): (f64, f64), more: f64) {
        match self {
            Outline::Circle => {
                cr.new_sub_path();
                cr.arc(x, y, NODE_R + more, 0.0, TAU);
            }
            Outline::Box([w, h]) => cr.rectangle(x - w - more, y - h - more, 2.0 * (w + more), 2.0 * (h + more)),
        }
    }

    /// Points on it that an arrow of others keeps away from, as from a circle's centre.
    pub fn stones(self, (x, y): (f64, f64)) -> Vec<(f64, f64)> {
        let along = |half: f64| {
            let far = (half - NODE_R).max(0.0);
            let n = (far / NODE_R).ceil() as i32;
            (-n..=n).map(move |i| if n == 0 { 0.0 } else { far * i as f64 / n as f64 })
        };
        let [w, h] = self.half();
        along(w).flat_map(|dx| along(h).map(move |dy| (x + dx, y + dy))).collect()
    }

    /// The box as an identity arrow: once round from the top and back, and its head's
    /// point and where that comes from.
    pub fn round([w, h]: [f64; 2], (x, y): (f64, f64)) -> ([(f64, f64); 6], [(f64, f64); 2]) {
        let line = [(x + GAP, y - h), (x + w, y - h), (x + w, y + h), (x - w, y + h), (x - w, y - h), (x - GAP, y - h)];
        (line, [(x + 1.0, y - h), (x - GAP, y - h)])
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_rectangle_is_the_least_that_holds_the_words() {
        let cr = crate::measure().unwrap();
        let size = |t: &str| text_size(&cr, "monospace", t);
        assert_eq!(size("a"), [NARROW, LINE + PAD[1]]);
        let (one, two) = (size("a name of some length"), size("a name of some length, and then the rest of it, in lines"));
        let width = text_width(&cr, "monospace", "a name of some length", true);
        assert!(one[0] >= width + PAD[0] && one[0] < width + PAD[0] + 1.0);
        assert!(one[1] == LINE + PAD[1] && two[1] >= 2.0 * LINE + PAD[1]);
    }

    #[test]
    fn a_line_ends_at_the_side_it_meets() {
        let b = Outline::of_size([100.0, 24.0]);
        assert_eq!((b.reach((1.0, 0.0)), b.reach((0.0, -1.0))), (50.0, 12.0));
        assert!(!b.clear((49.0, 11.0), 0.0) && b.clear((49.0, 13.0), 0.0) && !b.clear((0.0, 13.0), 6.0));
        // an arrow of others is kept off its ends, not only off its middle
        let stones = b.stones((0.0, 0.0));
        assert_eq!((stones[0], stones.len()), ((-34.0, 0.0), 7));
        assert_eq!(Outline::Circle.stones((3.0, 4.0)), [(3.0, 4.0)]);
    }
}
