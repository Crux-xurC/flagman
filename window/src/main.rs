//! flagman window — the five panes, the map's draw, and its select-then-verb
//! interaction (option A, one GTK4 window; docs/ui.md).
//!
//! Layout by the skin's split tree:
//!   outer (h, 3:2) = [ left | right ]
//!     left  (v, 3:2) = [ map | bottom ]
//!       bottom (h, 2:1) = [ table | dictionary ]
//!     right (v, 1:4) = [ command | palette ]
//!
//! The map draws from the hub's `def` when $FLAGMAN_HUB names its socket, else
//! from the canonical store (`<map>.nodes.jsonl` + `<map>.map.json`; defaults
//! window/examples/orders.*, overridable with $FLAGMAN_NODES / $FLAGMAN_MAP).
//! Interaction (docs/ui.md#d-map-interaction): click selects a node; with one
//! selected, `m` moves it (drag; click/Enter commit, Esc cancels) and `c` snaps
//! it to the nearest lattice point. select / node.move go to the hub (else the
//! log). The table pane is VisiData under tmux on the same node file.

use std::cell::RefCell;
use std::collections::{HashMap, HashSet};
use std::f64::consts::{FRAC_PI_2, PI, TAU};
use std::io::{BufRead, BufReader, Write};
use std::os::unix::net::UnixStream;
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::rc::Rc;

use gtk::cairo::{Context, FontSlant, FontWeight};
use gtk::prelude::*;
use gtk::{
    glib, Application, ApplicationWindow, Box as GtkBox, CssProvider, DrawingArea, Label,
    Orientation, Paned,
};
use serde_json::json;
use vte::prelude::*;

mod place;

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

const EMBEDDED_MAP: &str = include_str!("../examples/orders.map.json");
const EMBEDDED_NODES: &str = include_str!("../examples/orders.nodes.jsonl");
const EMBEDDED_VD: &str = include_str!("../visidata/flagman_vd.py");
const EMBEDDED_COMMANDS: &str = include_str!("../commands.json");

// --- the canonical store (docs/ui.md's map def, split for editing) ----------

#[derive(serde::Deserialize)]
struct MapConfig {
    #[serde(default = "unnamed")]
    name: String,
    #[serde(default)]
    #[allow(dead_code)]
    lattice: String,
    cell: [f64; 2],
    #[serde(default)]
    arcs: Vec<ArcDef>,
}

#[derive(serde::Deserialize)]
struct Node {
    id: String,
    /// The seed lattice coordinate. Absent → `place` computes one (not stored).
    #[serde(default)]
    at: Option<[f64; 2]>,
    #[serde(default = "grey")]
    color: String,
    #[serde(default)]
    label: Option<String>,
    #[serde(default)]
    within: Option<String>,
}

#[derive(serde::Deserialize, serde::Serialize)]
struct ArcDef {
    from: String,
    to: String,
    #[serde(default = "yes")]
    head: bool,
    #[serde(default)]
    dash: bool,
}

/// One entry of the command catalog (`commands.json`): the dropdown lists these
/// and sends a `run`, or runs a `local` verb in the window (e.g. `reflect`).
/// (Named `Cmd` to avoid `std::process::Command`.)
#[derive(serde::Deserialize, Clone)]
struct Cmd {
    verb: String,
    label: String,
    #[serde(default)]
    args: Option<serde_json::Value>,
    #[serde(default)]
    local: bool,
}

/// The hub's `{ "pane":"map", "def": {...}, ... }` message (docs/ui.md). The
/// def carries the map config and the node rows together.
#[derive(serde::Deserialize)]
struct HubEnvelope {
    def: HubDef,
}

#[derive(serde::Deserialize)]
struct HubDef {
    #[serde(flatten)]
    cfg: MapConfig,
    #[serde(default)]
    nodes: Vec<Node>,
}

fn unnamed() -> String {
    "map".into()
}
fn grey() -> String {
    "grey".into()
}
fn yes() -> bool {
    true
}

/// The window's live state: the map, the computed placement, what is selected,
/// a move in progress, and the hub to report to.
struct Ui {
    cfg: MapConfig,
    nodes: Vec<Node>,
    /// Positions `place` computed for nodes without an `at` (lattice coords).
    placed: HashMap<String, [f64; 2]>,
    font: String,
    hub: Option<UnixStream>,
    selected: Option<String>,
    /// while moving the selected node: its original `at`, to restore on Esc.
    moving: Option<Option<[f64; 2]>>,
    /// view transform: a pixel pan and a zoom (screen = world * zoom + pan).
    pan: (f64, f64),
    zoom: f64,
    /// the last pointer position, in screen pixels (zoom centres on it).
    pointer: (f64, f64),
    /// the pan at the start of a middle-button drag.
    drag_pan: Option<(f64, f64)>,
}

impl Ui {
    fn new(cfg: MapConfig, nodes: Vec<Node>, font: String, hub: Option<UnixStream>) -> Ui {
        let mut ui = Ui {
            cfg,
            nodes,
            placed: HashMap::new(),
            font,
            hub,
            selected: None,
            moving: None,
            pan: (0.0, 0.0),
            zoom: 1.0,
            pointer: (0.0, 0.0),
            drag_pan: None,
        };
        ui.recompute_layout();
        ui
    }

    /// Screen pixel → world pixel (undo the view transform).
    fn to_world(&self, x: f64, y: f64) -> (f64, f64) {
        ((x - self.pan.0) / self.zoom, (y - self.pan.1) / self.zoom)
    }

    /// Fill in a position for every node without an `at` (docs: computed, not
    /// stored). Called after the model changes.
    fn recompute_layout(&mut self) {
        // The concentric guide seats every node on the rings (its grid `at` is
        // not a concentric coordinate), filling `short` dots per ring outward.
        if self.is_concentric() {
            let short = self.short();
            self.placed = self
                .nodes
                .iter()
                .enumerate()
                .map(|(i, n)| (n.id.clone(), [(1 + i / short) as f64, (i % short) as f64]))
                .collect();
            return;
        }

        let ids: Vec<String> = self.nodes.iter().map(|n| n.id.clone()).collect();
        let within: HashMap<String, String> = self
            .nodes
            .iter()
            .filter_map(|n| n.within.clone().map(|p| (n.id.clone(), p)))
            .collect();
        let arcs: Vec<(String, String)> =
            self.cfg.arcs.iter().map(|a| (a.from.clone(), a.to.clone())).collect();
        let fixed: HashMap<String, (f64, f64)> = self
            .nodes
            .iter()
            .filter_map(|n| n.at.map(|a| (n.id.clone(), (a[0], a[1]))))
            .collect();
        self.placed = place::place(&ids, &within, &arcs, &fixed)
            .into_iter()
            .map(|(k, (c, r))| (k, [c, r]))
            .collect();
    }

    fn is_concentric(&self) -> bool {
        self.cfg.lattice == "concentric"
    }

    /// The short-side count: the objects could line up straight, plus a cell of
    /// margin each end. The concentric guide is this many rings, with this many
    /// dots on each (decided with taro).
    fn short(&self) -> usize {
        self.nodes.len() + 2
    }

    fn ring_spacing(&self) -> f64 {
        self.cfg.cell[1].max(8.0)
    }

    /// The concentric guide's centre, placed so its outermost ring clears the
    /// top-left margin.
    fn concentric_center(&self) -> (f64, f64) {
        let r = self.short() as f64 * self.ring_spacing();
        (MARGIN + r, MARGIN + r)
    }

    /// A node's effective lattice coordinate. On the concentric guide the
    /// coordinate is `[ring, angle-index]` and always computed; on the grid it
    /// is `[col, row]`, the node's own `at` or what `place` gave it.
    fn eff_at(&self, id: &str) -> Option<[f64; 2]> {
        let n = self.nodes.iter().find(|n| n.id == id)?;
        if self.is_concentric() {
            self.placed.get(id).copied()
        } else {
            n.at.or_else(|| self.placed.get(id).copied())
        }
    }

    fn center(&self, id: &str) -> Option<(f64, f64)> {
        self.eff_at(id).map(|at| self.at_px(at))
    }

    fn at_px(&self, at: [f64; 2]) -> (f64, f64) {
        if self.is_concentric() {
            let (cx, cy) = self.concentric_center();
            let s = self.ring_spacing();
            let a = TAU * at[1] / self.short() as f64 - FRAC_PI_2;
            (cx + at[0] * s * a.cos(), cy + at[0] * s * a.sin())
        } else {
            (MARGIN + at[0] * self.cfg.cell[0], MARGIN + at[1] * self.cfg.cell[1])
        }
    }

    /// The lattice coordinate a pixel point falls on (the inverse of `at_px`).
    fn px_at(&self, x: f64, y: f64) -> [f64; 2] {
        [(x - MARGIN) / self.cfg.cell[0], (y - MARGIN) / self.cfg.cell[1]]
    }

    fn parents(&self) -> HashSet<String> {
        self.nodes.iter().filter_map(|n| n.within.clone()).collect()
    }

    fn children_of(&self, p: &str) -> Vec<&Node> {
        self.nodes.iter().filter(|n| n.within.as_deref() == Some(p)).collect()
    }

    /// The leaf node under a pixel point (containers, drawn as regions, are not
    /// hit here).
    fn hit(&self, x: f64, y: f64) -> Option<String> {
        let parents = self.parents();
        self.nodes.iter().rev().find_map(|n| {
            if parents.contains(&n.id) {
                return None;
            }
            let (cx, cy) = self.center(&n.id)?;
            ((cx - x).hypot(cy - y) <= NODE_R).then(|| n.id.clone())
        })
    }

    fn set_at(&mut self, id: &str, at: [f64; 2]) {
        self.set_at_field(id, Some(at));
    }

    /// Set a node's raw `at` field (`None` = let `place` position it again).
    fn set_at_field(&mut self, id: &str, at: Option<[f64; 2]>) {
        if let Some(n) = self.nodes.iter_mut().find(|n| n.id == id) {
            n.at = at;
        }
    }

    fn at_field(&self, id: &str) -> Option<[f64; 2]> {
        self.nodes.iter().find(|n| n.id == id).and_then(|n| n.at)
    }

    fn at_of(&self, id: &str) -> Option<[f64; 2]> {
        self.eff_at(id)
    }

    /// Send an event to the hub if connected, else to the log.
    fn emit(&self, value: serde_json::Value) {
        let line = format!("{value}\n");
        if let Some(stream) = self.hub.as_ref() {
            let mut w: &UnixStream = stream;
            let _ = w.write_all(line.as_bytes());
        } else {
            eprint!("flagman-window: event {line}");
        }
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

/// Lets the pty be used between fork and exec (one thread there), as in
/// tezcatlipoca's term.rs.
struct Between(vte::Pty);
unsafe impl Send for Between {}
unsafe impl Sync for Between {}
impl Between {
    fn setup(&self) {
        self.0.child_setup();
    }
}

// --- drawing ----------------------------------------------------------------

fn draw(ui: &Ui, cr: &Context, w: i32, h: i32) {
    let (w, h) = (w as f64, h as f64);

    // background fills the whole widget (screen space)
    cr.set_source_rgb(0.039, 0.059, 0.051);
    let _ = cr.paint();

    // everything else is drawn in world coordinates, under the view transform
    let _ = cr.save();
    cr.translate(ui.pan.0, ui.pan.1);
    cr.scale(ui.zoom, ui.zoom);

    // the guide: the concentric rings + dots, or the grid lines
    cr.set_source_rgb(0.078, 0.125, 0.106);
    cr.set_line_width(1.0 / ui.zoom);
    if ui.is_concentric() {
        let (cx, cy) = ui.concentric_center();
        let s = ui.ring_spacing();
        let short = ui.short();
        for ring in 1..=short {
            cr.arc(cx, cy, ring as f64 * s, 0.0, TAU);
            let _ = cr.stroke();
        }
        for ring in 1..=short {
            for k in 0..short {
                let (dx, dy) = ui.at_px([ring as f64, k as f64]);
                cr.arc(dx, dy, 2.0 / ui.zoom, 0.0, TAU);
                let _ = cr.fill();
            }
        }
    } else {
        let (cw, ch) = (ui.cfg.cell[0].max(8.0), ui.cfg.cell[1].max(8.0));
        let (wx0, wy0) = ui.to_world(0.0, 0.0);
        let (wx1, wy1) = ui.to_world(w, h);
        let mut x = MARGIN + ((wx0 - MARGIN) / cw).floor() * cw;
        while x < wx1 {
            cr.move_to(x, wy0);
            cr.line_to(x, wy1);
            x += cw;
        }
        let mut y = MARGIN + ((wy0 - MARGIN) / ch).floor() * ch;
        while y < wy1 {
            cr.move_to(wx0, y);
            cr.line_to(wx1, y);
            y += ch;
        }
        let _ = cr.stroke();
    }

    // containment regions (a parent shown as a shaded box around its children)
    let parents = ui.parents();
    for p in &parents {
        let kids = ui.children_of(p);
        let centers: Vec<(f64, f64)> = kids.iter().filter_map(|n| ui.center(&n.id)).collect();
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
        cr.select_font_face(&ui.font, FontSlant::Normal, FontWeight::Normal);
        cr.set_font_size(11.0);
        cr.set_source_rgb(0.34, 0.85, 0.55);
        cr.move_to(x0 + 6.0, y0 + 14.0);
        let _ = cr.show_text(p);
    }

    // arcs
    for a in &ui.cfg.arcs {
        if let (Some(from), Some(to)) = (ui.center(&a.from), ui.center(&a.to)) {
            draw_arc(cr, from, to, a.head, a.dash, ui.cfg.cell[0].max(16.0));
        }
    }

    // nodes (a container is drawn as its region above, not as a circle)
    for n in &ui.nodes {
        if parents.contains(&n.id) {
            continue;
        }
        let Some(c) = ui.center(&n.id) else { continue };
        let sel = ui.selected.as_deref() == Some(n.id.as_str());
        draw_node(cr, c, &n.color, &n.id, n.label.as_deref(), &ui.font, sel);
    }

    let _ = cr.restore();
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

    if head {
        let (bx, by) = (ex - ux * 7.0, ey - uy * 7.0);
        cr.move_to(ex, ey);
        cr.line_to(bx + px * 4.0, by + py * 4.0);
        cr.line_to(bx - px * 4.0, by - py * 4.0);
        cr.close_path();
        let _ = cr.fill();
    }
}

fn draw_node(cr: &Context, (cx, cy): (f64, f64), color: &str, id: &str, label: Option<&str>, font: &str, selected: bool) {
    if selected {
        cr.arc(cx, cy, NODE_R + 3.5, 0.0, 2.0 * PI);
        cr.set_source_rgb(0.890, 0.698, 0.290); // amber ring
        cr.set_line_width(2.0);
        let _ = cr.stroke();
    }

    let (r, g, b) = rgb(color);
    cr.arc(cx, cy, NODE_R, 0.0, 2.0 * PI);
    cr.set_source_rgb(r, g, b);
    let _ = cr.fill();

    cr.select_font_face(font, FontSlant::Normal, FontWeight::Bold);
    cr.set_font_size(11.0);
    cr.set_source_rgb(0.027, 0.063, 0.047);
    center_text(cr, id, cx, cy + 4.0);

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

/// The table pane: a tag over a VTE running VisiData on the node rows, under
/// tmux (docs/ui.md D-table-visidata), the same file the map draws from.
fn table_pane(nodes_path: &Path) -> GtkBox {
    let b = GtkBox::new(Orientation::Vertical, 0);
    b.add_css_class("pane");
    b.set_hexpand(true);
    b.set_vexpand(true);
    b.append(&tag("table", "1.2.1", "terminal · VisiData / tmux"));

    let term = vte::Terminal::builder()
        .hexpand(true)
        .vexpand(true)
        .scrollback_lines(10000)
        .build();
    term.set_font(Some(&gtk::pango::FontDescription::from_string(&format!(
        "{FONT} 11"
    ))));
    if let Err(e) = spawn_visidata(&term, nodes_path) {
        term.feed(format!("flagman: could not start VisiData: {e}\r\n").as_bytes());
    }
    b.append(&term);
    b
}

/// Run `tmux new-session -A -s flagman-table visidata --config <plugin> <nodes>`
/// in the terminal; the plugin reloads the sheet when the file changes.
fn spawn_visidata(term: &vte::Terminal, nodes_path: &Path) -> Result<(), String> {
    let pty = vte::Pty::new_sync(vte::PtyFlags::DEFAULT, gtk::gio::Cancellable::NONE)
        .map_err(|e| e.to_string())?;
    let between = Between(pty.clone());
    let path = nodes_path.to_string_lossy().into_owned();
    let config = resolve_vd_config().to_string_lossy().into_owned();

    let mut c = Command::new("tmux");
    c.args(["new-session", "-A", "-s", "flagman-table", "visidata", "--config", &config, &path]);
    c.env("TERM", "xterm-256color").env("COLORTERM", "truecolor");
    unsafe {
        c.pre_exec(move || {
            between.setup();
            Ok(())
        });
    }
    term.set_pty(Some(&pty));
    let pid = c.spawn().map_err(|e| e.to_string())?.id() as i32;
    term.watch_child(glib::Pid(pid));
    Ok(())
}

/// The command catalog, fetched from `$FLAGMAN_COMMANDS` or the embedded
/// `commands.json` — the list the dropdown (and later the palette) shows.
/// Kept apart from the widget so both can be reused.
fn commands() -> Vec<Cmd> {
    let src = std::env::var("FLAGMAN_COMMANDS")
        .ok()
        .and_then(|p| std::fs::read_to_string(p).ok())
        .unwrap_or_else(|| EMBEDDED_COMMANDS.to_string());
    serde_json::from_str(&src).unwrap_or_else(|e| {
        eprintln!("flagman-window: bad commands.json: {e}");
        Vec::new()
    })
}

/// Run a command: a `local` verb here (e.g. `reflect`), else `run` to the hub.
fn dispatch(ui: &Rc<RefCell<Ui>>, cmd: &Cmd) {
    if cmd.local {
        match cmd.verb.as_str() {
            "reflect" => match reflect(&mut ui.borrow_mut()) {
                Ok(p) => eprintln!("flagman-window: reflected -> {}", p.display()),
                Err(e) => eprintln!("flagman-window: reflect failed: {e}"),
            },
            other => eprintln!("flagman-window: no local verb {other}"),
        }
        return;
    }
    let mut msg = serde_json::Map::new();
    msg.insert("pane".into(), json!("button"));
    msg.insert("on".into(), json!("run"));
    msg.insert("verb".into(), json!(cmd.verb));
    if let Some(args) = &cmd.args {
        msg.insert("args".into(), args.clone());
    }
    ui.borrow().emit(serde_json::Value::Object(msg));
}

/// A reusable dropdown: a button holding a list; each item runs its callback.
fn dropdown(title: &str, items: Vec<(String, Box<dyn Fn()>)>) -> gtk::MenuButton {
    let popover = gtk::Popover::new();
    let list = GtkBox::new(Orientation::Vertical, 2);
    for (label, act) in items {
        let item = gtk::Button::with_label(&label);
        item.add_css_class("flat");
        let popover = popover.clone();
        item.connect_clicked(move |_| {
            act();
            popover.popdown();
        });
        list.append(&item);
    }
    popover.set_child(Some(&list));

    let mb = gtk::MenuButton::new();
    mb.set_label(title);
    mb.set_popover(Some(&popover));
    mb.set_valign(gtk::Align::Start);
    mb
}

/// The button pane: map-level commands as a dropdown (a compact palette) — the
/// hub runs them, or a `local` verb runs here. Per-element edits stay in the
/// table and the map (docs/ui.md#commands).
fn button_pane(ui: Rc<RefCell<Ui>>) -> GtkBox {
    let b = GtkBox::new(Orientation::Vertical, 0);
    b.add_css_class("pane");
    b.set_hexpand(true);
    b.set_vexpand(true);
    b.append(&tag("button", "2.1.1", "declarative · map commands"));

    let body = GtkBox::new(Orientation::Horizontal, 6);
    body.add_css_class("body");
    body.set_hexpand(true);
    body.set_vexpand(true);
    body.set_margin_top(8);
    body.set_margin_bottom(8);
    body.set_margin_start(8);
    body.set_margin_end(8);

    let items: Vec<(String, Box<dyn Fn()>)> = commands()
        .into_iter()
        .map(|cmd| {
            let ui = ui.clone();
            let label = cmd.label.clone();
            let act: Box<dyn Fn()> = Box::new(move || dispatch(&ui, &cmd));
            (label, act)
        })
        .collect();
    body.append(&dropdown("commands", items));

    b.append(&body);
    b
}

/// The map pane: a tag over a cairo DrawingArea that draws the scene and reads
/// the select-then-verb interaction (docs/ui.md#d-map-interaction). When a hub
/// reader is given, it also takes the hub's later `def` updates.
fn map_pane(ui: Rc<RefCell<Ui>>, reader: Option<BufReader<UnixStream>>) -> GtkBox {
    let b = GtkBox::new(Orientation::Vertical, 0);
    b.add_css_class("pane");
    b.set_hexpand(true);
    b.set_vexpand(true);
    b.append(&tag("map", "1.1.1", "declarative · SVG + grid"));

    let area = DrawingArea::new();
    area.add_css_class("body");
    area.set_hexpand(true);
    area.set_vexpand(true);
    area.set_focusable(true);

    {
        let ui = ui.clone();
        area.set_draw_func(move |_, cr, w, h| draw(&ui.borrow(), cr, w, h));
    }

    // click: commit a move in progress, else select the node under the cursor
    let click = gtk::GestureClick::new();
    click.set_button(gtk::gdk::BUTTON_PRIMARY);
    {
        let ui = ui.clone();
        let area = area.clone();
        click.connect_pressed(move |_, _, x, y| {
            area.grab_focus();
            let mut u = ui.borrow_mut();
            if u.moving.take().is_some() {
                u.recompute_layout();
                commit_move(&u);
            } else {
                let (wx, wy) = u.to_world(x, y);
                let hit = u.hit(wx, wy);
                u.selected = hit.clone();
                if let Some(id) = hit {
                    u.emit(json!({"pane": "map", "on": "select", "id": id}));
                }
            }
            drop(u);
            area.queue_draw();
        });
    }
    area.add_controller(click);

    // keys: m move, c snap-to-nearest, Enter commit, Esc cancel
    let keys = gtk::EventControllerKey::new();
    {
        let ui = ui.clone();
        let area = area.clone();
        keys.connect_key_pressed(move |_, keyval, _, _| {
            let mut u = ui.borrow_mut();
            let uni = keyval.to_unicode();
            let handled = if uni == Some('m') || uni == Some('M') {
                // moving is a grid gesture; the concentric guide seats nodes itself
                if !u.is_concentric() {
                    if let Some(id) = u.selected.clone() {
                        if u.moving.is_none() {
                            u.moving = Some(u.at_field(&id)); // remember the original at
                        }
                    }
                }
                true
            } else if uni == Some('c') || uni == Some('C') {
                if !u.is_concentric() {
                    if let Some(id) = u.selected.clone() {
                        if let Some([ax, ay]) = u.at_of(&id) {
                            u.set_at(&id, [ax.round(), ay.round()]);
                            u.moving = None;
                            u.recompute_layout();
                            commit_move(&u);
                        }
                    }
                }
                true
            } else if keyval == gtk::gdk::Key::Escape {
                if let Some(orig) = u.moving.take() {
                    if let Some(id) = u.selected.clone() {
                        u.set_at_field(&id, orig);
                        u.recompute_layout();
                    }
                }
                true
            } else if keyval == gtk::gdk::Key::Return {
                if u.moving.take().is_some() {
                    u.recompute_layout();
                    commit_move(&u);
                }
                true
            } else {
                false
            };
            drop(u);
            if handled {
                area.queue_draw();
                glib::Propagation::Stop
            } else {
                glib::Propagation::Proceed
            }
        });
    }
    area.add_controller(keys);

    // motion: while moving, the selected node follows the pointer
    let motion = gtk::EventControllerMotion::new();
    {
        let ui = ui.clone();
        let area = area.clone();
        motion.connect_motion(move |_, x, y| {
            let mut u = ui.borrow_mut();
            u.pointer = (x, y);
            if u.moving.is_some() {
                if let Some(id) = u.selected.clone() {
                    let (wx, wy) = u.to_world(x, y);
                    let at = u.px_at(wx, wy);
                    u.set_at(&id, at);
                    drop(u);
                    area.queue_draw();
                }
            }
        });
    }
    area.add_controller(motion);

    // scroll: zoom, keeping the point under the pointer fixed
    let scroll = gtk::EventControllerScroll::new(gtk::EventControllerScrollFlags::VERTICAL);
    {
        let ui = ui.clone();
        let area = area.clone();
        scroll.connect_scroll(move |_, _dx, dy| {
            let mut u = ui.borrow_mut();
            let (px, py) = u.pointer;
            let before = u.to_world(px, py);
            let factor = if dy < 0.0 { 1.1 } else { 1.0 / 1.1 };
            u.zoom = (u.zoom * factor).clamp(0.2, 5.0);
            u.pan = (px - before.0 * u.zoom, py - before.1 * u.zoom);
            drop(u);
            area.queue_draw();
            glib::Propagation::Stop
        });
    }
    area.add_controller(scroll);

    // middle-button drag: pan the view
    let drag = gtk::GestureDrag::new();
    drag.set_button(gtk::gdk::BUTTON_MIDDLE);
    {
        let ui = ui.clone();
        drag.connect_drag_begin(move |_, _, _| {
            let mut u = ui.borrow_mut();
            u.drag_pan = Some(u.pan);
        });
    }
    {
        let ui = ui.clone();
        let area = area.clone();
        drag.connect_drag_update(move |_, ox, oy| {
            let mut u = ui.borrow_mut();
            if let Some((sx, sy)) = u.drag_pan {
                u.pan = (sx + ox, sy + oy);
                drop(u);
                area.queue_draw();
            }
        });
    }
    {
        let ui = ui.clone();
        drag.connect_drag_end(move |_, _, _| {
            ui.borrow_mut().drag_pan = None;
        });
    }
    area.add_controller(drag);

    // live updates: apply each later `def` the hub pushes, and redraw
    if let Some(reader) = reader {
        listen_hub(&area, ui, reader);
    }

    b.append(&area);
    b
}

/// Take the hub's `def` updates on a reader thread and apply them on the main
/// thread (a node file changed — a map move's echo, or a VisiData edit).
fn listen_hub(area: &DrawingArea, ui: Rc<RefCell<Ui>>, mut reader: BufReader<UnixStream>) {
    let (tx, rx) = async_channel::unbounded::<String>();
    std::thread::spawn(move || {
        let mut line = String::new();
        loop {
            line.clear();
            match reader.read_line(&mut line) {
                Ok(0) | Err(_) => break,
                Ok(_) => {
                    if tx.send_blocking(std::mem::take(&mut line)).is_err() {
                        break;
                    }
                }
            }
        }
    });

    let area = area.clone();
    glib::spawn_future_local(async move {
        while let Ok(line) = rx.recv().await {
            let Ok(env) = serde_json::from_str::<HubEnvelope>(line.trim()) else {
                continue;
            };
            {
                let mut u = ui.borrow_mut();
                // don't clobber a move the user is in the middle of
                if u.moving.is_none() {
                    u.cfg = env.def.cfg;
                    u.nodes = env.def.nodes;
                    if let Some(sel) = u.selected.clone() {
                        if !u.nodes.iter().any(|n| n.id == sel) {
                            u.selected = None;
                        }
                    }
                    u.recompute_layout();
                }
            }
            area.queue_draw();
        }
    });
}

// --- reflect: snapshot the current realization as a JSON + SVG version ------

/// How many version pairs to keep (FIFO, oldest pushed out), as in tezcatl.
const KEEP_VERSIONS: usize = 8;

/// Render the current map to an SVG file (cairo's SVG surface), from the
/// identity view (not the current pan / zoom).
fn render_svg(ui: &mut Ui, path: &Path) -> Result<(), String> {
    let (w, h) = (1200.0, 900.0);
    let surface =
        gtk::cairo::SvgSurface::new(w, h, Some(path)).map_err(|e| e.to_string())?;
    let cr = Context::new(&surface).map_err(|e| e.to_string())?;
    let (pan, zoom) = (ui.pan, ui.zoom);
    ui.pan = (0.0, 0.0);
    ui.zoom = 1.0;
    draw(ui, &cr, w as i32, h as i32);
    ui.pan = pan;
    ui.zoom = zoom;
    surface.finish();
    Ok(())
}

fn versions_dir() -> PathBuf {
    let base = std::env::var_os("XDG_DATA_HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|| {
            PathBuf::from(std::env::var_os("HOME").unwrap_or_else(|| ".".into()))
                .join(".local/share")
        });
    base.join("flagman").join("versions")
}

/// The reflected JSON: the current realization — the diagram (ids + arcs, the
/// invariant) with its geometry (each node's effective `at`).
fn snapshot_json(ui: &Ui) -> String {
    let nodes: Vec<serde_json::Value> = ui
        .nodes
        .iter()
        .map(|n| {
            let mut o = serde_json::Map::new();
            o.insert("id".into(), json!(n.id));
            if let Some(at) = ui.eff_at(&n.id) {
                o.insert("at".into(), json!(at));
            }
            o.insert("color".into(), json!(n.color));
            if let Some(l) = &n.label {
                o.insert("label".into(), json!(l));
            }
            if let Some(w) = &n.within {
                o.insert("within".into(), json!(w));
            }
            serde_json::Value::Object(o)
        })
        .collect();
    let doc = json!({
        "name": ui.cfg.name,
        "lattice": ui.cfg.lattice,
        "cell": ui.cfg.cell,
        "arcs": ui.cfg.arcs,
        "nodes": nodes,
    });
    serde_json::to_string_pretty(&doc).unwrap_or_default()
}

/// Reflect: write a new `<project>+<name>.<seq>.{json,svg}` version pair, then
/// push out the oldest beyond KEEP_VERSIONS. The reflection is the identity on
/// the diagram (ids + arcs); the geometry is the current realization.
fn reflect(ui: &mut Ui) -> Result<PathBuf, String> {
    let dir = versions_dir();
    std::fs::create_dir_all(&dir).map_err(|e| e.to_string())?;
    let safe: String = ui
        .cfg
        .name
        .chars()
        .map(|c| if c.is_alphanumeric() { c } else { '_' })
        .collect();
    let base = format!("flagman+{safe}");

    let seqs = version_seqs(&dir, &base);
    let seq = seqs.last().copied().unwrap_or(0) + 1;
    let svg = dir.join(format!("{base}.{seq}.svg"));
    let jsonp = dir.join(format!("{base}.{seq}.json"));

    render_svg(ui, &svg)?;
    std::fs::write(&jsonp, snapshot_json(ui)).map_err(|e| e.to_string())?;

    // FIFO: drop the oldest pairs beyond KEEP_VERSIONS
    let mut seqs = version_seqs(&dir, &base);
    seqs.push(seq);
    seqs.sort_unstable();
    if seqs.len() > KEEP_VERSIONS {
        for old in &seqs[..seqs.len() - KEEP_VERSIONS] {
            let _ = std::fs::remove_file(dir.join(format!("{base}.{old}.svg")));
            let _ = std::fs::remove_file(dir.join(format!("{base}.{old}.json")));
        }
    }
    Ok(svg)
}

/// The existing version sequence numbers for `base`, ascending.
fn version_seqs(dir: &Path, base: &str) -> Vec<u64> {
    let mut seqs: Vec<u64> = std::fs::read_dir(dir)
        .into_iter()
        .flatten()
        .flatten()
        .filter_map(|e| {
            let name = e.file_name().into_string().ok()?;
            let rest = name.strip_prefix(base)?.strip_prefix('.')?;
            let num = rest.strip_suffix(".svg")?;
            num.parse::<u64>().ok()
        })
        .collect();
    seqs.sort_unstable();
    seqs
}

/// Report the selected node's new place to the hub.
fn commit_move(u: &Ui) {
    if let Some(id) = u.selected.clone() {
        if let Some(at) = u.at_of(&id) {
            u.emit(json!({"pane": "map", "on": "node.move", "id": id, "at": at}));
        }
    }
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

/// The map config's path: `$FLAGMAN_MAP`, else the file beside the node rows
/// (`orders.nodes.jsonl` → `orders.map.json`). The hub, which writes it,
/// computes the same path.
fn resolve_map_path(nodes_path: &Path) -> PathBuf {
    std::env::var_os("FLAGMAN_MAP").map_or_else(|| map_beside(nodes_path), PathBuf::from)
}

fn map_beside(nodes_path: &Path) -> PathBuf {
    let name = nodes_path.file_name().unwrap_or_default().to_string_lossy();
    let stem = name.strip_suffix(".jsonl").unwrap_or(&name);
    let stem = stem.strip_suffix(".nodes").unwrap_or(stem);
    nodes_path.with_file_name(format!("{stem}.map.json"))
}

/// The default node store both the window and the hub compute, so they share
/// one file without a flag: `$XDG_DATA_HOME/flagman/orders.nodes.jsonl` (else
/// `~/.local/share/...`). The committed example is only a read-only seed.
fn default_store() -> PathBuf {
    let base = std::env::var_os("XDG_DATA_HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|| {
            PathBuf::from(std::env::var_os("HOME").unwrap_or_else(|| ".".into()))
                .join(".local/share")
        });
    base.join("flagman").join("orders.nodes.jsonl")
}

/// The on-disk node rows the map and VisiData share: `$FLAGMAN_NODES`, else the
/// default store (seeded from the example, or the embedded copy, when missing),
/// so a plain run never writes the committed example.
fn resolve_nodes_path() -> PathBuf {
    if let Ok(p) = std::env::var("FLAGMAN_NODES") {
        return PathBuf::from(p);
    }
    let store = default_store();
    if !store.exists() {
        if let Some(parent) = store.parent() {
            let _ = std::fs::create_dir_all(parent);
        }
        let seed = ["examples/orders.nodes.jsonl", "window/examples/orders.nodes.jsonl"]
            .iter()
            .find_map(|c| std::fs::read_to_string(c).ok())
            .unwrap_or_else(|| EMBEDDED_NODES.to_string());
        // fresh rows start from the example's arcs, not a former map's
        let _ = std::fs::remove_file(map_beside(&store));
        let _ = std::fs::write(&store, seed);
    }
    store
}

/// The VisiData config/plugin the table loads: $FLAGMAN_VD, else the repo copy,
/// else the embedded copy written to a temp file.
fn resolve_vd_config() -> PathBuf {
    if let Ok(p) = std::env::var("FLAGMAN_VD") {
        return PathBuf::from(p);
    }
    for c in ["visidata/flagman_vd.py", "window/visidata/flagman_vd.py"] {
        let pb = PathBuf::from(c);
        if pb.exists() {
            return pb;
        }
    }
    let tmp = std::env::temp_dir().join("flagman_vd.py");
    let _ = std::fs::write(&tmp, EMBEDDED_VD);
    tmp
}

/// The map `def` from the hub, if `$FLAGMAN_HUB` names a socket we can reach.
/// The write stream is kept (to report events back) and the reader is kept (to
/// take the hub's later `def` updates). `None` → use the files.
fn from_hub() -> Option<(MapConfig, Vec<Node>, UnixStream, BufReader<UnixStream>)> {
    let path = std::env::var("FLAGMAN_HUB").ok()?;
    let stream = UnixStream::connect(&path).ok()?;
    let mut reader = BufReader::new(stream.try_clone().ok()?);
    let mut line = String::new();
    reader.read_line(&mut line).ok()?;
    match serde_json::from_str::<HubEnvelope>(line.trim()) {
        Ok(env) => {
            eprintln!("flagman-window: map from the hub at {path}");
            Some((env.def.cfg, env.def.nodes, stream, reader))
        }
        Err(e) => {
            eprintln!("flagman-window: hub sent an unreadable def ({e}); using the files");
            None
        }
    }
}

fn load_ui(nodes_path: &Path) -> (Ui, Option<BufReader<UnixStream>>) {
    let font = std::env::var("FLAGMAN_FONT").unwrap_or_else(|_| FONT.to_string());

    if let Some((cfg, nodes, stream, reader)) = from_hub() {
        return (Ui::new(cfg, nodes, font, Some(stream)), Some(reader));
    }

    let map_src = std::fs::read_to_string(resolve_map_path(nodes_path))
        .unwrap_or_else(|_| EMBEDDED_MAP.to_string());
    let cfg: MapConfig = match serde_json::from_str(&map_src) {
        Ok(c) => c,
        Err(e) => {
            eprintln!("flagman-window: bad map config: {e}");
            std::process::exit(2);
        }
    };

    let nodes_src =
        std::fs::read_to_string(nodes_path).unwrap_or_else(|_| EMBEDDED_NODES.to_string());
    let mut nodes = Vec::new();
    for (i, line) in nodes_src.lines().enumerate() {
        let t = line.trim();
        if t.is_empty() || t.starts_with("//") {
            continue;
        }
        match serde_json::from_str::<Node>(t) {
            Ok(n) => nodes.push(n),
            Err(e) => {
                eprintln!("flagman-window: bad node row (line {}): {e}", i + 1);
                std::process::exit(2);
            }
        }
    }

    (Ui::new(cfg, nodes, font, None), None)
}

fn build_ui(app: &Application) {
    let nodes_path = resolve_nodes_path();
    let (ui_data, reader) = load_ui(&nodes_path);
    let ui = Rc::new(RefCell::new(ui_data));
    let title = format!("flagman — {}", ui.borrow().cfg.name);

    let map = map_pane(ui.clone(), reader);
    let table = table_pane(&nodes_path);
    let dictionary = pane("dictionary", "1.2.2", "declarative");
    let button = button_pane(ui.clone());
    let palette = pane("palette", "2.2.1", "declarative · dialogue swaps in");

    // Initial divider positions: default-size fractions of the skin ratios.
    let bottom = split(Orientation::Horizontal, &table, &dictionary, 500); // 2:1
    let left = split(Orientation::Vertical, &map, &bottom, 470); // 3:2
    let right = split(Orientation::Vertical, &button, &palette, 150); // 1:4
    let outer = split(Orientation::Horizontal, &left, &right, 760); // 3:2

    let window = ApplicationWindow::builder()
        .application(app)
        .title(&title)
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

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reflect_writes_an_svg() {
        let cfg: MapConfig = serde_json::from_str(
            r#"{"name":"t","lattice":"grid","cell":[64,64],"arcs":[{"from":"a","to":"b"}]}"#,
        )
        .unwrap();
        let a: Node = serde_json::from_str(r#"{"id":"a","at":[1,1],"color":"blue"}"#).unwrap();
        let b: Node = serde_json::from_str(r#"{"id":"b","at":[3,1],"color":"green"}"#).unwrap();
        let mut ui = Ui::new(cfg, vec![a, b], "monospace".into(), None);

        let path = std::env::temp_dir().join("flagman-test-render.svg");
        let _ = std::fs::remove_file(&path);
        render_svg(&mut ui, &path).unwrap();

        let svg = std::fs::read_to_string(&path).unwrap();
        assert!(svg.contains("<svg"), "an svg element is written");
        assert!(svg.len() > 200, "the svg has content");
        let _ = std::fs::remove_file(&path);
    }

    #[test]
    fn the_map_config_sits_beside_the_rows() {
        let beside = |p: &str| map_beside(Path::new(p));
        assert_eq!(beside("/d/orders.nodes.jsonl"), Path::new("/d/orders.map.json"));
        assert_eq!(beside("/d/rows.jsonl"), Path::new("/d/rows.map.json"));
    }

    #[test]
    fn snapshot_keeps_ids_and_arcs() {
        // the invariant: reflect preserves the diagram (ids + arcs)
        let cfg: MapConfig = serde_json::from_str(
            r#"{"name":"t","lattice":"grid","cell":[64,64],"arcs":[{"from":"a","to":"b"}]}"#,
        )
        .unwrap();
        let a: Node = serde_json::from_str(r#"{"id":"a","at":[1,1],"color":"blue"}"#).unwrap();
        let b: Node = serde_json::from_str(r#"{"id":"b","at":[3,1],"color":"green"}"#).unwrap();
        let ui = Ui::new(cfg, vec![a, b], "monospace".into(), None);

        let doc: serde_json::Value = serde_json::from_str(&snapshot_json(&ui)).unwrap();
        let ids: Vec<&str> = doc["nodes"].as_array().unwrap().iter().map(|n| n["id"].as_str().unwrap()).collect();
        assert_eq!(ids, ["a", "b"]);
        assert_eq!(doc["arcs"][0]["from"], "a");
        assert_eq!(doc["arcs"][0]["to"], "b");
    }
}
