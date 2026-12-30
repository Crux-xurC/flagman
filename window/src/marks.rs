//! Names in a written SVG (docs/ui.md#names). cairo writes shapes without ids, and text as
//! outlines. So while an SVG is written, a small square of one colour is drawn where an
//! object begins, ends, or has words; afterwards each square's line becomes a `<g id>`, its
//! end or a `<text>`. On the window nothing of this happens: words are drawn as words.
//!
//! In an object's group the colours are the group's, so that whoever changes the picture
//! (tezcatl's `activity.json`) changes them there: `fill` and `stroke` of a node or an arrow.
use std::cell::RefCell;
use std::collections::HashSet;

use gtk::cairo::{Context, SolidPattern};

type Rgb = (f64, f64, f64);

enum Mark {
    Open { id: String, fill: Rgb, stroke: Rgb },
    Close,
    /// the next shape has a name of its own
    Name(String),
    Words(Words),
}

struct Words {
    id: String,
    text: String,
    /// the middle of its line
    at: (f64, f64),
    font: String,
    bold: bool,
    size: f64,
    color: Rgb,
    halo: Option<Rgb>,
}

thread_local!(static MARKS: RefCell<Option<Vec<Mark>>> = const { RefCell::new(None) });

/// The square's colour, and as cairo writes it.
const SQUARE: Rgb = (1.0, 0.0, 1.0);

fn put(cr: &Context, mark: impl FnOnce() -> Mark) {
    MARKS.with_borrow_mut(|marks| {
        let Some(marks) = marks else { return };
        marks.push(mark());
        let _ = cr.save();
        cr.identity_matrix();
        cr.new_path();
        cr.set_source_rgb(SQUARE.0, SQUARE.1, SQUARE.2);
        cr.rectangle(0.0, 0.0, 1.0, 1.0);
        let _ = cr.fill();
        let _ = cr.restore();
    });
}

/// An object begins: what is drawn until `close` is in its group.
pub fn open(cr: &Context, id: &str, fill: Rgb, stroke: Rgb) {
    put(cr, || Mark::Open { id: id.into(), fill, stroke });
}

pub fn close(cr: &Context) {
    put(cr, || Mark::Close);
}

/// The next shape is this one.
pub fn name(cr: &Context, id: &str) {
    put(cr, || Mark::Name(id.into()));
}

/// A line of text at the pen's point and in its colour, as `text_width` set the font.
/// With a halo it has a rim of that colour, 2 wide.
pub fn words(cr: &Context, id: &str, text: &str, (font, bold): (&str, bool), halo: Option<Rgb>) {
    let writing = MARKS.with_borrow(Option::is_some);
    let Ok((x, y)) = cr.current_point() else { return };
    if !writing {
        if let Some((r, g, b)) = halo {
            let _ = cr.save();
            cr.set_line_join(gtk::cairo::LineJoin::Round); // else the outline has spikes
            cr.text_path(text);
            cr.set_source_rgb(r, g, b);
            cr.set_line_width(4.0);
            let _ = cr.stroke();
            let _ = cr.restore();
            cr.move_to(x, y);
        }
        let _ = cr.show_text(text);
        return;
    }
    let half = cr.text_extents(text).map_or(0.0, |e| e.x_advance()) / 2.0;
    let color = SolidPattern::try_from(cr.source()).and_then(|p| p.rgba().map_err(|_| cr.source()));
    let (r, g, b, _) = color.unwrap_or((1.0, 1.0, 1.0, 1.0));
    put(cr, || {
        Mark::Words(Words {
            id: id.into(),
            text: text.into(),
            at: cr.user_to_device(x + half, y),
            font: font.into(),
            bold,
            size: cr.font_matrix().yy(),
            color: (r, g, b),
            halo,
        })
    });
}

/// Draw with marks, and what they were.
pub struct Marked(Vec<Mark>);

pub fn during(draw: impl FnOnce()) -> Marked {
    MARKS.set(Some(Vec::new()));
    draw();
    Marked(MARKS.take().unwrap_or_default())
}

impl Marked {
    /// The SVG that cairo wrote, with the names in it.
    pub fn name(self, svg: &str) -> Result<String, String> {
        let mut out = String::with_capacity(svg.len());
        let mut marks = self.0.into_iter();
        let mut taken = HashSet::new();
        // an id is there once; an arrow of an old map may have none, nor have its parts
        let mut id = |id: &str| if !id.is_empty() && !id.starts_with('.') && taken.insert(id.to_string()) { format!(" id=\"{}\"", escape(id)) } else { String::new() };
        let mut group: Option<(Rgb, Rgb)> = None;
        let mut next = None;
        for line in svg.lines() {
            if !is_square(line) {
                match group {
                    Some(colors) => out.push_str(&inside(line, colors, next.take())),
                    None => out.push_str(line),
                }
                out.push('\n');
                continue;
            }
            match marks.next().ok_or("the SVG has more marks than were drawn")? {
                Mark::Open { id: of, fill, stroke } => {
                    out.push_str(&format!("<g{} fill=\"{}\" stroke=\"{}\">\n", id(&of), hex(fill), hex(stroke)));
                    group = Some((fill, stroke));
                }
                Mark::Close => {
                    out.push_str("</g>\n");
                    group = None;
                }
                Mark::Name(of) => next = Some(id(&of)),
                Mark::Words(w) => {
                    let rim = w.halo.map_or("stroke=\"none\"".into(), |c| {
                        format!("stroke=\"{}\" stroke-width=\"4\" stroke-linejoin=\"round\" paint-order=\"stroke\"", hex(c))
                    });
                    out.push_str(&format!(
                        "<text{} x=\"{:.2}\" y=\"{:.2}\" text-anchor=\"middle\" font-family=\"{}, monospace\" font-size=\"{}\"{} fill=\"{}\" {rim}>{}</text>\n",
                        id(&w.id),
                        w.at.0,
                        w.at.1,
                        escape(&w.font),
                        w.size,
                        if w.bold { " font-weight=\"bold\"" } else { "" },
                        hex(w.color),
                        escape(&w.text),
                    ));
                }
            }
        }
        if marks.next().is_some() {
            return Err("the SVG has fewer marks than were drawn".into());
        }
        Ok(out)
    }
}

/// One element of a group, a line as cairo writes it: a colour that is the group's is left
/// to it, no rim comes from it, and a shift is in the points (`travel` reads these alone).
fn inside(line: &str, (fill, stroke): (Rgb, Rgb), id: Option<String>) -> String {
    let Some(rest) = line.strip_prefix('<').filter(|r| !r.starts_with('/')) else { return line.into() };
    let at = rest.find([' ', '>', '/']).unwrap_or(rest.len());
    let (tag, rest) = rest.split_at(at);
    let mut rest = rest.to_string();
    let rim = attribute(&rest, "stroke").is_some();
    for (what, of) in [("fill", fill), ("stroke", stroke)] {
        if attribute(&rest, what).and_then(percent).is_some_and(|c| same(c, of)) {
            rest = without(&rest, what);
        }
    }
    if tag == "path" {
        let shift = attribute(&rest, "transform").and_then(shift_of);
        if let (Some(by), Some(d)) = (shift, attribute(&rest, "d")) {
            let moved = shifted(d, by);
            rest = without(&rest.replacen(d, &moved, 1), "transform");
        }
    }
    let none = if rim { "" } else { " stroke=\"none\"" };
    format!("<{tag}{}{none}{rest}", id.unwrap_or_default())
}

fn attribute<'a>(of: &'a str, name: &str) -> Option<&'a str> {
    of.split_once(&format!(" {name}=\""))?.1.split_once('"').map(|(v, _)| v)
}

fn without(of: &str, name: &str) -> String {
    let value = attribute(of, name).unwrap_or_default();
    of.replacen(&format!(" {name}=\"{value}\""), "", 1)
}

/// `rgb(3.9%, 5.9%, 5.1%)`
fn percent(text: &str) -> Option<Rgb> {
    let of = text.strip_prefix("rgb(")?.strip_suffix(')')?;
    let mut each = of.split(',').map(|p| p.trim().strip_suffix('%')?.parse::<f64>().ok().map(|v| v / 100.0));
    Some((each.next()??, each.next()??, each.next()??))
}

fn same(a: Rgb, b: Rgb) -> bool {
    [(a.0, b.0), (a.1, b.1), (a.2, b.2)].iter().all(|(a, b)| (a - b).abs() < 0.002)
}

/// `matrix(1, 0, 0, 1, x, y)`: nothing but a shift.
fn shift_of(matrix: &str) -> Option<(f64, f64)> {
    let of = matrix.strip_prefix("matrix(")?.strip_suffix(')')?;
    let v: Vec<f64> = of.split(',').filter_map(|n| n.trim().parse().ok()).collect();
    matches!(v[..], [1.0, 0.0, 0.0, 1.0, _, _]).then(|| (v[4], v[5]))
}

/// The points moved. cairo writes them in full, in pairs (`M x y L x y C x y x y x y Z`).
fn shifted(d: &str, (dx, dy): (f64, f64)) -> String {
    let mut across = false;
    let moved = d.split(' ').map(|word| match word.parse::<f64>() {
        Ok(v) => {
            across = !across;
            let v = v + if across { dx } else { dy };
            format!("{}", (v * 1e6).round() / 1e6)
        }
        Err(_) => word.into(),
    });
    moved.collect::<Vec<_>>().join(" ")
}

fn is_square(line: &str) -> bool {
    let here = |r: &str| {
        attribute(r, "fill").and_then(percent).is_some_and(|c| same(c, SQUARE))
            && (attribute(r, "d").is_some_and(|d| d.starts_with("M 0 0 L 1 0 L 1 1 L 0 1 Z"))
                || ["x", "y", "width", "height"].map(|a| attribute(r, a)) == [Some("0"), Some("0"), Some("1"), Some("1")])
    };
    (line.starts_with("<path ") || line.starts_with("<rect ")) && here(line)
}

fn hex((r, g, b): Rgb) -> String {
    let [r, g, b] = [r, g, b].map(|v| (v * 255.0).round() as u8);
    format!("#{r:02x}{g:02x}{b:02x}")
}

fn escape(text: &str) -> String {
    text.replace('&', "&amp;").replace('<', "&lt;").replace('>', "&gt;").replace('"', "&quot;")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_shift_goes_into_the_points_and_the_groups_colours_out() {
        let group = ((0.5, 0.5, 0.5), (0.0, 0.0, 1.0));
        let line = r#"<path fill="none" stroke-width="1.4" stroke="rgb(0%, 0%, 100%)" d="M 1 2 C 1 2 3 4 5.5 6 Z M 1 2 " transform="matrix(1, 0, 0, 1, 10, -1)"/>"#;
        assert_eq!(inside(line, group, Some(" id=\"f1.line\"".into())), r#"<path id="f1.line" fill="none" stroke-width="1.4" d="M 11 1 C 11 1 13 3 15.5 5 Z M 11 1 "/>"#);
        // what is only filled gets no rim from the group; another colour stays
        assert_eq!(inside(r#"<path fill="rgb(50%, 50%, 50%)" d="M 0 0 "/>"#, group, None), r#"<path stroke="none" d="M 0 0 "/>"#);
        assert_eq!(inside(r#"<path fill="rgb(90%, 50%, 50%)" d="M 0 0 "/>"#, group, None), r#"<path stroke="none" fill="rgb(90%, 50%, 50%)" d="M 0 0 "/>"#);
        assert_eq!(inside("</g>", group, None), "</g>");
    }
}
