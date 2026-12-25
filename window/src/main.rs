//! flagman window — skeleton + the map pane's static draw (option A, one GTK4 window).
//!
//! The five panes of docs/ui.md laid out by the skin's split tree:
//!
//!   outer (h, 3:2) = [ left | right ]
//!     left  (v, 3:2) = [ map | bottom ]
//!       bottom (h, 2:1) = [ table | dictionary ]
//!     right (v, 1:4) = [ command | palette ]
//!
//! The map pane draws a fixed `def` (window/examples/orders.def.json, or the
//! file in $FLAGMAN_DEF): the grid, containment regions, directed arcs with
//! ticks, and the node glyphs (circle + id, label beside). The nodes and arcs
//! are drawn with cairo — not librsvg — so the pane can hit-test and, next,
//! drag them (docs/ui.md#map-interaction). The other four panes are tagged
//! placeholders; their hub-defined content is wired later.

use std::collections::HashSet;
use std::f64::consts::PI;
use std::rc::Rc;

use gtk::cairo::{Context, FontSlant, FontWeight};
use gtk::prelude::*;
use gtk::{
    glib, Application, ApplicationWindow, Box as GtkBox, CssProvider, DrawingArea, Label,
    Orientation, Paned,
};

const APP_ID: &str = "org.flagman.Window";
const MARGIN: f64 = 36.0;
const NODE_R: f64 = 16.0;

// The map's text font, reused from the system (fc-list: "Senobi Gothic Mono").
// Overridable at launch with $FLAGMAN_FONT. The whole UI uses it via CSS below.
const FONT: &str = "Senobi Gothic Mono";

const CSS: &str = "
window            { font-family: \"Senobi Gothic Mono\"; background-color: #0a100d; }
.pane             { background-color: #0e1512; border: 1px solid #1f362b;
                    border-radius: 10px; margin: 3px; }
.tag              { padding: 6px 10px; background-color: #0c120f;
                    border-bottom: 1px solid #1f362b; }
.body             { background-color: #0a0f0d; }
paned > separator { background-color: #16241d; min-width: 3px; min-height: 3px; }
";

const EMBEDDED_DEF: &str = include_str!("../examples/orders.def.json");

// --- the map def (a subset of docs/ui.md's map pane definition) -------------

#[derive(serde::Deserialize)]
struct Envelope {
    def: Def,
}

#[derive(serde::Deserialize)]
struct Def {
    #[serde(default)]
    #[allow(dead_code)]
    lattice: String,
    cell: [f64; 2],
    nodes: Vec<Node>,
    #[serde(default)]
    arcs: Vec<ArcDef>,
}

#[derive(serde::Deserialize)]
struct Node {
    id: String,
    at: [f64; 2],
    #[serde(default = "grey")]
    color: String,
    #[serde(default)]
    label: Option<String>,
    #[serde(default)]
    within: Option<String>,
}

#[derive(serde::Deserialize)]
struct ArcDef {
    from: String,
    to: String,
    #[serde(default = "yes")]
    head: bool,
    #[serde(default)]
    dash: bool,
}

fn grey() -> String {
    "grey".into()
}
fn yes() -> bool {
    true
}

struct Scene {
    def: Def,
    font: String,
}

impl Scene {
    /// The pixel centre of a node, from its lattice coordinate.
    fn center(&self, id: &str) -> Option<(f64, f64)> {
        self.def.nodes.iter().find(|n| n.id == id).map(|n| {
            (
                MARGIN + n.at[0] * self.def.cell[0],
                MARGIN + n.at[1] * self.def.cell[1],
            )
        })
    }

    /// Ids that some node names in `within` — the containers.
    fn parents(&self) -> HashSet<String> {
        self.def.nodes.iter().filter_map(|n| n.within.clone()).collect()
    }

    fn children_of(&self, p: &str) -> Vec<&Node> {
        self.def
            .nodes
            .iter()
            .filter(|n| n.within.as_deref() == Some(p))
            .collect()
    }
}

fn rgb(color: &str) -> (f64, f64, f64) {
    let (r, g, b) = match color {
        "blue" => (78, 168, 255),
        "green" => (87, 217, 139),
        "amber" => (227, 178, 74),
        _ => (138, 168, 154), // grey
    };
    (r as f64 / 255.0, g as f64 / 255.0, b as f64 / 255.0)
}

// --- drawing ----------------------------------------------------------------

fn draw(scene: &Scene, cr: &Context, w: i32, h: i32) {
    let (w, h) = (w as f64, h as f64);

    // background + grid
    cr.set_source_rgb(0.039, 0.059, 0.051);
    let _ = cr.paint();
    cr.set_source_rgb(0.078, 0.125, 0.106);
    cr.set_line_width(1.0);
    let (cw, ch) = (scene.def.cell[0].max(8.0), scene.def.cell[1].max(8.0));
    let mut x = MARGIN % cw;
    while x < w {
        cr.move_to(x + 0.5, 0.0);
        cr.line_to(x + 0.5, h);
        x += cw;
    }
    let mut y = MARGIN % ch;
    while y < h {
        cr.move_to(0.0, y + 0.5);
        cr.line_to(w, y + 0.5);
        y += ch;
    }
    let _ = cr.stroke();

    // containment regions (a parent shown as a shaded box around its children)
    let parents = scene.parents();
    for p in &parents {
        let kids = scene.children_of(p);
        if kids.is_empty() {
            continue;
        }
        let centers: Vec<(f64, f64)> =
            kids.iter().filter_map(|n| scene.center(&n.id)).collect();
        if centers.is_empty() {
            continue;
        }
        let pad = NODE_R + 18.0;
        let x0 = centers.iter().map(|c| c.0).fold(f64::INFINITY, f64::min) - pad;
        let y0 = centers.iter().map(|c| c.1).fold(f64::INFINITY, f64::min) - pad;
        let x1 = centers.iter().map(|c| c.0).fold(f64::NEG_INFINITY, f64::max) + pad;
        let y1 = centers.iter().map(|c| c.1).fold(f64::NEG_INFINITY, f64::max) + pad;
        cr.rectangle(x0, y0, x1 - x0, y1 - y0);
        cr.set_source_rgba(0.067, 0.137, 0.102, 1.0);
        let _ = cr.fill_preserve();
        cr.set_source_rgb(0.141, 0.290, 0.216);
        cr.set_line_width(1.0);
        cr.set_dash(&[2.0, 4.0], 0.0);
        let _ = cr.stroke();
        cr.set_dash(&[], 0.0);
        cr.select_font_face(&scene.font, FontSlant::Normal, FontWeight::Normal);
        cr.set_font_size(11.0);
        cr.set_source_rgb(0.34, 0.85, 0.55);
        cr.move_to(x0 + 6.0, y0 + 14.0);
        let _ = cr.show_text(p);
    }

    // arcs
    for a in &scene.def.arcs {
        if let (Some(from), Some(to)) = (scene.center(&a.from), scene.center(&a.to)) {
            draw_arc(cr, from, to, a.head, a.dash, scene.def.cell[0].max(16.0));
        }
    }

    // nodes (a container is drawn as its region above, not as a circle)
    for n in &scene.def.nodes {
        if parents.contains(&n.id) {
            continue;
        }
        if let Some(c) = scene.center(&n.id) {
            draw_node(cr, c, &n.color, &n.id, n.label.as_deref(), &scene.font);
        }
    }
}

fn draw_arc(cr: &Context, (x1, y1): (f64, f64), (x2, y2): (f64, f64), head: bool, dash: bool, cell: f64) {
    let (dx, dy) = (x2 - x1, y2 - y1);
    let len = (dx * dx + dy * dy).sqrt();
    if len < 1.0 {
        return;
    }
    let (ux, uy) = (dx / len, dy / len);
    let tip = if head { 6.0 } else { 0.0 };
    let (sx, sy) = (x1 + ux * NODE_R, y1 + uy * NODE_R);
    let (ex, ey) = (x2 - ux * (NODE_R + tip), y2 - uy * (NODE_R + tip));

    cr.set_source_rgb(0.541, 0.659, 0.604); // grey line
    cr.set_line_width(1.4);
    if dash {
        cr.set_dash(&[5.0, 4.0], 0.0);
    }
    cr.move_to(sx, sy);
    cr.line_to(ex, ey);
    let _ = cr.stroke();
    cr.set_dash(&[], 0.0);

    // ticks: one per cell crossed, a short perpendicular mark
    let (px, py) = (-uy, ux);
    let mut d = cell;
    while d < len - NODE_R {
        if d > NODE_R {
            let (tx, ty) = (x1 + ux * d, y1 + uy * d);
            cr.move_to(tx - px * 3.0, ty - py * 3.0);
            cr.line_to(tx + px * 3.0, ty + py * 3.0);
            let _ = cr.stroke();
        }
        d += cell;
    }

    // arrowhead
    if head {
        let (bx, by) = (ex - ux * 7.0, ey - uy * 7.0);
        cr.move_to(ex, ey);
        cr.line_to(bx + px * 4.0, by + py * 4.0);
        cr.line_to(bx - px * 4.0, by - py * 4.0);
        cr.close_path();
        let _ = cr.fill();
    }
}

fn draw_node(cr: &Context, (cx, cy): (f64, f64), color: &str, id: &str, label: Option<&str>, font: &str) {
    let (r, g, b) = rgb(color);
    cr.arc(cx, cy, NODE_R, 0.0, 2.0 * PI);
    cr.set_source_rgb(r, g, b);
    let _ = cr.fill();

    // id, centred, in dark ink over the fill
    cr.select_font_face(font, FontSlant::Normal, FontWeight::Bold);
    cr.set_font_size(11.0);
    cr.set_source_rgb(0.027, 0.063, 0.047);
    center_text(cr, id, cx, cy + 4.0);

    // label beside/under the glyph
    if let Some(lbl) = label {
        cr.select_font_face(font, FontSlant::Normal, FontWeight::Normal);
        cr.set_font_size(11.0);
        cr.set_source_rgb(0.812, 0.914, 0.859);
        center_text(cr, lbl, cx, cy + NODE_R + 14.0);
    }
}

/// Draw `s` horizontally centred on `cx`, baseline at `y`.
fn center_text(cr: &Context, s: &str, cx: f64, y: f64) {
    let w = cr.text_extents(s).map(|e| e.width()).unwrap_or(0.0);
    cr.move_to(cx - w / 2.0, y);
    let _ = cr.show_text(s);
}

// --- panes & layout ----------------------------------------------------------

fn tag(name: &str, coord: &str, kind: &str) -> Label {
    let l = Label::new(None);
    l.add_css_class("tag");
    l.set_xalign(0.0);
    l.set_markup(&format!(
        "<span foreground='#57d98b' weight='bold'>{name}</span>  \
         <span foreground='#e3b24a'>{coord}</span>   \
         <span foreground='#6f8f80' size='small'>{kind}</span>"
    ));
    l
}

/// A placeholder pane: just a tag over an empty body.
fn pane(name: &str, coord: &str, kind: &str) -> GtkBox {
    let b = GtkBox::new(Orientation::Vertical, 0);
    b.add_css_class("pane");
    b.set_hexpand(true);
    b.set_vexpand(true);
    b.append(&tag(name, coord, kind));
    let body = GtkBox::new(Orientation::Vertical, 0);
    body.add_css_class("body");
    body.set_hexpand(true);
    body.set_vexpand(true);
    b.append(&body);
    b
}

/// The map pane: a tag over a cairo DrawingArea drawing the scene.
fn map_pane(scene: Rc<Scene>) -> GtkBox {
    let b = GtkBox::new(Orientation::Vertical, 0);
    b.add_css_class("pane");
    b.set_hexpand(true);
    b.set_vexpand(true);
    b.append(&tag("map", "1.1.1", "declarative · SVG + grid"));

    let area = DrawingArea::new();
    area.add_css_class("body");
    area.set_hexpand(true);
    area.set_vexpand(true);
    area.set_draw_func(move |_, cr, w, h| draw(&scene, cr, w, h));
    b.append(&area);
    b
}

fn split(
    orientation: Orientation,
    start: &impl IsA<gtk::Widget>,
    end: &impl IsA<gtk::Widget>,
    position: i32,
) -> Paned {
    let p = Paned::new(orientation);
    p.set_start_child(Some(start));
    p.set_end_child(Some(end));
    p.set_resize_start_child(true);
    p.set_resize_end_child(true);
    p.set_shrink_start_child(false);
    p.set_shrink_end_child(false);
    p.set_position(position);
    p
}

fn load_css() {
    let provider = CssProvider::new();
    provider.load_from_string(CSS);
    if let Some(display) = gtk::gdk::Display::default() {
        gtk::style_context_add_provider_for_display(
            &display,
            &provider,
            gtk::STYLE_PROVIDER_PRIORITY_APPLICATION,
        );
    }
}

fn load_scene() -> Scene {
    let src = std::env::var("FLAGMAN_DEF")
        .ok()
        .and_then(|p| std::fs::read_to_string(p).ok())
        .unwrap_or_else(|| EMBEDDED_DEF.to_string());
    let font = std::env::var("FLAGMAN_FONT").unwrap_or_else(|_| FONT.to_string());
    match serde_json::from_str::<Envelope>(&src) {
        Ok(env) => Scene { def: env.def, font },
        Err(e) => {
            eprintln!("flagman-window: bad map def: {e}");
            std::process::exit(2);
        }
    }
}

fn build_ui(app: &Application) {
    let scene = Rc::new(load_scene());

    let map = map_pane(scene);
    let table = pane("table", "1.2.1", "terminal · VisiData / tmux");
    let dictionary = pane("dictionary", "1.2.2", "declarative");
    let command = pane("command", "2.1.1", "declarative · commandlet");
    let palette = pane("palette", "2.2.1", "declarative · dialogue swaps in");

    // Initial divider positions: default-size fractions of the skin ratios.
    let bottom = split(Orientation::Horizontal, &table, &dictionary, 500); // 2:1
    let left = split(Orientation::Vertical, &map, &bottom, 470); // 3:2
    let right = split(Orientation::Vertical, &command, &palette, 150); // 1:4
    let outer = split(Orientation::Horizontal, &left, &right, 760); // 3:2

    let window = ApplicationWindow::builder()
        .application(app)
        .title("flagman")
        .default_width(1280)
        .default_height(820)
        .child(&outer)
        .build();

    window.present();
}

fn main() -> glib::ExitCode {
    let app = Application::builder().application_id(APP_ID).build();
    app.connect_startup(|_| load_css());
    app.connect_activate(build_ui);
    app.run()
}
