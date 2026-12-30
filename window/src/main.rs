//! flagman window — the five panes, the map's draw, and its select-then-verb
//! interaction (option A, one GTK4 window; docs/ui.md).
//!
//! Layout by the skin's split tree:
//!   outer (h, 3:2) = [ left | right ]
//!     left  (v, 3:2) = [ map | bottom ]
//!       bottom (h, 2:1) = [ table | dictionary ]
//!     right (v, 1:4) = [ command | palette ]
//!
//! The window starts the hub it needs (hub.rs) and draws its `def`; without one,
//! from the canonical store (`<map>.nodes.jsonl` + `<map>.map.json`; defaults
//! window/examples/orders.*, overridable with $FLAGMAN_NODES / $FLAGMAN_MAP).
//! Interaction (docs/ui.md#d-map-interaction): click selects a node; with one
//! selected, `m` moves it (drag; click/Enter commit, Esc cancels) and `c` snaps
//! it to the guide's nearest point. The picture is drawn in layers (`Layer`),
//! and only the map's own nodes are acted on: the rest is to look at. select / node.move go to the hub (else the
//! log). The table pane is VisiData under tmux on the same node file.

use std::cell::RefCell;
use std::collections::{BTreeMap, HashMap, HashSet};
use std::f64::consts::{PI, TAU};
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
use serde::Deserialize;
use serde_json::json;
use vte::prelude::*;

use guide::Guide;
use outline::Outline;

mod direct;
mod guide;
mod hub;
mod icon;
mod import;
mod marks;
mod outline;
mod place;
mod rings;
mod route;

const APP_ID: &str = "org.flagman.Window";
const MARGIN: f64 = 36.0;
const NODE_R: f64 = 16.0;
/// The width of the line that is a node.
const RING: f64 = 2.4;
/// The height of a line of text under a node.
const LINE: f64 = 14.0;
/// A longer line of text is broken.
const LINE_MAX: f64 = 180.0;
/// `fit` tries cells in steps of this, up to the largest.
const CELL_STEP: f64 = 8.0;
const CELL_MAX: f64 = 400.0;
/// In `text`, what is left at least between two frames a cell apart or more, for an arrow.
const BETWEEN: f64 = 28.0;

// The map's text font, reused from the system (fc-list: "Senobi Gothic Mono").
// Overridable at launch with $FLAGMAN_FONT. The whole UI uses it via CSS below.
const FONT: &str = "Senobi Gothic Mono";

const CSS: &str = "
.question { color: #e3b24a; }
window            { font-family: \"Senobi Gothic Mono\"; background-color: #0a100d; }
.pane             { background-color: #0e1512; border: 1px solid #1f362b;
                    border-radius: 10px; margin: 3px; }
.tag              { padding: 6px 10px; background-color: #0c120f;
                    border-bottom: 1px solid #1f362b; }
.body             { background-color: #0a0f0d; }
scrollbar         { background-color: #0c120f; border: none; }
scrollbar trough  { background-color: transparent; }
scrollbar slider  { background-color: #2e5442; border-radius: 6px; }
scrollbar slider:hover, scrollbar slider:active { background-color: #57d98b; }
.pane entry       { background: #0c120f; color: #cfe9db; border: 1px solid #1f362b; }
.pane entry selection { background-color: #1f5a3a; color: #ffffff; }
.cell             { color: #e3b24a; }
.pane menubutton > button { background: #16241d; color: #cfe9db; border: 1px solid #1f362b; }
.palette row      { padding: 5px 10px; color: #cfe9db; }
.palette row:selected { background-color: #16301f; color: #57d98b; }
paned > separator { background-color: #16241d; min-width: 3px; min-height: 3px; }
";

const EMBEDDED_MAP: &str = include_str!("../examples/orders.map.json");
const EMBEDDED_NODES: &str = include_str!("../examples/orders.nodes.jsonl");
const EMBEDDED_VD: &str = include_str!("../visidata/flagman_vd.py");
const USES: &str = include_str!("../uses.json");
/// The view a map is opened in at first.
const USUAL: &str = "color";
const EMBEDDED_COMMANDS: &str = include_str!("../commands.json");

// --- the canonical store (docs/ui.md's map def, split for editing) ----------

#[derive(serde::Deserialize)]
struct MapConfig {
    #[serde(default = "unnamed")]
    name: String,
    #[serde(default)]
    #[allow(dead_code)]
    lattice: String,
    /// what is shown: a use of `uses.json`, or several (`color+direct`)
    #[serde(default = "map")]
    view: String,
    cell: [f64; 2],
    #[serde(default)]
    arcs: Vec<ArcDef>,
    /// the names each `sort` changed, oldest first
    #[serde(default)]
    sorted: Vec<Sorted>,
    /// the map's own, by which its recipe is found; written in what is reflected
    #[serde(default)]
    map_id: String,
    /// the kinds of arrow that are not drawn (`hide`), and how many arrows are of each
    #[serde(default)]
    hidden: BTreeMap<String, usize>,
    /// in the tree of what was made of the map: the point it is at
    #[serde(default)]
    here: Option<String>,
}

#[derive(serde::Deserialize)]
struct Sorted {
    time: u64,
    /// former name to new one
    names: HashMap<String, String>,
}

impl Sorted {
    /// What `id` is called since; the merge before a node goes by the node's name.
    fn name(&self, id: &str) -> String {
        if let Some(new) = self.names.get(id) {
            return new.clone();
        }
        let (node, rest) = id.split_at(id.rfind("_merge").unwrap_or(id.len()));
        match self.names.get(node) {
            Some(new) => format!("{new}{rest}"),
            // it was deleted before that sort, which gave its number to another
            None if self.names.values().any(|new| new == node) => format!("{node}'{rest}"),
            None => id.to_string(),
        }
    }
}

#[derive(serde::Deserialize)]
struct Node {
    id: String,
    /// The seed lattice coordinate. Absent → `place` computes one (not stored).
    #[serde(default, deserialize_with = "typed_place")]
    at: Option<[f64; 2]>,
    #[serde(default = "grey")]
    color: String,
    #[serde(default)]
    label: Option<String>,
    /// what `name` gave; `text` draws it
    #[serde(default, deserialize_with = "typed_text")]
    name: Option<String>,
    /// the name of its picture, in `icon`
    #[serde(default, deserialize_with = "typed_text")]
    icon: Option<String>,
    #[serde(default)]
    within: Option<String>,
    /// what it stands for (docs/ptopmap.md#d-kind): `whole` marks what it holds as one
    #[serde(default, deserialize_with = "typed_text")]
    kind: Option<String>,
    /// not drawn: it is left with no arrow in sight by `hide`
    #[serde(default)]
    hidden: bool,
    /// made by `direct` (a relation or a merge). As written: the table may hold
    /// a blank, and only `true` says yes.
    #[serde(default)]
    derived: serde_json::Value,
    /// in `direct`: two or more arrows arrive (the column is there, if empty), and meet
    /// before it, this far from where that would be
    #[serde(default, deserialize_with = "shift")]
    merge: Option<[f64; 2]>,
    /// what it is of a row, if it is no node of the map (`direct.rs`)
    #[serde(skip)]
    part: Option<direct::Part>,
}

/// The rows as the map takes them, the nodes and the arcs. Every row is an arrow;
/// one from itself to itself, `id`, `from` and `to` all the same, is a node, and so
/// is one with neither end (docs/ptopmap.md#d-identity). Where `regions` are drawn, an arrow
/// of kind `contain` is none: the node it goes to is `within` the one it comes from. An arrow
/// that lacks one end is not drawn yet.
fn split_rows(rows: Vec<serde_json::Value>, regions: bool) -> Result<(Vec<Node>, Vec<ArcDef>), String> {
    let (mut nodes, mut arcs) = (Vec::<Node>::new(), Vec::new());
    let mut within: HashMap<String, String> = HashMap::new();
    for mut row in rows {
        let ends = ["from", "to"].map(|k| row[k].as_str().filter(|v| !v.is_empty()));
        let bad = |e: serde_json::Error, row: &serde_json::Value| format!("{e}: {row}");
        match (row["id"].as_str(), ends) {
            (_, [None, None]) => {}
            (Some(id), [Some(a), Some(b)]) if id == a && id == b => {}
            // the first thing said to contain it does
            (_, [Some(a), Some(b)]) if regions && row["kind"] == json!("contain") && a != b && !within.contains_key(b) => {
                within.insert(b.into(), a.into());
                continue;
            }
            (_, [Some(_), Some(_)]) => {
                // the table gives every row every column: a blank says nothing
                if let Some(row) = row.as_object_mut() {
                    row.retain(|_, v| !v.is_null());
                }
                arcs.push(ArcDef::deserialize(&row).map_err(|e| bad(e, &row))?);
                continue;
            }
            _ => continue,
        }
        nodes.push(Node::deserialize(&row).map_err(|e| bad(e, &row))?);
    }
    for n in &mut nodes {
        if let Some(p) = within.remove(&n.id) {
            n.within = Some(p);
        }
    }
    Ok((nodes, arcs))
}

impl Node {
    /// What a container is called: its label, else its id.
    fn title(&self) -> &str {
        self.label.as_deref().filter(|l| !l.is_empty()).unwrap_or(&self.id)
    }

    fn is_whole(&self) -> bool {
        self.kind.as_deref() == Some("whole")
    }

    /// What `text` frames: its name, else its id.
    fn words(&self) -> &str {
        self.name.as_deref().map(str::trim).filter(|n| !n.is_empty()).unwrap_or(&self.id)
    }
}

#[derive(serde::Deserialize, serde::Serialize)]
struct ArcDef {
    #[serde(default)]
    id: String,
    from: String,
    to: String,
    #[serde(default = "yes")]
    head: bool,
    #[serde(default)]
    dash: bool,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    thick: bool,
    /// a head at the start too
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    both: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    label: Option<String>,
    /// what it stands for: `contain` and `iso` have no node in `direct`
    #[serde(default, skip_serializing_if = "Option::is_none")]
    kind: Option<String>,
    /// not drawn (`hide`); the places are found with it all the same
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    hidden: bool,
    /// in `direct`: the colour of its node, and how far that is from its own place
    #[serde(default, skip_serializing)]
    color: Option<String>,
    #[serde(default, skip_serializing, deserialize_with = "typed_place")]
    node: Option<[f64; 2]>,
}

/// One entry of the command catalog (`commands.json`): the dropdown lists these
/// and sends a `run`, or runs a `local` verb in the window (e.g. `reflect`).
/// (Named `Cmd` to avoid `std::process::Command`.)
#[derive(serde::Deserialize, Clone)]
struct Cmd {
    verb: String,
    label: String,
    /// the dropdown it is in
    #[serde(default = "other")]
    group: String,
    #[serde(default)]
    args: Option<serde_json::Value>,
    #[serde(default)]
    local: bool,
    /// it takes a word, so it is only typed: `go icon`
    #[serde(default)]
    typed: bool,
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
    #[serde(default)]
    activity: Vec<Move>,
}

impl MapConfig {
    /// What is not drawn, to be said: hidden is not absent.
    fn says_hidden(&self) -> Option<String> {
        let kinds: Vec<String> = self.hidden.iter().map(|(kind, n)| format!("{kind} {n}")).collect();
        (!kinds.is_empty()).then(|| format!("hidden: {}", kinds.join(", ")))
    }

    /// Is `direct` one of the uses shown? Then more is drawn than there are rows.
    fn directed(&self) -> bool {
        self.view.split('+').any(|u| u == "direct")
    }

    /// Do the arrows give the places (`flow`)? The hub says them; the map's stay as they are.
    fn flows(&self) -> bool {
        self.view.split('+').any(|u| u == "flow")
    }

    /// Is it no view of the map, but the tree of what was done to it? That is only looked at.
    fn is_tree(&self) -> bool {
        self.view == "tree"
    }
}

impl HubDef {
    /// As it is drawn: `direct` has more nodes than rows.
    fn drawn(mut self) -> HubDef {
        if self.cfg.directed() {
            (self.nodes, self.cfg.arcs) = direct::directed(self.nodes, self.cfg.arcs);
        }
        self
    }
}

/// One logged move: a node's place on the grid before and after, and when (ms).
#[derive(serde::Deserialize)]
struct Move {
    id: String,
    from: [f64; 2],
    to: [f64; 2],
    time: u64,
}

/// The movement log's file (`orders.moves.json`), which the hub writes.
#[derive(serde::Deserialize)]
struct Moves {
    moves: Vec<Move>,
}

/// An `at` as written: a pair, or a pair as text (VisiData saves a retyped cell
/// so). Anything else is no place, rather than an error that loses the map.
fn typed_place<'de, D: serde::Deserializer<'de>>(d: D) -> Result<Option<[f64; 2]>, D::Error> {
    let v = <serde_json::Value as serde::Deserialize>::deserialize(d)?;
    Ok(match v.as_str() {
        Some(text) => serde_json::from_str(text).ok(),
        None => serde_json::from_value(v).ok(),
    })
}

/// A text; one of digits may have been saved as a number.
fn typed_text<'de, D: serde::Deserializer<'de>>(d: D) -> Result<Option<String>, D::Error> {
    Ok(match <serde_json::Value as serde::Deserialize>::deserialize(d)? {
        serde_json::Value::Null => None,
        serde_json::Value::String(s) => Some(s),
        other => Some(other.to_string()),
    })
}

/// A shift of `direct`: an empty one is none.
fn shift<'de, D: serde::Deserializer<'de>>(d: D) -> Result<Option<[f64; 2]>, D::Error> {
    Ok(Some(typed_place(d)?.unwrap_or_default()))
}

/// The hub's word to the dictionary pane: the cell it is open on (`None`: closed)
/// and the pane that has the focus now (docs/ui.md, "The dictionary").
#[derive(serde::Deserialize)]
struct DictMsg {
    def: Option<DictDef>,
    focus: String,
}

#[derive(serde::Deserialize)]
struct DictDef {
    id: String,
    column: String,
    value: String,
    source: String,
    candidates: Vec<Candidate>,
    /// so many of them are shown until something is typed; else all
    #[serde(default)]
    few: Option<usize>,
}

#[derive(serde::Deserialize)]
struct Candidate {
    /// empty: clears the cell; the note says what that means.
    word: String,
    note: String,
}

fn other() -> String {
    "other".into()
}
fn unnamed() -> String {
    "map".into()
}
fn map() -> String {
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
    /// Positions `place` computed for nodes without an `at` (in cells).
    placed: HashMap<String, [f64; 2]>,
    /// where the parts of `direct` would stand by themselves: midway.
    base: HashMap<String, [f64; 2]>,
    /// in `text`: the size of each node's frame (`size_`); in others there is none
    sizes: HashMap<String, [f64; 2]>,
    /// and the least cell that has room for them, whatever `cell` says
    room: [f64; 2],
    /// how much larger than its `cell` says the map is drawn, circles and all: 1 but in `uid`
    grown: f64,
    /// each node's `at` before the last `place` command, to undo it.
    before_place: Option<HashMap<String, Option<[f64; 2]>>>,
    font: String,
    hub: Option<UnixStream>,
    selected: Option<String>,
    /// while moving the selected node: its original `at`, to restore on Esc.
    moving: Option<Option<[f64; 2]>>,
    /// where the selected node stood when its move began, `place`d or not.
    move_from: Option<[f64; 2]>,
    /// `i`: each click makes a node, until Esc.
    adding: bool,
    /// `a`: the next click draws an arrow from the selected node.
    linking: bool,
    /// `x`: what the next `x` deletes.
    deleting: Option<String>,
    /// a word on the last key, shown until the next.
    notice: Option<String>,
    /// the nodes the word is about, ringed red.
    marked: Vec<String>,
    /// view transform: a pixel pan and a zoom (screen = world * zoom + pan).
    pan: (f64, f64),
    zoom: f64,
    /// the last pointer position, in screen pixels (zoom centres on it).
    pointer: (f64, f64),
    /// the pan at the start of a middle-button drag.
    drag_pan: Option<(f64, f64)>,
    /// the window has no hub to report to; the map says so.
    alone: bool,
    /// the pan and the zoom of the map, while the tree is in its place
    map_view: Option<((f64, f64), f64)>,
    /// a reflected version laid under the map, to compare (`#commands`).
    overlay: Option<Box<Overlay>>,
    /// the movement log, and whether its arrows are shown.
    activity: Vec<Move>,
    show_moves: bool,
    /// the version the arrows start from (its number, and when it was made):
    /// the compared one, else the last. `None`: the whole log.
    moves_base: Option<(u64, u64)>,
}

/// A version drawn faintly under the live map.
struct Overlay {
    seq: u64,
    map: Ui,
}

/// What changed from a version to the live map. `added` / `moved` are drawn on
/// the live map, `removed` on the version's.
#[derive(Debug, Default, PartialEq)]
struct Diff {
    moved: Vec<String>,
    added: Vec<String>,
    removed: Vec<String>,
    arcs_added: usize,
    arcs_removed: usize,
}

impl Ui {
    fn new(cfg: MapConfig, nodes: Vec<Node>, font: String, hub: Option<UnixStream>) -> Ui {
        let mut ui = Ui {
            cfg,
            nodes,
            placed: HashMap::new(),
            base: HashMap::new(),
            sizes: HashMap::new(),
            room: [0.0; 2],
            grown: 1.0,
            deleting: None,
            before_place: None,
            font,
            hub,
            selected: None,
            moving: None,
            move_from: None,
            adding: false,
            linking: false,
            notice: None,
            marked: Vec::new(),
            pan: (0.0, 0.0),
            zoom: 1.0,
            pointer: (0.0, 0.0),
            drag_pan: None,
            alone: false,
            map_view: None,
            overlay: None,
            activity: Vec::new(),
            show_moves: false,
            moves_base: None,
        };
        ui.recompute_layout();
        ui
    }

    /// Screen pixel → world pixel (undo the view transform).
    fn to_world(&self, x: f64, y: f64) -> (f64, f64) {
        ((x - self.pan.0) / self.zoom, (y - self.pan.1) / self.zoom)
    }

    /// The guide layer, as the map config names it.
    fn guide(&self) -> Guide {
        Guide::new(&self.cfg.lattice, self.nodes.len())
    }

    /// The cell the map is drawn in (`cell_`): square on the rings, so that they are
    /// round, with room for the frames, and grown as the circles are.
    fn cell(&self) -> [f64; 2] {
        let [w, h] = self.cfg.cell.map(|v| v.max(8.0) * self.grown);
        let (w, h) = (w.max(self.room[0]), h.max(self.room[1]));
        if self.guide() == Guide::Grid { [w, h] } else { [w.max(h); 2] }
    }

    fn within(&self) -> HashMap<String, String> {
        self.nodes.iter().filter_map(|n| Some((n.id.clone(), n.within.clone()?))).collect()
    }

    fn arcs(&self) -> Vec<(String, String)> {
        self.cfg.arcs.iter().map(|a| (a.from.clone(), a.to.clone())).collect()
    }

    /// The frames and the larger circles, if a use shown has them.
    fn recompute_sizes(&mut self) {
        (self.sizes, self.room) = (HashMap::new(), [0.0; 2]);
        let shown = shown_columns(&self.cfg.view);
        let has = |name: &str| shown.iter().any(|(_, (function, _))| function == name);
        self.grown = if has("twice") { outline::TWICE } else { 1.0 };
        if !has("text_size") {
            return;
        }
        let Some(cr) = measure() else { return };
        let parents = self.parents();
        let framed = self.nodes.iter().filter(|n| n.part.is_none() && !parents.contains(&n.id));
        self.sizes = framed.map(|n| (n.id.clone(), outline::text_size(&cr, &self.font, n.words()))).collect();
    }

    /// The cell that parts the frames, no larger than it must be: for each two that
    /// would meet, the side that has to grow less. (Two that are less than a cell apart
    /// both ways are left: they would ask for a huge one.)
    fn recompute_room(&mut self) {
        self.room = [0.0; 2];
        let framed: Vec<([f64; 2], [f64; 2])> =
            self.nodes.iter().filter_map(|n| Some((self.eff_at(&n.id)?, *self.sizes.get(&n.id)?))).collect();
        let round = self.guide() != Guide::Grid;
        let mut cell = self.cell();
        let given = cell;
        let mut pairs = Vec::new();
        for (i, (p, s)) in framed.iter().enumerate() {
            for (q, t) in &framed[i + 1..] {
                let need = [0, 1].map(|k| {
                    let apart = (p[k] - q[k]).abs();
                    if apart < 0.99 { f64::INFINITY } else { ((s[k] + t[k]) / 2.0 + BETWEEN) / apart }
                });
                if need[0].min(need[1]).is_finite() {
                    pairs.push(need);
                }
            }
        }
        // those with one way only first: what they ask for may do for the others
        pairs.sort_by_key(|need| need.iter().all(|v| v.is_finite()));
        for need in pairs {
            if need[0] <= cell[0] || need[1] <= cell[1] {
                continue;
            }
            if round {
                cell = [need[0].min(need[1]); 2];
            } else if need[0] / cell[0] <= need[1] / cell[1] {
                cell[0] = need[0];
            } else {
                cell[1] = need[1];
            }
        }
        if cell != given {
            self.room = cell;
        }
    }

    /// Is all of the map in a pane of this size, as it is panned and zoomed?
    fn in_sight(&self, w: f64, h: f64) -> bool {
        self.boxes().iter().all(|b| {
            let at = |x: f64, y: f64| (x * self.zoom + self.pan.0, y * self.zoom + self.pan.1);
            let ((x0, y0), (x1, y1)) = (at(b.x0, b.y0), at(b.x1, b.y1));
            x0 >= 0.0 && y0 >= 0.0 && x1 <= w && y1 <= h
        })
    }

    /// What a node's line goes round.
    fn outline(&self, id: &str) -> Outline {
        self.sizes.get(id).map_or(Outline::Circle(NODE_R * self.grown), |s| Outline::of_size(*s))
    }

    /// Do the circles hold UIDs?
    fn has_uids(&self) -> bool {
        self.grown > 1.0
    }

    /// The picture asked for a node, where pictures are shown.
    fn icon_of<'a>(&self, n: &'a Node) -> Option<&'a str> {
        let shown = self.cfg.view.split('+').any(|use_| use_ == "icon");
        n.icon.as_deref().map(str::trim).filter(|i| shown && !i.is_empty())
    }

    /// Those asked for that are not there, each once.
    fn icons_missing(&self) -> Vec<&str> {
        let parents = self.parents();
        let asked = self.nodes.iter().filter(|n| !parents.contains(&n.id)).filter_map(|n| self.icon_of(n));
        let mut missing: Vec<&str> = asked.filter(|i| icon::picture(i).is_none()).collect();
        missing.sort_unstable();
        missing.dedup();
        missing
    }

    fn ends(&self, from: &str, to: &str) -> [Outline; 2] {
        [self.outline(from), self.outline(to)]
    }

    /// What a container is called here.
    fn title<'a>(&self, n: &'a Node) -> &'a str {
        if self.sizes.is_empty() && !self.has_uids() { n.title() } else { n.words() }
    }

    /// Fill in a position for every node without an `at` (docs: computed, not
    /// stored). Called after the model changes. The guide has no say in it.
    fn recompute_layout(&mut self) {
        self.recompute_sizes();
        let mut fixed: HashMap<String, (f64, f64)> =
            self.nodes.iter().filter_map(|n| n.at.map(|a| (n.id.clone(), (a[0], a[1])))).collect();
        let parts: Vec<&Node> = self.nodes.iter().filter(|n| n.part.is_some()).collect();
        let (mut within, all) = (self.within(), self.arcs());
        if !parts.is_empty() {
            // the map's own nodes stand where the map has them: seated first, by its
            // arrows, and then what is between them
            let ids: Vec<String> = self.nodes.iter().filter(|n| n.part.is_none()).map(|n| n.id.clone()).collect();
            within.retain(|id, _| ids.contains(id));
            fixed = place::place(&ids, &within, &self.arrows(), &fixed);
        }
        let ids: Vec<String> = self.nodes.iter().map(|n| n.id.clone()).collect();
        let at = place::place(&ids, &within, &all, &fixed);
        let mut placed: HashMap<String, [f64; 2]> = at.into_iter().map(|(k, (c, r))| (k, [c, r])).collect();
        let mut base = HashMap::new();
        for n in parts {
            let (Some(part), Some(at)) = (&n.part, placed.get_mut(&n.id)) else { continue };
            base.insert(n.id.clone(), *at);
            *at = [at[0] + part.by[0], at[1] + part.by[1]];
        }
        (self.placed, self.base) = (placed, base);
        self.recompute_room();
    }

    /// The arrows of the map, whatever is drawn of them.
    fn arrows(&self) -> Vec<(String, String)> {
        let arcs = &self.cfg.arcs;
        let row = |id: &String| self.part(id).filter(|p| p.column == "merge").map_or(id, |p| &p.row).clone();
        let parts = self.nodes.iter().filter(|n| n.part.as_ref().is_some_and(|p| p.column == "node"));
        // (of some kinds they have no node, and are as they were)
        let bare = arcs.iter().filter(|a| a.kind.is_some() && self.part(&a.from).is_none() && self.part(&a.to).is_none());
        parts
            .filter_map(|n| Some((arcs.iter().find(|a| a.to == n.id)?.from.clone(), row(&arcs.iter().find(|a| a.from == n.id)?.to))))
            .chain(bare.map(|a| (a.from.clone(), a.to.clone())))
            .collect()
    }

    fn part(&self, id: &str) -> Option<&direct::Part> {
        self.nodes.iter().find(|n| n.id == id)?.part.as_ref()
    }

    /// The `place` command: a new `at` on the guide's points for every node, by
    /// structure. (A container is a region: it has no place to give.)
    fn place_on_guide(&self) -> HashMap<String, [f64; 2]> {
        let mut at = match self.guide() {
            Guide::Grid => self.by_boxes(),
            Guide::Rings(short) => {
                let made = self.nodes.iter().filter(|n| n.derived == json!(true));
                let graph = rings::Graph {
                    ids: self.nodes.iter().map(|n| n.id.clone()).collect(),
                    derived: made.map(|n| n.id.clone()).collect(),
                    within: self.within(),
                    arcs: self.arcs(),
                };
                let dots = rings::place(&graph, short);
                dots.into_iter().map(|(id, d)| (id, Guide::dot(short, d))).collect()
            }
        };
        let parents = self.parents();
        at.retain(|id, _| !parents.contains(id));
        at
    }

    /// Every node on the grid, box by box and along the flow.
    fn by_boxes(&self) -> HashMap<String, [f64; 2]> {
        let ids: Vec<String> = self.nodes.iter().map(|n| n.id.clone()).collect();
        let at = place::by_boxes(&ids, &self.within(), &self.arcs());
        at.into_iter().map(|(id, (c, r))| (id, [c, r])).collect()
    }

    /// Give nodes these `at`s, here and through the hub, as one change.
    fn put_places(&mut self, to: HashMap<String, Option<[f64; 2]>>) {
        // a node `place` had seated has no `at` in the rows: say where it was
        let from: HashMap<String, _> = to.keys().map(|id| (id.clone(), self.eff_at(id))).collect();
        self.before_place = Some(to.keys().map(|id| (id.clone(), self.at_field(id))).collect());
        // the map's nodes first: a part's place is told from theirs
        let (parts, at): (HashMap<_, _>, HashMap<_, _>) = to.into_iter().partition(|(id, _)| self.part(id).is_some());
        for (id, at) in &at {
            self.set_at_field(id, *at);
        }
        self.recompute_layout();
        for (id, at) in &parts {
            self.set_at_field(id, *at);
        }
        let by: HashMap<&String, _> = parts.keys().map(|id| (id, self.shifted(id))).collect();
        self.emit(json!({"pane": "map", "on": "run", "verb": "place", "args": {"at": at, "by": by, "from": from}}));
    }

    /// A part's place as the hub keeps it: whose it is, and how far from its own.
    fn shifted(&self, id: &str) -> Option<serde_json::Value> {
        let p = self.part(id)?;
        Some(json!({"row": p.row, "column": p.column, "by": p.by, "at": self.eff_at(id)}))
    }

    /// Say to the hub what is drawn, for the table: the shown columns of this view and
    /// of what it stands on (`uses.json`), by row.
    fn tell_shown(&self) {
        if self.hub.is_some() {
            self.emit(json!({"pane": "map", "on": "shown", "view": self.cfg.view, "rows": self.shown_rows()}));
        }
    }

    fn shown_rows(&self) -> HashMap<String, serde_json::Map<String, serde_json::Value>> {
        let parents = self.parents(); // drawn as a region: it has no place
        let mut rows: HashMap<String, serde_json::Map<_, _>> = HashMap::new();
        for (column, (function, of)) in shown_columns(&self.cfg.view) {
            if function == "text_size" {
                for (id, size) in &self.sizes {
                    rows.entry(id.clone()).or_default().insert(column.clone(), json!(size));
                }
                continue;
            }
            if function == "uid" {
                for n in self.nodes.iter().filter(|n| n.part.is_none() && !parents.contains(&n.id)) {
                    let (id, name) = outline::uid(&n.id, n.name.as_deref());
                    let text = format!("{id} {name}");
                    rows.entry(n.id.clone()).or_default().insert(column.clone(), json!(text.trim_end()));
                }
                continue;
            }
            for n in self.nodes.iter().filter(|n| !parents.contains(&n.id)) {
                let row = match (function.as_str(), &n.part) {
                    ("place", None) => &n.id,
                    ("midway", Some(p)) if of.iter().any(|c| c == p.column) => &p.row,
                    _ => continue,
                };
                if let Some(at) = self.eff_at(&n.id) {
                    let at = at.map(|v| (v * 1000.0).round() / 1000.0);
                    rows.entry(row.clone()).or_default().insert(column.clone(), json!(at));
                }
            }
        }
        rows
    }

    /// Where a node is, in cells: its own `at`, or what `place` gave it.
    fn eff_at(&self, id: &str) -> Option<[f64; 2]> {
        let n = self.nodes.iter().find(|n| n.id == id)?;
        n.at.or_else(|| self.placed.get(id).copied())
    }

    /// The moves to draw: since the base version, of nodes that are still drawn.
    fn moves(&self) -> Vec<&Move> {
        let since = self.moves_base.map_or(0, |(_, time)| time);
        let parents = self.parents();
        let drawn = |id: &String| !parents.contains(id) && self.nodes.iter().any(|n| n.id == *id);
        self.activity.iter().filter(|m| m.time > since && drawn(&m.id)).collect()
    }

    /// Choose the version the arrows start from; after a reflect or a compare.
    fn rebase_moves(&mut self) {
        let (dir, base) = (versions_dir(), version_base(self));
        let seq = match &self.overlay {
            Some(o) => Some(o.seq),
            None => version_seqs(&dir, &base).last().copied(),
        };
        self.moves_base = seq.and_then(|s| {
            Some((s, made_at(&dir.join(format!("{base}.{s}.json")))?))
        });
    }

    /// Each drawn node's box: its circle and the text under it.
    fn boxes(&self) -> Vec<Rect> {
        let Some(cr) = measure() else { return Vec::new() };
        let parents = self.parents();
        self.nodes
            .iter()
            .filter(|n| !parents.contains(&n.id))
            .filter_map(|n| {
                let (cx, cy) = self.center(&n.id)?;
                if let Outline::Box([w, h]) = self.outline(&n.id) {
                    return Some(Rect { x0: cx - w, y0: cy - h, x1: cx + w, y1: cy + h });
                }
                if self.has_uids() {
                    let r = NODE_R * self.grown; // all that is said is in it
                    return Some(Rect { x0: cx - r, y0: cy - r, x1: cx + r, y1: cy + r });
                }
                let (_, under) = node_text(&cr, &self.font, &n.id, n.label.as_deref());
                let half = under.iter().map(|(t, bold)| text_width(&cr, &self.font, t, *bold) / 2.0);
                let half = half.fold(NODE_R, f64::max);
                let bottom = cy + NODE_R + LINE * under.len() as f64 + 4.0;
                Some(Rect { x0: cx - half, y0: cy - NODE_R, x1: cx + half, y1: bottom })
            })
            .collect()
    }

    /// What the nodes take up, with a margin for their regions.
    fn extent(&self) -> Rect {
        let pad = MARGIN;
        let none = Rect { x0: 0.0, y0: 0.0, x1: 0.0, y1: 0.0 };
        let all = self.boxes().into_iter().reduce(|a, b| a.join(&b)).unwrap_or(none);
        Rect { x0: all.x0 - pad, y0: all.y0 - pad, x1: all.x1 + pad, y1: all.y1 + pad }
    }

    /// What the picture takes up: the nodes, and the guide if it has an end.
    fn bounds(&self) -> Rect {
        let all = self.extent();
        let Some((from, to)) = self.guide().reach() else { return all };
        let ((x0, y0), (x1, y1)) = (self.at_px(from), self.at_px(to));
        all.join(&Rect { x0, y0, x1, y1 })
    }

    /// `fit`: the smallest cell in which one-cell neighbours have room for the
    /// longest text, no two nodes of this map overlap, and, if it can be had, no
    /// node is on the region of a container that does not hold it. False if no cell parts
    /// them (two in one place): then only the neighbours' room is given.
    fn fit_cell(&mut self) -> bool {
        let up = |v: f64| (v / CELL_STEP).ceil() * CELL_STEP;
        let boxes = self.boxes();
        let widest = boxes.iter().map(|b| b.x1 - b.x0).fold(2.0 * NODE_R, f64::max);
        let tallest = boxes.iter().map(|b| b.y1 - b.y0).fold(2.0 * NODE_R, f64::max);
        let first = |ui: &mut Ui, from: [f64; 2], good: &dyn Fn(&Ui) -> bool| {
            let mut cell = from;
            while cell[0].max(cell[1]) <= CELL_MAX {
                ui.set_cell(cell);
                if good(ui) {
                    return Some(cell);
                }
                cell = [cell[0] + CELL_STEP, cell[1] + CELL_STEP];
            }
            None
        };
        let least = [widest, tallest].map(|v| up((v + 8.0) / self.grown).max(48.0));
        let apart = |ui: &Ui| {
            let boxes = ui.boxes();
            (0..boxes.len()).all(|i| boxes[i + 1..].iter().all(|b| !b.meets(&boxes[i])))
        };
        let Some(cell) = first(self, least, &apart) else {
            self.set_cell(least);
            return false;
        };
        // and outsiders clear of the regions, where a larger cell can do that
        if first(self, cell, &|ui| !ui.intruded()).is_none() {
            self.set_cell(cell);
        }
        true
    }

    /// The containers' regions, outer ones first: a box around what each holds,
    /// the text and the regions of inner ones too, with room for its title.
    fn regions(&self) -> Vec<(String, Rect)> {
        let parents = self.parents();
        let boxes = self.boxes();
        let drawn = self.nodes.iter().filter(|n| !parents.contains(&n.id) && self.center(&n.id).is_some());
        let mut held: HashMap<&str, Vec<Rect>> = HashMap::new();
        for (n, b) in drawn.zip(&boxes) {
            if let (Some(p), Some((x, y))) = (n.within.as_deref(), self.center(&n.id)) {
                let [w, h] = self.outline(&n.id).half().map(|v| v + 18.0);
                let h = if self.sizes.is_empty() { h } else { h + 4.0 }; // (a frame is as wide as the title)
                let circle = Rect { x0: x - w, y0: y - h, x1: x + w, y1: y + h };
                let text = Rect { x0: b.x0 - 6.0, y0: b.y0, x1: b.x1 + 6.0, y1: b.y1 + 4.0 };
                held.entry(p).or_default().push(circle.join(&text));
            }
        }
        // from the innermost out: each once all that it holds is known
        let depth = |id: &str| {
            let up = |id: &str| self.nodes.iter().find(|n| n.id == id)?.within.as_deref();
            std::iter::successors(up(id), |p| up(p)).take(self.nodes.len()).count()
        };
        let mut inward: Vec<&Node> = self.nodes.iter().filter(|n| parents.contains(&n.id)).collect();
        inward.sort_by_key(|n| std::cmp::Reverse(depth(&n.id)));
        let ruler = measure();
        let mut out = Vec::new();
        for n in inward {
            let Some(mut b) = held.remove(n.id.as_str()).and_then(|v| v.into_iter().reduce(|a, b| a.join(&b))) else {
                continue;
            };
            if let Some(cr) = &ruler {
                b.x1 = b.x1.max(b.x0 + 12.0 + text_width(cr, &self.font, self.title(n), false));
            }
            if let Some(p) = n.within.as_deref() {
                let around = Rect { x0: b.x0 - 10.0, y0: b.y0 - 22.0, x1: b.x1 + 10.0, y1: b.y1 + 10.0 };
                held.entry(p).or_default().push(around);
            }
            out.push((n.id.clone(), b));
        }
        out.reverse();
        out
    }

    /// The way of each arc between its nodes' centres (none if one is not there, or it is hidden).
    fn routes(&self) -> Vec<Option<route::Route>> {
        let drawn = self.cfg.arcs.iter().filter(|a| !a.hidden).map(|a| (a.from.as_str(), a.to.as_str()));
        let mut ways = self.routes_of(drawn.collect()).into_iter();
        self.cfg.arcs.iter().map(|a| if a.hidden { None } else { ways.next().flatten() }).collect()
    }

    fn routes_of(&self, arcs: Vec<(&str, &str)>) -> Vec<Option<route::Route>> {
        let parents = self.parents();
        let at: HashMap<&str, (f64, f64)> =
            self.nodes.iter().filter_map(|n| Some((n.id.as_str(), self.center(&n.id)?))).collect();
        // found as large as in `map` and then grown, so that it is the same way
        let grown = self.grown;
        let small = |(x, y): (f64, f64)| (x / grown, y / grown);
        let there: HashSet<(&str, &str)> = arcs.iter().copied().collect();
        let mut before: HashMap<(&str, &str), usize> = HashMap::new();
        let one = |from: &str, to: &str, aside: usize| {
            let (p, q) = (small(*at.get(from)?), small(*at.get(to)?));
            let others: Vec<(f64, f64)> = at
                .iter()
                .filter(|(id, _)| **id != from && **id != to && !parents.contains(**id))
                .flat_map(|(id, c)| self.outline(id).stones(*c))
                .map(small)
                .collect();
            let tall = self.outline(from).half()[1] / (NODE_R * grown);
            if from == to && tall > 1.0 {
                return Some(route::looped(p, tall * (1.0 + 0.35 * aside as f64)).grown(grown));
            }
            Some(route::route(p, q, &others, aside).grown(grown))
        };
        let mut routes = Vec::new();
        for (from, to) in arcs {
            let nth = before.entry((from, to)).or_default();
            let back = from != to && there.contains(&(to, from));
            routes.push(one(from, to, *nth + back as usize));
            *nth += 1;
        }
        routes
    }

    /// Where the arrow being drawn would go: the node nearest the pointer. Back to
    /// its own node only with the pointer on that.
    fn link_target(&self) -> Option<String> {
        let from = self.selected.as_ref().filter(|_| self.linking)?;
        let (x, y) = self.to_world(self.pointer.0, self.pointer.1);
        if self.hit(x, y).as_ref() == Some(from) {
            return Some(from.clone());
        }
        let parents = self.parents();
        let far = |id: &str| self.center(id).map_or(f64::MAX, |(cx, cy)| (cx - x).hypot(cy - y));
        let others = self.nodes.iter().filter(|n| !n.hidden).map(|n| &n.id).filter(|id| *id != from && !parents.contains(*id));
        others.min_by(|a, b| far(a).total_cmp(&far(b))).cloned()
    }

    /// The arcs' texts, in lines, and where they go: each by its arc, near the
    /// middle, where it covers no node and no other text. Also how many found no
    /// such place.
    fn arc_texts(&self, routes: &[Option<route::Route>]) -> (Vec<(&str, Rect, Vec<&str>)>, usize) {
        let mut out: Vec<(&str, Rect, Vec<&str>)> = Vec::new();
        let mut crowded = 0;
        if self.cfg.arcs.iter().all(|a| a.label.is_none()) {
            return (out, crowded);
        }
        let Some(cr) = measure() else { return (out, crowded) };
        let mut taken = self.boxes();
        for (a, route) in self.cfg.arcs.iter().zip(routes) {
            let (Some(text), Some(route)) = (a.label.as_deref(), route) else { continue };
            let lines = wrap(&cr, &self.font, text, false);
            let w = lines.iter().map(|l| text_width(&cr, &self.font, l, false)).fold(0.0, f64::max) + 6.0;
            let h = LINE * lines.len() as f64 + 2.0;
            let spot = |(part, up): (f64, f64)| {
                let ((x, y), _) = route.at(route.length() * part);
                let y = y + up * h;
                Rect { x0: x - w / 2.0, y0: y - h / 2.0, x1: x + w / 2.0, y1: y + h / 2.0 }
            };
            let parts = [0.5, 0.42, 0.58, 0.34, 0.66, 0.26, 0.74, 0.18, 0.82];
            let spots = [0.0, -0.7, 0.7].iter().flat_map(|up| parts.map(|p| spot((p, *up))));
            let on = |s: &Rect| taken.iter().filter(|t| t.meets(s)).count();
            let (n, b) = spots.map(|s| (on(&s), s)).min_by_key(|(n, _)| *n).expect("there are spots");
            crowded += (n > 0) as usize;
            taken.push(b);
            out.push((&a.id, b, lines));
        }
        (out, crowded)
    }

    /// `fit_cell`, and then larger until the arcs' texts have room. False if some
    /// node or text still covers another.
    fn fit_all(&mut self) -> bool {
        let apart = self.fit_cell();
        let least = self.cfg.cell;
        while self.arc_texts(&self.routes()).1 > 0 {
            let cell = self.cfg.cell.map(|v| ((v * 1.12) / CELL_STEP).ceil() * CELL_STEP);
            if cell[0].max(cell[1]) > CELL_MAX * 1.5 {
                self.set_cell(least);
                return false;
            }
            self.set_cell(cell);
        }
        apart
    }

    /// Whether some node's circle is on a region of a container that does not
    /// hold it.
    fn intruded(&self) -> bool {
        let parents = self.parents();
        let up: HashMap<&str, &str> =
            self.nodes.iter().filter_map(|n| Some((n.id.as_str(), n.within.as_deref()?))).collect();
        let held = |id: &str, by: &str| {
            let chain = std::iter::successors(up.get(id), |p| up.get(*p));
            chain.take(self.nodes.len()).any(|p| *p == by)
        };
        let regions = self.regions();
        self.nodes.iter().filter(|n| !parents.contains(&n.id)).any(|n| {
            let Some((x, y)) = self.center(&n.id) else { return false };
            let [w, h] = self.outline(&n.id).half();
            let circle = Rect { x0: x - w, y0: y - h, x1: x + w, y1: y + h };
            regions.iter().any(|(p, r)| circle.meets(r) && !held(&n.id, p))
        })
    }

    /// The cell is how large the map is drawn, not where a node is: a compared
    /// version is drawn in the live one, or every node would seem to have moved.
    fn set_cell(&mut self, cell: [f64; 2]) {
        self.cfg.cell = cell;
        self.sync_overlay();
    }

    fn sync_overlay(&mut self) {
        if let Some(o) = &mut self.overlay {
            o.map.cfg.cell = self.cfg.cell;
            o.map.cfg.lattice.clone_from(&self.cfg.lattice);
            o.map.room = self.room;
        }
    }

    /// Pan and zoom so every node shows in a pane of this size, never larger than
    /// life. (The guide, mostly empty further out, may not.)
    fn show_all(&mut self, w: f64, h: f64) {
        let b = self.extent();
        let (bw, bh) = (b.x1 - b.x0, b.y1 - b.y0);
        if w < 1.0 || h < 1.0 || bw < 1.0 || bh < 1.0 {
            return;
        }
        self.zoom = (w / bw).min(h / bh).clamp(0.2, 1.0);
        self.pan = (
            (w - bw * self.zoom) / 2.0 - b.x0 * self.zoom,
            (h - bh * self.zoom) / 2.0 - b.y0 * self.zoom,
        );
    }

    /// The scrollbars' ranges, across and down, in a pane of this size: `(lower,
    /// upper, value)` in screen pixels. The picture with half a pane around it, so
    /// that a map that fits can be moved too, and whatever is in view now.
    fn scroll_ranges(&self, w: f64, h: f64) -> [(f64, f64, f64); 2] {
        let b = self.bounds();
        let one = |from: f64, to: f64, pan: f64, page: f64| {
            let (from, to) = (from * self.zoom - page / 2.0, to * self.zoom + page / 2.0);
            (from.min(-pan), to.max(page - pan), -pan)
        };
        [one(b.x0, b.x1, self.pan.0, w), one(b.y0, b.y1, self.pan.1, h)]
    }

    /// What changed since `old`. Places are compared as drawn; a container has no place of its own (it is a region).
    fn diff_from(&self, old: &Ui) -> Diff {
        let ids = |u: &Ui| u.nodes.iter().map(|n| n.id.clone()).collect::<HashSet<_>>();
        let arcs = |u: &Ui| {
            u.cfg.arcs.iter().map(|a| (a.from.clone(), a.to.clone())).collect::<HashSet<_>>()
        };
        let only = |u: &Ui, other: &HashSet<String>| {
            u.nodes.iter().map(|n| n.id.clone()).filter(|id| !other.contains(id)).collect()
        };
        let (new_ids, old_ids) = (ids(self), ids(old));
        let (new_arcs, old_arcs) = (arcs(self), arcs(old));
        let parents = self.parents();
        let moved = |id: &String| match (self.center(id), old.center(id)) {
            (Some(a), Some(b)) => (a.0 - b.0).hypot(a.1 - b.1) > 0.5,
            _ => false,
        };
        Diff {
            moved: self
                .nodes
                .iter()
                .map(|n| n.id.clone())
                .filter(|id| !parents.contains(id) && moved(id))
                .collect(),
            added: only(self, &old_ids),
            removed: only(old, &new_ids),
            arcs_added: new_arcs.difference(&old_arcs).count(),
            arcs_removed: old_arcs.difference(&new_arcs).count(),
        }
    }

    fn center(&self, id: &str) -> Option<(f64, f64)> {
        self.eff_at(id).map(|at| self.at_px(at))
    }

    fn at_px(&self, at: [f64; 2]) -> (f64, f64) {
        let [w, h] = self.cell();
        (MARGIN + at[0] * w, MARGIN + at[1] * h)
    }

    /// The place a pixel point falls on (the inverse of `at_px`).
    fn px_at(&self, x: f64, y: f64) -> [f64; 2] {
        let [w, h] = self.cell();
        [(x - MARGIN) / w, (y - MARGIN) / h]
    }

    /// A key on the map. For the selected node: m move, c snap to the guide, Enter
    /// commit, Esc cancel, a an arrow from it to the node nearest the next click.
    /// x, twice: delete it, a node with its arrows or an arrow.
    /// i: add nodes by clicks, until Esc, Enter or another verb.
    /// False if it is none of these.
    fn key(&mut self, key: gtk::gdk::Key) -> bool {
        let selected = self.selected.clone();
        let adding = std::mem::take(&mut self.adding);
        let linking = std::mem::take(&mut self.linking);
        let deleting = self.deleting.take();
        let node = selected.as_ref().is_some_and(|id| self.nodes.iter().any(|n| n.id == *id));
        self.quiet();
        match (key.to_lower().to_unicode(), key) {
            (Some('i' | 'a' | 'x' | 'm' | 'c' | '\u{7f}'), _) if self.cfg.is_tree() => self.only_looked_at(),
            // (the second is Delete)
            (Some('i' | 'a' | 'x' | '\u{7f}'), _) if self.cfg.directed() => {
                self.notice = Some("nodes and arrows are not added or deleted in `direct`: view `map` or `color` first".into());
            }
            (Some('x' | '\u{7f}'), _) => match selected {
                None => self.notice = Some("x: select a node or an arrow first".into()),
                Some(_) if self.moving.is_some() || self.hub.is_none() => {}
                Some(id) if deleting.as_ref() == Some(&id) => {
                    self.emit(json!({"pane": "map", "on": "row.delete", "ids": [id]}));
                }
                Some(id) => self.ask_delete(id),
            },
            (Some('a'), _) => {
                if !node {
                    self.notice = Some("a: select a node first, the arrow starts there".into());
                } else if self.moving.is_none() {
                    self.linking = self.hub.is_some();
                }
            }
            (Some('i'), _) => {
                if self.moving.is_none() {
                    self.adding = self.hub.is_some(); // it names and keeps them
                }
            }
            (Some('m'), _) => {
                if let (Some(id), None, true) = (selected, &self.moving, node) {
                    self.move_from = self.at_of(&id);
                    self.moving = Some(self.at_field(&id)); // remember the original at
                }
            }
            (Some('c'), _) => {
                if let Some((id, at)) = selected.and_then(|id| Some((id.clone(), self.at_of(&id)?))) {
                    if self.moving.take().is_none() {
                        self.move_from = Some(at);
                    }
                    self.set_at(&id, self.guide().snap(at));
                    self.recompute_layout();
                    commit_move(self);
                }
            }
            (_, gtk::gdk::Key::Escape) => {
                if let (Some(orig), Some(id)) = (self.moving.take(), selected) {
                    self.set_at_field(&id, orig);
                    self.recompute_layout();
                }
            }
            (_, gtk::gdk::Key::Return) => {
                self.commit();
            }
            _ => {
                (self.adding, self.linking) = (adding, linking);
                return false;
            }
        }
        true
    }

    /// A click on the map: it ends a move or an arrow, else makes a node while adding, else
    /// selects the node there (also while adding: none is put on another).
    fn click(&mut self, x: f64, y: f64) {
        self.quiet();
        self.pointer = (x, y);
        if self.commit() {
            return;
        }
        if let (Some(to), Some(from)) = (self.link_target(), &self.selected) {
            // the node stays selected, for another one
            self.emit(json!({"pane": "map", "on": "arc.add", "from": from, "to": to}));
            self.linking = false;
            return;
        }
        let (wx, wy) = self.to_world(x, y);
        let hit = self.hit(wx, wy);
        if self.adding && hit.is_none() {
            let at = self.px_at(wx, wy).map(|v| (v * 1000.0).round() / 1000.0);
            self.emit(json!({"pane": "map", "on": "node.add", "at": at}));
            return;
        }
        self.selected = hit.or_else(|| self.hit_arrow(wx, wy));
        if let Some(id) = &self.selected {
            // the table has a row for what the part is of
            let row = self.part(id).map_or(id, |p| &p.row);
            self.emit(json!({"pane": "map", "on": "select", "id": row}));
        }
    }

    /// Say what the next `x` deletes, and mark it.
    fn ask_delete(&mut self, id: String) {
        let arrows: Vec<String> =
            self.cfg.arcs.iter().filter(|a| a.from == id || a.to == id).map(|a| a.id.clone()).collect();
        let mut text = format!("x again: delete {id}");
        if !arrows.is_empty() {
            let more = if arrows.len() > 6 { format!(" and {} more", arrows.len() - 6) } else { String::new() };
            text += &format!(" and its arrows {}{more}", arrows[..arrows.len().min(6)].join(", "));
        }
        if let Some(p) = self.nodes.iter().find(|n| n.id == id).and_then(|n| n.within.as_ref()) {
            text += &format!(", out of {p}");
        }
        self.notice = Some(text + "   (any other key: no)");
        self.marked = arrows;
        self.marked.push(id.clone());
        self.deleting = Some(id);
    }

    fn only_looked_at(&mut self) {
        self.notice = Some("this is the tree, only looked at: `tree` shows the map again".into());
    }

    /// The tree has come in the map's place, or the map again (`other`), in an area so large:
    /// the point that is here in the middle, if it is out of sight, or the map as it lay.
    fn turn(&mut self, other: bool, w: f64, h: f64) {
        if self.cfg.is_tree() {
            if other {
                self.map_view = Some((self.pan, self.zoom));
                self.show_all(w, h);
                // all of it, if that can still be read
                if self.zoom >= 0.6 {
                    return;
                }
                self.zoom = 1.0;
            }
            let Some((x, y)) = self.cfg.here.clone().and_then(|id| self.center(&id)) else { return };
            let (sx, sy) = (x * self.zoom + self.pan.0, y * self.zoom + self.pan.1);
            if other || !(0.0..w).contains(&sx) || !(0.0..h - 2.0 * NODE_R).contains(&sy) {
                self.pan = (w / 2.0 - x * self.zoom, h / 2.0 - y * self.zoom);
            }
        } else if let Some((pan, zoom)) = self.map_view.take() {
            (self.pan, self.zoom) = (pan, zoom);
        }
    }

    fn quiet(&mut self) {
        self.deleting = None;
        self.notice = None;
        self.marked.clear();
    }

    /// A def came with more sorts than the `former` ones: what the window keeps by
    /// name follows.
    fn take_names(&mut self, former: usize) {
        let new = self.cfg.sorted.split_off(former.min(self.cfg.sorted.len()));
        for s in &new {
            self.selected = self.selected.as_deref().map(|id| s.name(id));
            if let Some(o) = &mut self.overlay {
                o.map.rename(s);
            }
            if let Some(b) = self.before_place.take() {
                self.before_place = Some(b.into_iter().map(|(id, at)| (s.name(&id), at)).collect());
            }
        }
        self.cfg.sorted.extend(new);
    }

    /// Call what is here as the map does since `sorted`.
    fn rename(&mut self, sorted: &Sorted) {
        for n in &mut self.nodes {
            n.id = sorted.name(&n.id);
            n.within = n.within.as_deref().map(|w| sorted.name(w));
        }
        for a in &mut self.cfg.arcs {
            (a.id, a.from, a.to) = (sorted.name(&a.id), sorted.name(&a.from), sorted.name(&a.to));
        }
        self.recompute_layout();
    }

    /// End a move where the node is now. False if none is under way.
    fn commit(&mut self) -> bool {
        let moving = self.moving.take().is_some();
        if moving {
            // (the frames may need another cell now: the node stays where it was put)
            let center = |ui: &Ui| ui.selected.as_ref().and_then(|id| ui.center(id));
            let was = center(self);
            self.recompute_layout();
            self.sync_overlay();
            if let (Some(was), Some(now)) = (was, center(self)) {
                self.pan.0 += (was.0 - now.0) * self.zoom;
                self.pan.1 += (was.1 - now.1) * self.zoom;
            }
            commit_move(self);
        }
        moving
    }

    /// The pointer is here (screen pixels); true if something is drawn at it: a node
    /// being moved, or what a click would make.
    fn point(&mut self, x: f64, y: f64) -> bool {
        self.pointer = (x, y);
        let (Some(_), Some(id)) = (&self.moving, self.selected.clone()) else { return self.adding || self.linking };
        let (wx, wy) = self.to_world(x, y);
        self.set_at(&id, self.px_at(wx, wy));
        if self.cfg.directed() && self.part(&id).is_none() {
            self.recompute_layout(); // what is between follows
        }
        true
    }

    fn parents(&self) -> HashSet<String> {
        self.nodes.iter().filter_map(|n| n.within.clone()).collect()
    }

    /// The leaf node under a pixel point (containers, drawn as regions, are not
    /// hit here).
    fn hit(&self, x: f64, y: f64) -> Option<String> {
        let parents = self.parents();
        self.nodes.iter().rev().find_map(|n| {
            if n.hidden || parents.contains(&n.id) {
                return None;
            }
            let (cx, cy) = self.center(&n.id)?;
            (!self.outline(&n.id).clear((x - cx, y - cy), 0.0)).then(|| n.id.clone())
        })
    }

    /// The arrow under a pixel point; not in `direct`, where it is a node.
    fn hit_arrow(&self, x: f64, y: f64) -> Option<String> {
        if self.cfg.directed() {
            return None;
        }
        let far = |r: &route::Route| {
            let steps = (r.length() / 3.0).ceil().max(1.0) as usize;
            let on = (0..=steps).map(|i| r.at(r.length() * i as f64 / steps as f64).0);
            on.map(|(px, py)| (px - x).hypot(py - y)).fold(f64::MAX, f64::min)
        };
        let routes = self.routes();
        let near = self.cfg.arcs.iter().zip(&routes).filter_map(|(a, r)| Some((far(r.as_ref()?), &a.id)));
        near.filter(|(d, id)| *d <= 7.0 / self.zoom && !id.is_empty()).min_by(|a, b| a.0.total_cmp(&b.0)).map(|(_, id)| id.clone())
    }

    fn set_at(&mut self, id: &str, at: [f64; 2]) {
        self.set_at_field(id, Some(at));
    }

    /// Set a node's raw `at` field (`None` = let `place` position it again). A part
    /// has none: it keeps how far it is from its own place.
    fn set_at_field(&mut self, id: &str, at: Option<[f64; 2]>) {
        let Some(n) = self.nodes.iter_mut().find(|n| n.id == id) else { return };
        match (&mut n.part, self.base.get(id)) {
            (Some(part), Some(base)) => {
                let by = |i: usize| at.map_or(0.0, |at| ((at[i] - base[i]) * 1000.0).round() / 1000.0);
                part.by = [by(0), by(1)];
                self.placed.insert(id.into(), [base[0] + part.by[0], base[1] + part.by[1]]);
            }
            _ => n.at = at,
        }
    }

    fn at_field(&self, id: &str) -> Option<[f64; 2]> {
        let n = self.nodes.iter().find(|n| n.id == id)?;
        if n.part.is_some() { self.eff_at(id) } else { n.at }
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

/// The uses and the columns that each gives to the rows (`uses.json`), in its order.
fn given_columns() -> Vec<(String, Vec<String>)> {
    let uses: Vec<serde_json::Value> = serde_json::from_str(USES).expect("uses.json is ours");
    let own = |u: &serde_json::Value| {
        let all = u["columns"].as_object().into_iter().flatten();
        all.filter(|(_, c)| c["for"] != json!("map")).map(|(name, _)| name.clone()).collect()
    };
    uses.iter().map(|u| (u["name"].as_str().unwrap_or_default().to_string(), own(u))).collect()
}

/// The shown columns of a view and of those it stands on: name, function and what of.
fn shown_columns(view: &str) -> Vec<(String, (String, Vec<String>))> {
    #[derive(serde::Deserialize)]
    struct Use {
        name: String,
        on: String,
        shown: HashMap<String, Shown>,
    }
    #[derive(serde::Deserialize)]
    struct Shown {
        r#fn: String,
        of: Vec<String>,
    }
    let mut uses: Vec<Use> = serde_json::from_str(USES).expect("uses.json is ours");
    let mut out = Vec::new();
    for name in view.split('+') {
        let mut at = name.to_string();
        // (one that two of them stand on is taken once)
        while let Some(i) = uses.iter().position(|u| u.name == at) {
            let u = uses.swap_remove(i);
            out.extend(u.shown.into_iter().map(|(name, s)| (name, (s.r#fn, s.of))));
            at = u.on;
        }
    }
    out
}

/// A box in world pixels.
#[derive(Clone, Copy, Debug)]
struct Rect {
    x0: f64,
    y0: f64,
    x1: f64,
    y1: f64,
}

impl Rect {
    fn join(&self, o: &Rect) -> Rect {
        Rect {
            x0: self.x0.min(o.x0),
            y0: self.y0.min(o.y0),
            x1: self.x1.max(o.x1),
            y1: self.y1.max(o.y1),
        }
    }

    fn meets(&self, o: &Rect) -> bool {
        self.x0 < o.x1 && o.x0 < self.x1 && self.y0 < o.y1 && o.y0 < self.y1
    }
}

/// A context to measure text with, outside a draw.
fn measure() -> Option<Context> {
    let s = gtk::cairo::ImageSurface::create(gtk::cairo::Format::A8, 1, 1).ok()?;
    Context::new(&s).ok()
}

/// Choose the map's text face, and give the width of `s` in it.
fn text_width(cr: &Context, font: &str, s: &str, bold: bool) -> f64 {
    let weight = if bold { FontWeight::Bold } else { FontWeight::Normal };
    cr.select_font_face(font, FontSlant::Normal, weight);
    cr.set_font_size(11.0);
    cr.text_extents(s).map(|e| e.width()).unwrap_or(0.0)
}

/// Where a node's text goes: whether the id fits in the circle, and the lines
/// under it (text, bold). Every node is one size, so a long id goes below.
fn node_text<'a>(
    cr: &Context,
    font: &str,
    id: &'a str,
    label: Option<&'a str>,
) -> (bool, Vec<(&'a str, bool)>) {
    let inside = text_width(cr, font, id, true) <= 2.0 * NODE_R - 6.0;
    let mut under = Vec::new();
    if !inside {
        under.extend(wrap(cr, font, id, true).into_iter().map(|l| (l, true)));
    }
    let label = label.filter(|l| !l.is_empty()).map(|l| wrap(cr, font, l, false));
    under.extend(label.into_iter().flatten().map(|l| (l, false)));
    (inside, under)
}

/// A text in lines of up to `LINE_MAX`, broken after a space or a mark if there is
/// one in the line's second half.
fn wrap<'a>(cr: &Context, font: &str, text: &'a str, bold: bool) -> Vec<&'a str> {
    let mut lines = Vec::new();
    let mut rest = text;
    // a little over, and it stays whole: no line of one bracket
    while text_width(cr, font, rest, bold) > LINE_MAX + 24.0 {
        let ends: Vec<usize> = rest.char_indices().map(|(i, c)| i + c.len_utf8()).collect();
        let fit = ends.partition_point(|e| text_width(cr, font, &rest[..*e], bold) <= LINE_MAX).max(1);
        let mark = |e: &&usize| rest[..**e].ends_with([' ', '_', '.', '/', '・', '、', '：', '→']);
        let end = *ends[fit / 2..fit].iter().rev().find(mark).unwrap_or(&ends[fit - 1]);
        lines.push(rest[..end].trim_end());
        rest = rest[end..].trim_start();
    }
    lines.push(rest);
    lines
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

/// What the picture is made of, one laid over another. Only `Graph` and its
/// `Regions` are the map; the others are laid with it to look at: a pointer or a
/// key never acts on them, and no node's place depends on them.
#[derive(Clone, Copy, Debug, PartialEq)]
enum Layer {
    /// the grid lines or the rings (guide.rs)
    Guide,
    /// the containers
    Regions,
    /// the compared version, faintly, with what is gone from it ringed
    Version,
    /// the arcs and nodes, with the new ones ringed when comparing
    Graph,
    /// the logged moves
    Moves,
}

/// The layers in the window, bottom first, and those a reflected SVG keeps.
const LAYERS: [Layer; 5] = [Layer::Guide, Layer::Regions, Layer::Version, Layer::Graph, Layer::Moves];
const REFLECTED: [Layer; 3] = [Layer::Guide, Layer::Regions, Layer::Graph];

fn draw(ui: &Ui, cr: &Context, w: i32, h: i32, layers: &[Layer]) {
    // background fills the whole widget (screen space)
    cr.set_source_rgb(0.039, 0.059, 0.051);
    let _ = cr.paint();

    // the layers are drawn in world coordinates, under the view transform
    let _ = cr.save();
    cr.translate(ui.pan.0, ui.pan.1);
    cr.scale(ui.zoom, ui.zoom);
    let view = (ui.to_world(0.0, 0.0), ui.to_world(w as f64, h as f64));
    let compared = layers.contains(&Layer::Version).then_some(ui.overlay.as_ref()).flatten();
    let diff = compared.map(|o| ui.diff_from(&o.map));
    for layer in layers {
        match layer {
            Layer::Guide => ui.guide().draw(cr, |at| ui.at_px(at), view, ui.zoom),
            Layer::Regions => draw_regions(ui, cr),
            Layer::Version => {
                if let (Some(o), Some(diff)) = (compared, &diff) {
                    cr.push_group();
                    draw_regions(&o.map, cr);
                    draw_graph(&o.map, cr);
                    if cr.pop_group_to_source().is_ok() {
                        let _ = cr.paint_with_alpha(0.35);
                    }
                    draw_rings(&o.map, cr, &diff.removed, (0.898, 0.376, 0.376)); // red
                }
            }
            Layer::Graph => {
                draw_graph(ui, cr);
                if let Some(here) = &ui.cfg.here {
                    draw_here(ui, cr, here);
                }
                if let Some(diff) = &diff {
                    draw_rings(ui, cr, &diff.added, (0.341, 0.851, 0.545)); // green
                }
            }
            Layer::Moves => {
                for m in ui.show_moves.then(|| ui.moves()).unwrap_or_default() {
                    draw_move(cr, ui.at_px(m.from), ui.at_px(m.to), ui.outline(&m.id));
                }
            }
        }
    }
    let _ = cr.restore();
}

/// The comparison and the moves in numbers, in screen space over the picture.
fn draw_notes(ui: &Ui, cr: &Context, h: f64) {
    cr.select_font_face(&ui.font, FontSlant::Normal, FontWeight::Normal);
    cr.set_font_size(12.0);
    if ui.alone {
        cr.set_source_rgb(0.898, 0.376, 0.376);
        cr.move_to(10.0, h - 12.0);
        let _ = cr.show_text("no hub: commands do nothing, and moves are not saved");
    }
    cr.set_source_rgb(0.890, 0.698, 0.290);
    let view = (ui.cfg.view != USUAL).then(|| format!("view: {}", ui.cfg.view.replace('+', " + ")));
    let looked: Vec<String> = view.into_iter().chain(ui.cfg.says_hidden()).collect();
    if !looked.is_empty() && !ui.alone {
        cr.move_to(10.0, h - 12.0);
        let _ = cr.show_text(&looked.join("    "));
    }
    if let Some(text) = ui
        .notice
        .as_deref()
        .or(ui.adding.then_some("add: click to make a node, Esc to end"))
        .or(ui.linking.then_some("arrow: click by the node it goes to, Esc to cancel"))
    {
        cr.move_to(10.0, h - 28.0);
        let _ = cr.show_text(text);
    }
    let missing = ui.icons_missing();
    if !missing.is_empty() {
        cr.move_to(10.0, h - 44.0);
        let _ = cr.show_text(&format!("no such icon: {}", missing.join(", ")));
    }
    if let (Some(to), Some(from)) = (ui.link_target(), &ui.selected) {
        // the arrow the next click would make, as it would lie
        let mut arcs: Vec<_> = ui.cfg.arcs.iter().map(|a| (a.from.as_str(), a.to.as_str())).collect();
        arcs.push((from, &to));
        let _ = cr.save();
        cr.translate(ui.pan.0, ui.pan.1);
        cr.scale(ui.zoom, ui.zoom);
        if let Some(Some(route)) = ui.routes_of(arcs).pop() {
            cr.set_line_width(1.4);
            cr.set_dash(&[4.0, 4.0], 0.0);
            draw_line(cr, &route, ui.ends(from, &to), false, true);
        }
        draw_rings(ui, cr, &[to], (0.890, 0.698, 0.290));
        let _ = cr.restore();
    }
    draw_marked(ui, cr);
    if ui.adding {
        // where the next click would make it
        cr.new_path();
        cr.arc(ui.pointer.0, ui.pointer.1, NODE_R * ui.grown * ui.zoom, 0.0, TAU);
        cr.set_line_width(RING);
        cr.set_dash(&[4.0, 4.0], 0.0);
        let _ = cr.stroke();
        cr.set_dash(&[], 0.0);
    }
    if ui.show_moves {
        let since = ui.moves_base.map_or("in the log".into(), |(s, _)| format!("since version {s}"));
        cr.move_to(10.0, 38.0);
        let _ = cr.show_text(&format!("moves {since}: {}", ui.moves().len()));
    }
    if let Some(o) = &ui.overlay {
        let d = ui.diff_from(&o.map);
        cr.move_to(10.0, 20.0);
        let _ = cr.show_text(&format!(
            "vs version {}: {} moved, nodes +{} -{}, arcs +{} -{}",
            o.seq,
            d.moved.len(),
            d.added.len(),
            d.removed.len(),
            d.arcs_added,
            d.arcs_removed
        ));
    }
}

/// What the word is about: its nodes ringed, its arrows drawn over.
fn draw_marked(ui: &Ui, cr: &Context) {
    let _ = cr.save();
    cr.translate(ui.pan.0, ui.pan.1);
    cr.scale(ui.zoom, ui.zoom);
    draw_rings(ui, cr, &ui.marked, (0.898, 0.376, 0.376)); // red
    if !ui.marked.is_empty() {
        cr.set_line_width(2.4);
        for (a, route) in ui.cfg.arcs.iter().zip(ui.routes()) {
            if let Some(route) = route.filter(|_| ui.marked.contains(&a.id)) {
                draw_line(cr, &route, ui.ends(&a.from, &a.to), a.both, a.head);
            }
        }
    }
    let _ = cr.restore();
    cr.set_source_rgb(0.890, 0.698, 0.290);
}

/// A logged move: an amber arrow from a dot where the node was to the rim of
/// where it went.
fn draw_move(cr: &Context, (x1, y1): (f64, f64), (x2, y2): (f64, f64), there: Outline) {
    let (dx, dy) = (x2 - x1, y2 - y1);
    let len = dx.hypot(dy);
    if len < 1.0 {
        return;
    }
    let (ux, uy) = (dx / len, dy / len);
    // a short move would end behind its start: draw it to the centre instead
    let rim = there.reach((ux, uy));
    let stop = if len > rim + 12.0 { rim + 2.0 } else { 0.0 };
    let (ex, ey) = (x2 - ux * stop, y2 - uy * stop);
    let (bx, by) = (ex - ux * 9.0, ey - uy * 9.0);

    cr.set_source_rgb(0.890, 0.698, 0.290);
    cr.new_path();
    cr.arc(x1, y1, 3.0, 0.0, TAU);
    let _ = cr.fill();
    cr.set_line_width(2.0);
    cr.move_to(x1, y1);
    cr.line_to(bx, by);
    let _ = cr.stroke();
    cr.move_to(ex, ey);
    cr.line_to(bx - uy * 5.0, by + ux * 5.0);
    cr.line_to(bx + uy * 5.0, by - ux * 5.0);
    cr.close_path();
    let _ = cr.fill();
}

/// The point of the tree that the map is at: a light round it.
fn draw_here(ui: &Ui, cr: &Context, id: &str) {
    let Some(c) = ui.center(id) else { return };
    for (width, alpha) in [(14.0, 0.18), (7.0, 0.35), (2.4, 1.0)] {
        cr.set_source_rgba(0.890, 0.698, 0.290, alpha); // amber
        cr.set_line_width(width);
        ui.outline(id).trace(cr, c, 5.0);
        let _ = cr.stroke();
    }
}

/// A ring around each named node (containers, drawn as regions, have none).
fn draw_rings(ui: &Ui, cr: &Context, ids: &[String], (r, g, b): (f64, f64, f64)) {
    let parents = ui.parents();
    cr.set_source_rgb(r, g, b);
    cr.set_line_width(2.0);
    for id in ids.iter().filter(|id| !parents.contains(*id)) {
        if let Some(c) = ui.center(id) {
            ui.outline(id).trace(cr, c, 6.5);
            let _ = cr.stroke();
        }
    }
}

/// The background, which a node's circle is filled with; a container's, and its edge; an arrow.
const GROUND: (f64, f64, f64) = (0.039, 0.059, 0.051);
const WITHIN: (f64, f64, f64) = (0.067, 0.137, 0.102);
const EDGE: (f64, f64, f64) = (0.141, 0.290, 0.216);
const LINE_GREY: (f64, f64, f64) = (0.541, 0.659, 0.604);

/// What a line of an object's label is called in an SVG: `n1.label`, then `n1.label.2` …
fn label_id(id: &str, line: usize) -> String {
    if line == 0 { format!("{id}.label") } else { format!("{id}.label.{}", line + 1) }
}

/// Containment regions: a parent shown as a shaded box around its children.
fn draw_regions(ui: &Ui, cr: &Context) {
    for (p, Rect { x0, y0, x1, y1 }) in ui.regions() {
        marks::open(cr, &p, WITHIN, EDGE);
        cr.rectangle(x0, y0, x1 - x0, y1 - y0);
        cr.set_source_rgb(WITHIN.0, WITHIN.1, WITHIN.2);
        let _ = cr.fill_preserve();
        cr.set_source_rgb(EDGE.0, EDGE.1, EDGE.2);
        cr.set_line_width(1.0);
        let node = ui.nodes.iter().find(|n| n.id == p);
        // (one that is marked `whole` has a line that is whole)
        if !node.is_some_and(Node::is_whole) {
            cr.set_dash(&[2.0, 4.0], 0.0);
        }
        let _ = cr.stroke();
        cr.set_dash(&[], 0.0);
        cr.select_font_face(&ui.font, FontSlant::Normal, FontWeight::Normal);
        cr.set_font_size(11.0);
        cr.set_source_rgb(0.34, 0.85, 0.55);
        cr.move_to(x0 + 6.0, y0 + 14.0);
        let title = node.map_or(p.as_str(), |n| ui.title(n));
        marks::words(cr, &format!("{p}.label"), title, (&ui.font, false), None);
        marks::close(cr);
    }
}

/// The arcs, and the nodes over them.
fn draw_graph(ui: &Ui, cr: &Context) {
    let ruler = measure();
    let parents = ui.parents();
    let routes = ui.routes();
    let within = ui.within();
    for (a, route) in ui.cfg.arcs.iter().zip(&routes) {
        // in `direct` containment is an arc too, but its region says it
        if ui.cfg.directed() && within.get(&a.to) == Some(&a.from) {
            continue;
        }
        if let Some(route) = route {
            let ends = ui.ends(&a.from, &a.to);
            if !a.id.is_empty() && ui.selected.as_ref() == Some(&a.id) {
                cr.set_source_rgba(0.890, 0.698, 0.290, 0.55); // amber, as a node's ring
                cr.set_line_width(6.0);
                draw_line(cr, route, ends, false, false);
            }
            marks::open(cr, &a.id, LINE_GREY, LINE_GREY);
            draw_arc(cr, route, ends, a, ui.cell()[0].max(16.0));
            marks::close(cr);
        }
    }

    // nodes (a container is drawn as its region above, not as a circle)
    for n in &ui.nodes {
        if n.hidden || parents.contains(&n.id) {
            continue;
        }
        let Some(c) = ui.center(&n.id) else { continue };
        marks::open(cr, &n.id, GROUND, rgb(&n.color));
        draw_one(ui, cr, ruler.as_ref().unwrap_or(cr), n, c);
        marks::close(cr);
    }
    draw_arc_texts(ui, cr, &routes);
}

/// A node about its centre, as the view has it.
fn draw_one(ui: &Ui, cr: &Context, ruler: &Context, n: &Node, c: (f64, f64)) {
    let sel = ui.selected.as_deref() == Some(n.id.as_str());
    if n.is_whole() {
        // a second line round it; the picture says no more than that it is one whole
        let (r, g, b) = rgb(&n.color);
        cr.set_source_rgb(r, g, b);
        cr.set_line_width(1.0);
        ui.outline(&n.id).trace(cr, c, 3.5);
        let _ = cr.stroke();
    }
    if let Outline::Box(half) = ui.outline(&n.id) {
        return draw_frame(cr, ruler, c, half, n, &ui.font, sel);
    }
    if ui.has_uids() {
        return draw_uid(cr, c, NODE_R * ui.grown, n, ui.icon_of(n), &ui.font, sel);
    }
    // in the tree what is said begins with the id; the picture says of what kind it is
    if let Some(picture) = n.icon.as_deref().filter(|_| ui.cfg.is_tree()).and_then(icon::picture) {
        draw_ring(cr, c, NODE_R, n, sel);
        let (red, green, blue) = rgb(&n.color);
        cr.set_source_rgb(red, green, blue);
        let _ = picture.draw(cr, c, icon::SIZE);
        return draw_under(cr, c, &n.id, &[(n.label.as_deref().unwrap_or(&n.id), false)], &ui.font);
    }
    draw_node(cr, ruler, c, n, &ui.font, sel);
}

fn draw_arc(cr: &Context, route: &route::Route, ends: [Outline; 2], arc: &ArcDef, cell: f64) {
    cr.set_source_rgb(LINE_GREY.0, LINE_GREY.1, LINE_GREY.2);
    cr.set_line_width(if arc.thick { 2.8 } else { 1.4 });
    if arc.dash {
        cr.set_dash(&[5.0, 4.0], 0.0);
    }
    marks::name(cr, &format!("{}.line", arc.id));
    draw_line(cr, route, ends, arc.both, arc.head);

    // ticks: one per cell crossed, a short perpendicular mark
    cr.set_line_width(1.4);
    let len = route.length();
    let mut d = cell;
    let end = if let Outline::Circle(r) = ends[1] { r } else { NODE_R };
    while d < len - end {
        let ((x, y), (ux, uy)) = route.at(d);
        cr.move_to(x + uy * 3.0, y - ux * 3.0);
        cr.line_to(x - uy * 3.0, y + ux * 3.0);
        let _ = cr.stroke();
        d += cell;
    }
}

/// An arrow's line between the rims, as the pen is set, and its heads.
fn draw_line(cr: &Context, route: &route::Route, [start, end]: [Outline; 2], both: bool, head: bool) {
    let tip = |head: bool| if head { 6.0 } else { 0.0 };
    let line = route.between(|p| start.clear(p, tip(both)), |p| end.clear(p, tip(head)));
    cr.new_path();
    for (x, y) in &line {
        cr.line_to(*x, *y);
    }
    let _ = cr.stroke();
    cr.set_dash(&[], 0.0);
    if let (true, [.., p, q]) = (head, line.as_slice()) {
        draw_head(cr, *q, *p);
    }
    if let (true, [p, q, ..]) = (both, line.as_slice()) {
        draw_head(cr, *p, *q);
    }
}

/// An arrow's head: its point, and where the line comes from.
fn draw_head(cr: &Context, (x, y): (f64, f64), from: (f64, f64)) {
    let len = (x - from.0).hypot(y - from.1).max(1e-6);
    let (ux, uy) = ((x - from.0) / len, (y - from.1) / len);
    let (bx, by) = (x - ux * 7.0, y - uy * 7.0);
    cr.new_path();
    cr.move_to(x, y);
    cr.line_to(bx - uy * 4.0, by + ux * 4.0);
    cr.line_to(bx + uy * 4.0, by - ux * 4.0);
    cr.close_path();
    let _ = cr.fill();
}

/// What the arcs say, over them and the nodes.
fn draw_arc_texts(ui: &Ui, cr: &Context, routes: &[Option<route::Route>]) {
    cr.select_font_face(&ui.font, FontSlant::Normal, FontWeight::Normal);
    for (id, b, lines) in ui.arc_texts(routes).0 {
        cr.set_source_rgba(0.039, 0.059, 0.051, 0.85);
        cr.rectangle(b.x0, b.y0, b.x1 - b.x0, b.y1 - b.y0);
        let _ = cr.fill();
        cr.set_source_rgb(0.890, 0.698, 0.290);
        for (i, line) in lines.iter().enumerate() {
            cr.move_to(b.x0 + 3.0, b.y0 + LINE * (i + 1) as f64 - 2.0);
            marks::words(cr, &label_id(id, i), line, (&ui.font, false), None);
        }
    }
}

/// A node in `text`: its words, and its identity arrow round them.
fn draw_frame(cr: &Context, ruler: &Context, c: (f64, f64), half: [f64; 2], n: &Node, font: &str, selected: bool) {
    cr.new_path();
    if selected {
        Outline::Box(half).trace(cr, c, 3.5);
        cr.set_source_rgb(0.890, 0.698, 0.290); // amber ring
        cr.set_line_width(2.0);
        let _ = cr.stroke();
    }
    Outline::Box(half).trace(cr, c, 0.0);
    cr.set_source_rgb(0.039, 0.059, 0.051);
    let _ = cr.fill();
    let (r, g, b) = rgb(&n.color);
    let (line, [tip, from]) = Outline::round(half, c);
    cr.set_source_rgb(r, g, b);
    cr.set_line_width(RING);
    for (x, y) in line {
        cr.line_to(x, y);
    }
    let _ = cr.stroke();
    marks::name(cr, &format!("{}.head", n.id));
    draw_head(cr, tip, from);

    let lines = wrap(ruler, font, n.words(), true);
    let top = c.1 - LINE * lines.len() as f64 / 2.0;
    cr.set_source_rgb(0.812, 0.914, 0.859);
    for (i, line) in lines.into_iter().enumerate() {
        cr.move_to(c.0 - text_width(cr, font, line, true) / 2.0, top + LINE * (i + 1) as f64 - 3.0);
        marks::words(cr, &label_id(&n.id, i), line, (font, true), None);
    }
}

/// A node in `uid`: its id over the first of its name, and in `icon` its picture
/// between them, in the node's colour.
fn draw_uid(cr: &Context, (cx, cy): (f64, f64), r: f64, n: &Node, icon: Option<&str>, font: &str, selected: bool) {
    draw_ring(cr, (cx, cy), r, n, selected);
    let (id, name) = outline::uid(&n.id, n.name.as_deref());
    let (red, green, blue) = rgb(&n.color);
    cr.set_source_rgb(red, green, blue);
    let drawn = icon.and_then(icon::picture).is_some_and(|p| p.draw(cr, (cx, cy), icon::SIZE).is_ok());
    let (at_id, at_name) = (format!("{}.id", n.id), label_id(&n.id, 0));
    let rows = match (drawn, name.is_empty()) {
        (true, _) => vec![(at_id, id, -icon::SIZE / 2.0 - 3.0), (at_name, name, icon::SIZE / 2.0 + LINE - 3.0)],
        (false, true) => vec![(at_id, id, 4.0)],
        (false, false) => vec![(at_id, id, -3.0), (at_name, name, LINE - 3.0)],
    };
    cr.set_source_rgb(0.812, 0.914, 0.859);
    for (at, text, down) in rows {
        cr.move_to(cx - text_width(cr, font, &text, true) / 2.0, cy + down);
        marks::words(cr, &at, &text, (font, true), None);
    }
}

/// A node's circle: its identity arrow.
fn draw_ring(cr: &Context, (cx, cy): (f64, f64), radius: f64, n: &Node, selected: bool) {
    if selected {
        cr.new_path(); // text drawn before leaves a point, which the arc would start from
        cr.arc(cx, cy, radius + 3.5, 0.0, 2.0 * PI);
        cr.set_source_rgb(0.890, 0.698, 0.290); // amber ring
        cr.set_line_width(2.0);
        let _ = cr.stroke();
    }

    // once round, and back to where it starts. The gap is at
    // the top, between the two feet of an arrow that is a loop over the node.
    let (r, g, b) = rgb(&n.color);
    cr.new_path();
    cr.arc(cx, cy, radius, 0.0, 2.0 * PI);
    cr.set_source_rgb(0.039, 0.059, 0.051);
    let _ = cr.fill();
    cr.set_source_rgb(r, g, b);
    cr.set_line_width(RING);
    let rim = |a: f64| (cx + radius * a.cos(), cy + radius * a.sin());
    let (start, end) = (-PI * 0.36, PI * 1.40);
    cr.arc(cx, cy, radius, start, end);
    let _ = cr.stroke();
    let on = |px: f64| px / radius; // the head is one size, whatever the circle's
    marks::name(cr, &format!("{}.head", n.id));
    draw_head(cr, rim(end + on(6.08)), rim(end - on(0.8)));
}

fn draw_node(cr: &Context, ruler: &Context, (cx, cy): (f64, f64), n: &Node, font: &str, selected: bool) {
    let id = n.id.as_str();
    draw_ring(cr, (cx, cy), NODE_R, n, selected);

    // measured as `fit` does, whatever this draws on, so a borderline id is in
    // the same place in the window and in a reflected SVG
    let (inside, under) = node_text(ruler, font, id, n.label.as_deref());
    if inside {
        let w = text_width(cr, font, id, true);
        cr.set_source_rgb(0.812, 0.914, 0.859);
        cr.move_to(cx - w / 2.0, cy + 4.0);
        marks::words(cr, &format!("{id}.id"), id, (font, true), None);
    }
    draw_under(cr, (cx, cy), id, &under, font);
}

/// Lines of text below a circle, bold or not.
fn draw_under(cr: &Context, (cx, cy): (f64, f64), id: &str, under: &[(&str, bool)], font: &str) {
    let ids = under.iter().filter(|(_, bold)| *bold).count(); // an id too long for the circle
    for (i, &(text, bold)) in under.iter().enumerate() {
        let (x, y) = (cx - text_width(cr, font, text, bold) / 2.0, cy + NODE_R + LINE * (i + 1) as f64);
        let name = if bold { format!("{id}.id") } else { label_id(id, i - ids) };
        cr.move_to(x, y);
        cr.set_source_rgb(0.812, 0.914, 0.859);
        // a rim of the background, so an arc behind does not cross the letters
        marks::words(cr, &name, text, (font, bold), Some(GROUND));
    }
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

/// The table pane: a tag over a VTE running VisiData on the node rows, under
/// tmux (docs/ui.md D-table-visidata), the same file the map draws from.
fn table_pane(nodes_path: &Path) -> (GtkBox, vte::Terminal) {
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
    (b, term)
}

/// The table's tmux session, one for each map.
fn table_session() -> String {
    format!("flagman-table{}", hub::map_key())
}

/// What the table's session was started with: the plugin's text, the rows, the
/// hub. A session that outlived its window is taken up again only if all are the
/// same; another plugin or hub would leave the table deaf.
fn table_stamp(config: &str, nodes: &str) -> String {
    use std::hash::{DefaultHasher, Hash, Hasher};
    let mut h = DefaultHasher::new();
    std::fs::read_to_string(config).unwrap_or_default().hash(&mut h);
    nodes.hash(&mut h);
    std::env::var("FLAGMAN_HUB").unwrap_or_default().hash(&mut h);
    format!("{:016x}", h.finish())
}

/// End a table session started with something else (its edits are saved as made).
fn drop_stale_table(stamp: &str) {
    let tmux = |args: &[&str]| Command::new("tmux").args(args).output();
    let session = format!("={}", table_session());
    let there = tmux(&["has-session", "-t", &session]).is_ok_and(|o| o.status.success());
    if !there {
        return;
    }
    let had = tmux(&["show-environment", "-t", &session, "FLAGMAN_TABLE"]);
    let same = had.is_ok_and(|o| {
        String::from_utf8_lossy(&o.stdout).trim() == format!("FLAGMAN_TABLE={stamp}")
    });
    if !same {
        let _ = tmux(&["kill-session", "-t", &session]);
    }
}

/// Run `tmux new-session -A -s flagman-table visidata --config <plugin> <nodes>`
/// in the terminal; the plugin reloads the sheet when the file changes.
fn spawn_visidata(term: &vte::Terminal, nodes_path: &Path) -> Result<(), String> {
    let pty = vte::Pty::new_sync(vte::PtyFlags::DEFAULT, gtk::gio::Cancellable::NONE)
        .map_err(|e| e.to_string())?;
    let between = Between(pty.clone());
    let path = nodes_path.to_string_lossy().into_owned();
    let config = resolve_vd_config().to_string_lossy().into_owned();

    let stamp = table_stamp(&config, &path);
    drop_stale_table(&stamp);

    let mut c = Command::new("tmux");
    c.args(["new-session", "-A", "-s", &table_session(), "-e", &format!("FLAGMAN_TABLE={stamp}")]);
    // a tmux server already running does not pass our environment on
    if let Ok(hub) = std::env::var("FLAGMAN_HUB") {
        c.args(["-e", &format!("FLAGMAN_HUB={hub}")]);
    }
    c.args(["visidata", "--config", &config, &path]);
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
fn dispatch(ui: &Rc<RefCell<Ui>>, area: &DrawingArea, cmd: &Cmd) {
    if cmd.local && ui.borrow().cfg.is_tree() {
        ui.borrow_mut().only_looked_at();
        area.queue_draw();
        return;
    }
    if ["place", "unplace"].contains(&cmd.verb.as_str()) && ui.borrow().cfg.flows() {
        ui.borrow_mut().notice = Some("in `flow` the arrows give the places: move a point across them, or go `back`".into());
        area.queue_draw();
        return;
    }
    if cmd.local {
        match cmd.verb.as_str() {
            "reflect" => match reflect(&mut ui.borrow_mut()) {
                Ok(p) => eprintln!("flagman-window: reflected -> {}", p.display()),
                Err(e) => eprintln!("flagman-window: reflect failed: {e}"),
            },
            "fit" => {
                let mut u = ui.borrow_mut();
                if !u.fit_cell() {
                    eprintln!("flagman-window: fit: some nodes still overlap; move them apart");
                }
                u.show_all(area.width() as f64, area.height() as f64);
                // the hub keeps the size with the map
                u.emit(json!({"pane": "map", "on": "run", "verb": "cell", "args": {"cell": u.cfg.cell}}));
            }
            "place" => {
                let mut u = ui.borrow_mut();
                let to = u.place_on_guide().into_iter().map(|(id, at)| (id, Some(at))).collect();
                u.put_places(to);
                u.show_all(area.width() as f64, area.height() as f64);
            }
            // undone twice, it is placed again
            "unplace" => {
                let mut u = ui.borrow_mut();
                if let Some(mut to) = u.before_place.take() {
                    to.retain(|id, _| u.nodes.iter().any(|n| n.id == *id));
                    u.put_places(to);
                    u.show_all(area.width() as f64, area.height() as f64);
                }
            }
            "moves" => {
                let mut u = ui.borrow_mut();
                u.show_moves = !u.show_moves;
                u.rebase_moves();
            }
            other => eprintln!("flagman-window: no local verb {other}"),
        }
        area.queue_draw();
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
    // one goes there to edit (`back` may ask: then the hub calls to the command line)
    if ["go", "back"].contains(&cmd.verb.as_str()) {
        area.grab_focus();
    }
}

/// A dropdown's entry: its label and what it runs.
type Item = (String, Box<dyn Fn()>);

/// A reusable dropdown: a button holding a list; each item runs its callback.
/// The items are asked for each time it opens, so the list may change.
fn dropdown(title: &str, items: impl Fn() -> Vec<Item> + 'static) -> gtk::MenuButton {
    let mb = gtk::MenuButton::new();
    mb.set_label(title);
    // one popover for good, filled anew each time it opens, and closed once the click
    // on it has been handled
    let popover = gtk::Popover::new();
    mb.set_popover(Some(&popover));
    popover.connect_show(move |popover| {
        let list = GtkBox::new(Orientation::Vertical, 2);
        for (label, act) in items() {
            let item = gtk::Button::with_label(&label);
            item.add_css_class("flat");
            let (popover, act) = (popover.downgrade(), Rc::new(act));
            item.connect_clicked(move |_| {
                let (popover, act) = (popover.clone(), act.clone());
                glib::idle_add_local_once(move || {
                    if let Some(p) = popover.upgrade() {
                        p.popdown();
                    }
                    act();
                });
            });
            list.append(&item);
        }
        popover.set_child(Some(&list));
    });
    mb.set_valign(gtk::Align::Start);
    mb
}

/// The groups of the catalog, in its order, each a dropdown's: so a new command, or a
/// new group, is a line in `commands.json`.
fn groups(catalog: &[Cmd]) -> Vec<(String, Vec<Cmd>)> {
    let mut groups: Vec<(String, Vec<Cmd>)> = Vec::new();
    for cmd in catalog {
        match groups.iter_mut().find(|(name, _)| *name == cmd.group) {
            Some((_, of)) => of.push(cmd.clone()),
            None => groups.push((cmd.group.clone(), vec![cmd.clone()])),
        }
    }
    groups
}

/// The button pane: map-level commands, a dropdown for each group — the hub runs
/// them, or a `local` verb runs here. Per-element edits stay in the table and the map
/// (docs/ui.md#commands). Also what to call when the view may have changed: the `view`
/// button says which is shown.
fn button_pane(ui: Rc<RefCell<Ui>>, area: &DrawingArea) -> (GtkBox, Rc<dyn Fn()>) {
    let b = GtkBox::new(Orientation::Vertical, 0);
    b.add_css_class("pane");
    b.set_hexpand(true);
    b.set_vexpand(true);
    b.append(&tag("button", "2.1.1", "declarative · map commands"));

    // (they go to a second line where the column is narrow)
    let body = gtk::FlowBox::new();
    body.add_css_class("body");
    body.set_selection_mode(gtk::SelectionMode::None);
    body.set_max_children_per_line(8);
    body.set_hexpand(true);
    body.set_vexpand(true);
    body.set_valign(gtk::Align::Start);
    body.set_margin_top(8);
    body.set_margin_bottom(8);
    body.set_margin_start(8);
    body.set_margin_end(8);

    let mut view = None;
    for (name, of) in groups(&commands()) {
        let (ui, area, versions) = (ui.clone(), area.clone(), name == "versions");
        let button = dropdown(&name, move || {
            let mut items = command_items(&of, &ui, &area);
            if versions {
                items.extend(version_items(&ui, &area));
            }
            items
        });
        if name == "view" {
            view = Some(button.clone());
        }
        body.append(&button);
    }
    b.append(&body);

    let say: Rc<dyn Fn()> = Rc::new(move || {
        if let Some(button) = &view {
            button.set_label(&format!("view: {}", ui.borrow().cfg.view.replace('+', " + ")));
        }
    });
    say();
    (b, say)
}

/// The catalog as items to run: what the `commands` dropdown and the palette show.
fn command_items(catalog: &[Cmd], ui: &Rc<RefCell<Ui>>, area: &DrawingArea) -> Vec<Item> {
    catalog
        .iter()
        .filter(|cmd| !cmd.typed)
        .cloned()
        .map(|cmd| {
            let (ui, area) = (ui.clone(), area.clone());
            let label = cmd.label.clone();
            let act: Box<dyn Fn()> = Box::new(move || dispatch(&ui, &area, &cmd));
            (label, act)
        })
        .collect()
}

/// The palette pane: a line to type a command in. What fits is listed under it only
/// while something is typed (or after Down: everything), and the chosen row is what
/// Enter runs. Esc empties the line and goes back to the map. The rest of the pane is
/// free, for the dialogue. Returns the pane and the line.
/// What the hub last put there is typed by Tab (docs/ui.md#clip). A question of the hub's is
/// answered there too: while it is open the list has the answers, and Esc leaves it.
fn palette_pane(ui: Rc<RefCell<Ui>>, area: &DrawingArea) -> (GtkBox, gtk::SearchEntry, Rc<dyn Fn(LineMsg)>) {
    let b = GtkBox::new(Orientation::Vertical, 0);
    b.add_css_class("pane");
    b.set_hexpand(true);
    b.set_vexpand(true);
    b.append(&tag("palette", "2.2.1", "declarative · dialogue swaps in"));

    let entry = gtk::SearchEntry::new();
    entry.set_placeholder_text(Some(&hint(None)));
    entry.set_margin_top(8);
    entry.set_margin_bottom(8);
    entry.set_margin_start(8);
    entry.set_margin_end(8);
    b.append(&entry);

    let list = gtk::ListBox::new();
    list.add_css_class("palette");
    list.add_css_class("body");
    let scroll = gtk::ScrolledWindow::new();
    scroll.set_vexpand(true);
    scroll.set_child(Some(&list));
    scroll.set_visible(false);
    b.append(&scroll);

    let question = Label::new(None);
    question.set_xalign(0.0);
    question.add_css_class("question");
    question.set_wrap(true);
    question.set_wrap_mode(gtk::pango::WrapMode::WordChar);
    question.set_margin_start(8);
    question.set_margin_end(8);
    question.set_visible(false);
    b.insert_child_after(&question, Some(&entry));
    let asked: Rc<RefCell<Option<Ask>>> = Rc::default();
    let reply: Reply = {
        let (asked, question, ui) = (asked.clone(), question.clone(), ui.clone());
        Rc::new(move |number| {
            let Some(ask) = asked.borrow_mut().take() else { return };
            question.set_visible(false);
            ui.borrow().emit(json!({"pane": "palette", "on": "answer", "id": ask.id, "number": number}));
        })
    };

    // the items shown, in the list's order
    let shown: Rc<RefCell<Vec<Item>>> = Rc::default();

    let refresh: Rc<dyn Fn(bool)> = {
        let (list, entry, shown, area) =
            (list.clone(), entry.downgrade(), shown.clone(), area.clone());
        let (catalog, asked, reply) = (commands(), asked.clone(), reply.clone());
        Rc::new(move |all| {
            let Some(entry) = entry.upgrade() else { return };
            let query = entry.text();
            let mut items: Vec<Item> = Vec::new();
            if let Some(ask) = &*asked.borrow() {
                for (number, says) in ask.fitting(&query) {
                    let (reply, number) = (reply.clone(), number.clone());
                    items.push((format!("{number}: {says}"), Box::new(move || reply(Some(&number)))));
                }
            } else if all || !query.trim().is_empty() {
                items = command_items(&catalog, &ui, &area);
                items.extend(version_items(&ui, &area));
                items.retain(|(label, _)| matches(&query, label) || named(&query, label));
                items.sort_by_key(|(label, _)| !named(&query, label));
                if let Some(cmd) = typed(&catalog, &query) {
                    let (ui, area) = (ui.clone(), area.clone());
                    items.insert(0, (query.trim().to_string(), Box::new(move || dispatch(&ui, &area, &cmd))));
                }
            }
            list.remove_all();
            for (label, _) in &items {
                let row = Label::new(Some(label));
                row.set_xalign(0.0);
                list.append(&row);
            }
            list.select_row(list.row_at_index(0).as_ref());
            scroll.set_visible(!items.is_empty());
            *shown.borrow_mut() = items;
        })
    };

    // run a row, and empty the line for the next command. Not in the event itself: GTK
    // is then telling the very rows, and ends the program if they are gone.
    let run: Rc<dyn Fn(i32)> = {
        let (shown, refresh, entry) = (shown.clone(), refresh.clone(), entry.downgrade());
        Rc::new(move |index| {
            let (shown, refresh, entry) = (shown.clone(), refresh.clone(), entry.clone());
            glib::idle_add_local_once(move || {
                let item = {
                    let mut shown = shown.borrow_mut();
                    ((index as usize) < shown.len()).then(|| shown.swap_remove(index as usize))
                };
                let Some((_, act)) = item else { return };
                act();
                if let Some(entry) = entry.upgrade() {
                    entry.set_text("");
                }
                refresh(false);
            });
        })
    };

    {
        let refresh = refresh.clone();
        entry.connect_changed(move |_| refresh(false));
    }
    {
        let (list, run) = (list.clone(), run.clone());
        entry.connect_activate(move |_| {
            if let Some(row) = list.selected_row() {
                run(row.index());
            }
        });
    }
    {
        let (refresh, area) = (refresh.clone(), area.clone());
        let reply = reply.clone();
        entry.connect_stop_search(move |e| {
            reply(None);
            e.set_text("");
            refresh(false);
            area.grab_focus();
        });
    }
    list.connect_row_activated(move |_, row| run(row.index()));
    let clip: Rc<RefCell<Option<String>>> = Rc::default();
    let take: Rc<dyn Fn(LineMsg)> = {
        let (clip, entry, refresh) = (clip.clone(), entry.downgrade(), refresh.clone());
        Rc::new(move |msg: LineMsg| {
            let Some(entry) = entry.upgrade() else { return };
            let focus = match msg {
                LineMsg::Ask { ask, focus } => {
                    question.set_text(ask.as_ref().map_or("", |a| &a.text));
                    question.set_visible(ask.is_some());
                    *asked.borrow_mut() = ask;
                    // (what was half typed is no answer)
                    entry.set_text("");
                    refresh(false);
                    focus
                }
                LineMsg::Clip { clip: text, focus } => {
                    *clip.borrow_mut() = text;
                    focus
                }
            };
            let asks = asked.borrow().is_some();
            let says = if asks { "a number, Enter: 0   ( Esc leaves all as it was )".into() } else { hint(clip.borrow().as_deref()) };
            entry.set_placeholder_text(Some(&says));
            if focus {
                entry.grab_focus();
            }
        })
    };
    let line = entry.downgrade();
    on_keys(&entry, move |key, _| match key {
        // typed, not run: what it does is seen before Enter. (With nothing there, Tab goes on as ever.)
        gtk::gdk::Key::Tab => {
            let text = clip.borrow().clone();
            let (Some(line), Some(text)) = (line.upgrade(), text) else { return false };
            line.set_text(&text);
            line.set_position(-1);
            true
        }
        gtk::gdk::Key::Down if shown.borrow().is_empty() => {
            refresh(true);
            true
        }
        gtk::gdk::Key::Down => choose(&list, 1),
        gtk::gdk::Key::Up => choose(&list, -1),
        _ => false,
    });
    (b, entry, take)
}

/// The hub's word to the command line, and whether to go there now: a question, or none
/// any more; or what Tab types there.
#[derive(serde::Deserialize)]
#[serde(untagged)]
enum LineMsg {
    Ask {
        #[serde(deserialize_with = "Option::deserialize")]
        ask: Option<Ask>,
        #[serde(default)]
        focus: bool,
    },
    Clip {
        clip: Option<String>,
        #[serde(default)]
        focus: bool,
    },
}

/// Answers the open question: a number, or none to leave it.
type Reply = Rc<dyn Fn(Option<&str>)>;

/// A question answered by a number: whose it is, and what each number means.
#[derive(serde::Deserialize)]
struct Ask {
    id: String,
    text: String,
    choices: std::collections::BTreeMap<String, String>,
}

impl Ask {
    /// The answers that begin as typed; the first, 0, is what Enter gives when nothing is.
    fn fitting(&self, typed: &str) -> Vec<(&String, &String)> {
        self.choices.iter().filter(|(number, _)| number.starts_with(typed.trim())).collect()
    }
}

/// What the empty command line says.
fn hint(clip: Option<&str>) -> String {
    match clip {
        Some(text) => format!("Tab: {text}   ( ↓ lists all )"),
        None => "command   ( : from the map, ↓ lists all )".into(),
    }
}

/// A command that takes a word, as it was typed (`go icon`), with that word.
fn typed(catalog: &[Cmd], query: &str) -> Option<Cmd> {
    let (verb, word) = query.trim().split_once(char::is_whitespace)?;
    let mut cmd = catalog.iter().find(|c| c.typed && c.verb == verb.to_lowercase())?.clone();
    cmd.args = Some(json!({"text": word.trim()}));
    Some(cmd)
}

/// Whether a command is what was typed, whole, and does not only have it in it:
/// `view color`, or `color`, for `view: color`. Enter runs that one.
fn named(query: &str, label: &str) -> bool {
    let words = |s: &str| s.to_lowercase().replace([':', '+'], " ").split_whitespace().map(String::from).collect::<Vec<_>>();
    let query = words(query);
    query == words(label) || label.split_once(':').is_some_and(|(_, rest)| query == words(rest))
}

/// `:` on the map goes to the command line.
fn colon(area: &DrawingArea, ui: Rc<RefCell<Ui>>, line: &gtk::SearchEntry) {
    let keys = gtk::EventControllerKey::new();
    keys.set_propagation_phase(gtk::PropagationPhase::Capture);
    let line = line.downgrade();
    let map = area.downgrade();
    keys.connect_key_pressed(move |_, key, _, _| {
        if key != gtk::gdk::Key::colon || ui.borrow().moving.is_some() {
            return glib::Propagation::Proceed;
        }
        // as any other key it leaves what the map was asking
        ui.borrow_mut().key(key);
        if let (Some(line), Some(map)) = (line.upgrade(), map.upgrade()) {
            map.queue_draw();
            line.grab_focus();
        }
        glib::Propagation::Stop
    });
    area.add_controller(keys);
}

/// Give keys to `act` before the entry has them; it says which it took.
fn on_keys(
    entry: &gtk::SearchEntry,
    act: impl Fn(gtk::gdk::Key, gtk::gdk::ModifierType) -> bool + 'static,
) {
    let keys = gtk::EventControllerKey::new();
    keys.set_propagation_phase(gtk::PropagationPhase::Capture);
    keys.connect_key_pressed(move |_, key, _, state| {
        if act(key, state) {
            glib::Propagation::Stop
        } else {
            glib::Propagation::Proceed
        }
    });
    entry.add_controller(keys);
}

/// The dictionary pane: candidates for the table's current cell, opened by the
/// hub (Shift+Right in the table). Up / Down or a digit choose, typing narrows,
/// Enter or a click puts the word in the cell; Shift+Left or Esc leaves. Returns
/// the pane and what to call with the hub's messages.
fn dictionary_pane(ui: Rc<RefCell<Ui>>, table: &vte::Terminal) -> (GtkBox, Rc<dyn Fn(DictMsg)>) {
    let b = GtkBox::new(Orientation::Vertical, 0);
    b.add_css_class("pane");
    b.set_hexpand(true);
    b.set_vexpand(true);
    b.append(&tag("dictionary", "1.2.2", "declarative"));

    let title = Label::new(None);
    title.add_css_class("cell");
    title.set_xalign(0.0);
    title.set_wrap(true);
    title.set_margin_top(8);
    title.set_margin_start(10);
    title.set_margin_end(10);
    b.append(&title);

    let entry = gtk::SearchEntry::new();
    entry.set_margin_top(6);
    entry.set_margin_bottom(6);
    entry.set_margin_start(8);
    entry.set_margin_end(8);
    b.append(&entry);

    let list = gtk::ListBox::new();
    list.add_css_class("palette");
    list.add_css_class("body");
    let scroll = gtk::ScrolledWindow::new();
    scroll.set_vexpand(true);
    scroll.set_child(Some(&list));
    b.append(&scroll);

    const HINT: &str = "Shift+→ in the table opens this on its cell";
    title.set_text(HINT);
    entry.set_visible(false);

    // the open cell, and the words listed now (in the list's order)
    let open: Rc<RefCell<Option<DictDef>>> = Rc::default();
    let shown: Rc<RefCell<Vec<String>>> = Rc::default();

    // the cell's own value seeds the search, but narrows nothing until edited
    let refresh: Rc<dyn Fn()> = {
        let (open, shown, list, entry) =
            (open.clone(), shown.clone(), list.clone(), entry.downgrade());
        Rc::new(move || {
            let Some(entry) = entry.upgrade() else { return };
            list.remove_all();
            shown.borrow_mut().clear();
            let open = open.borrow();
            let Some(def) = open.as_ref() else { return };
            let text = entry.text();
            let query = if text == def.value { "" } else { text.as_str() };
            for c in narrowed(def, query) {
                let n = shown.borrow().len() + 1;
                // a row with a picture costs more to make
                if n > if def.few.is_some() { MOST_PICTURES } else { MOST_ROWS } {
                    let more = Label::new(Some("more: type to narrow"));
                    more.set_xalign(0.0);
                    let row = gtk::ListBoxRow::new();
                    row.set_child(Some(&more));
                    row.set_selectable(false);
                    row.set_activatable(false);
                    list.append(&row);
                    break;
                }
                let words = candidate_row(n, c, def.source == "colours");
                if def.source == "icons" {
                    list.append(&beside_picture(&c.word, &words));
                } else {
                    list.append(&words);
                }
                shown.borrow_mut().push(c.word.clone());
            }
            let current = shown.borrow().iter().position(|w| *w == def.value).unwrap_or(0);
            list.select_row(list.row_at_index(current as i32).as_ref());
        })
    };

    let emit = {
        let (ui, open) = (ui, open.clone());
        Rc::new(move |on: &str, value: Option<&str>| {
            if open.borrow().is_some() {
                ui.borrow().emit(json!({"pane": "dictionary", "on": on, "value": value}));
            }
        })
    };
    let pick = {
        let (shown, emit) = (shown.clone(), emit.clone());
        move |row: &gtk::ListBoxRow| {
            if let Some(word) = shown.borrow().get(row.index() as usize) {
                emit("pick", Some(word));
            }
        }
    };

    {
        let refresh = refresh.clone();
        entry.connect_changed(move |_| refresh());
    }
    {
        let (list, pick) = (list.clone(), pick.clone());
        entry.connect_activate(move |_| {
            if let Some(row) = list.selected_row() {
                pick(&row);
            }
        });
    }
    list.connect_row_activated(move |_, row| pick(row));
    {
        let emit = emit.clone();
        entry.connect_stop_search(move |_| emit("leave", None));
    }
    {
        let (list, open, field) = (list.clone(), open.clone(), entry.downgrade());
        on_keys(&entry, move |key, state| {
            let plain = !state.intersects(
                gtk::gdk::ModifierType::CONTROL_MASK | gtk::gdk::ModifierType::ALT_MASK,
            );
            match key {
                gtk::gdk::Key::Down => choose(&list, 1),
                gtk::gdk::Key::Up => choose(&list, -1),
                gtk::gdk::Key::Left if state.contains(gtk::gdk::ModifierType::SHIFT_MASK) => {
                    emit("leave", None);
                    true
                }
                // a digit chooses while nothing is typed; then it is text
                _ => {
                    let digit = key.to_unicode().and_then(|c| c.to_digit(10)).filter(|d| *d > 0);
                    let untouched = match (open.borrow().as_ref(), field.upgrade()) {
                        (Some(def), Some(e)) => e.text() == def.value,
                        _ => false,
                    };
                    match digit.and_then(|d| list.row_at_index(d as i32 - 1)) {
                        Some(row) if untouched && plain => {
                            list.select_row(Some(&row));
                            true
                        }
                        _ => false,
                    }
                }
            }
        });
    }

    let table = table.clone();
    let take: Rc<dyn Fn(DictMsg)> = Rc::new(move |msg| {
        match &msg.def {
            Some(d) if d.candidates.is_empty() => {
                title.set_text(&format!("{} · {}: nothing to offer", d.id, d.column));
            }
            Some(d) => title.set_text(&format!("{} · {}  ({})", d.id, d.column, d.source)),
            None => title.set_text(HINT),
        }
        let def = msg.def.filter(|d| !d.candidates.is_empty());
        let seed = def.as_ref().map(|d| d.value.clone()).unwrap_or_default();
        entry.set_visible(def.is_some());
        *open.borrow_mut() = def;
        entry.set_text(&seed);
        refresh();
        if msg.focus == "dictionary" {
            entry.grab_focus();
            entry.select_region(0, -1); // typing replaces the seed
        } else {
            table.grab_focus();
        }
    });
    (b, take)
}

/// A candidate's row: its number (while a digit reaches it), a dot of the colour
/// it names, the word, and its note.
fn candidate_row(n: usize, c: &Candidate, colour: bool) -> Label {
    let esc = |s: &str| glib::markup_escape_text(s).to_string();
    let number = if n < 10 { n.to_string() } else { " ".into() };
    let dot = if colour {
        let (r, g, b) = rgb(&c.word);
        let hex = |v: f64| (v * 255.0).round() as u8;
        format!("<span foreground=\"#{:02x}{:02x}{:02x}\">●</span> ", hex(r), hex(g), hex(b))
    } else {
        String::new()
    };
    let row = Label::new(None);
    row.set_markup(&format!(
        "<span alpha=\"50%\">{number}</span>  {dot}{}  <span alpha=\"60%\">{}</span>",
        if c.word.is_empty() { "—".into() } else { esc(&c.word) },
        esc(&c.note)
    ));
    row.set_xalign(0.0);
    row.set_ellipsize(gtk::pango::EllipsizeMode::End);
    row
}

/// A candidate's words, and before them the picture they name.
fn beside_picture(name: &str, words: &Label) -> GtkBox {
    let area = DrawingArea::new();
    area.set_content_width(icon::SIZE as i32);
    area.set_content_height(icon::SIZE as i32);
    let name = name.to_string();
    area.set_draw_func(move |_, cr, w, h| {
        if let Some(p) = icon::picture(&name) {
            cr.set_source_rgb(0.812, 0.914, 0.859);
            let _ = p.draw(cr, (w as f64 / 2.0, h as f64 / 2.0), icon::SIZE);
        }
    });
    let row = GtkBox::new(Orientation::Horizontal, 10);
    row.append(&area);
    row.append(words);
    row
}

/// Choose the row `step` away, stopping at either end. Always takes the key.
fn choose(list: &gtk::ListBox, step: i32) -> bool {
    let at = list.selected_row().map_or(-1, |r| r.index());
    if let Some(row) = list.row_at_index((at + step).max(0)) {
        list.select_row(Some(&row));
    }
    true
}

/// The candidates for what is typed: with nothing typed the few, where the hub says how
/// many; else those that match, and where there are few, first the names that begin so.
fn narrowed<'a>(def: &'a DictDef, query: &str) -> Vec<&'a Candidate> {
    let Some(few) = def.few else {
        return def.candidates.iter().filter(|c| matches(query, &format!("{} {}", c.word, c.note))).collect();
    };
    if query.trim().is_empty() {
        // the cell's own too: it is what is chosen until another is
        let own = def.candidates.iter().skip(few).find(|c| c.word == def.value);
        return def.candidates.iter().take(few).chain(own).collect();
    }
    let start = query.trim().to_lowercase();
    let mut found: Vec<_> = def.candidates.iter().filter(|c| matches(query, &c.word)).collect();
    found.sort_by_key(|c| (!c.word.to_lowercase().starts_with(&start), c.word.chars().count()));
    found
}

/// Whether a label has every word of the query, in any order and case.
fn matches(query: &str, label: &str) -> bool {
    let label = label.to_lowercase();
    query.to_lowercase().split_whitespace().all(|word| label.contains(word))
}

/// The versions of this map, newest first: each lays itself under the map to
/// compare; `compare: off` takes the comparison away.
fn version_items(ui: &Rc<RefCell<Ui>>, area: &DrawingArea) -> Vec<Item> {
    let item = |label: String, seq: Option<u64>| -> Item {
        let (ui, area) = (ui.clone(), area.clone());
        let act = move || {
            let overlay = seq.map(|s| load_version(&ui.borrow(), s)).transpose();
            match overlay {
                Ok(o) => {
                    let mut u = ui.borrow_mut();
                    u.overlay = o.map(Box::new);
                    u.sync_overlay();
                    u.rebase_moves();
                }
                Err(e) => eprintln!("flagman-window: compare failed: {e}"),
            }
            area.queue_draw();
        };
        (label, Box::new(act))
    };
    let u = ui.borrow();
    let mut seqs = version_seqs(&versions_dir(), &version_base(&u));
    seqs.reverse();
    let mut items = Vec::new();
    if u.overlay.is_some() {
        items.push(item("compare: off".into(), None));
    }
    items.extend(seqs.into_iter().map(|s| item(format!("compare: {s}"), Some(s))));
    items
}

/// Read version `seq` of the map back (its JSON is a map `def`).
fn load_version(ui: &Ui, seq: u64) -> Result<Overlay, String> {
    let path = versions_dir().join(format!("{}.{seq}.json", version_base(ui)));
    let src = std::fs::read_to_string(&path).map_err(|e| format!("{}: {e}", path.display()))?;
    let mut version = overlay_from(&src, seq, &ui.font).map_err(|e| format!("{}: {e}", path.display()))?;
    // sorted since it was made: by the names of now
    let made = made_at(&path).unwrap_or(0);
    for s in ui.cfg.sorted.iter().filter(|s| s.time > made) {
        version.map.rename(s);
    }
    Ok(version)
}

/// When a file was made, in ms.
fn made_at(path: &Path) -> Option<u64> {
    let made = std::fs::metadata(path).ok()?.modified().ok()?;
    Some(made.duration_since(std::time::UNIX_EPOCH).ok()?.as_millis() as u64)
}

fn overlay_from(src: &str, seq: u64, font: &str) -> Result<Overlay, String> {
    let def: HubDef = serde_json::from_str(src).map_err(|e| e.to_string())?;
    let map = Ui::new(def.cfg, def.nodes, font.to_string(), None);
    Ok(Overlay { seq, map })
}

/// The map pane: a tag over a cairo DrawingArea that draws the scene and reads
/// the select-then-verb interaction (docs/ui.md#d-map-interaction).
fn map_pane(ui: Rc<RefCell<Ui>>) -> (GtkBox, DrawingArea) {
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

    // scrollbars: they move the pan, and follow whatever else moves it
    let bars = [Orientation::Horizontal, Orientation::Vertical]
        .map(|o| gtk::Scrollbar::new(o, Some(&gtk::Adjustment::default())));
    for (i, bar) in bars.iter().enumerate() {
        let (ui, area) = (ui.clone(), area.clone());
        bar.adjustment().connect_value_changed(move |a| {
            let mut u = ui.borrow_mut();
            let pan = if i == 0 { &mut u.pan.0 } else { &mut u.pan.1 };
            if (*pan + a.value()).abs() > 0.01 {
                *pan = -a.value();
                area.queue_draw();
            }
        });
    }

    {
        let ui = ui.clone();
        let adjustments = bars.each_ref().map(|b| b.adjustment());
        area.set_draw_func(move |_, cr, w, h| {
            draw(&ui.borrow(), cr, w, h, &LAYERS);
            draw_notes(&ui.borrow(), cr, h as f64);
            // every change of the view is drawn: tell the bars, once this is done
            let (ui, adjustments) = (ui.clone(), adjustments.clone());
            glib::idle_add_local_once(move || {
                let pages = [w as f64, h as f64];
                let ranges = ui.borrow().scroll_ranges(pages[0], pages[1]);
                for ((a, (lower, upper, value)), page) in adjustments.iter().zip(ranges).zip(pages) {
                    a.configure(value, lower, upper, page / 10.0, page * 0.9, page);
                }
            });
        });
    }

    // a map that would open partly out of sight: show it all
    {
        let ui = ui.clone();
        let first = std::cell::Cell::new(true);
        area.connect_resize(move |_, w, h| {
            let mut u = ui.borrow_mut();
            let (b, w, h) = (u.extent(), w as f64, h as f64);
            let pad = MARGIN; // the extent has a margin that may be out of sight
            let out = b.x0 < -pad || b.y0 < -pad || b.x1 > w + pad || b.y1 > h + pad;
            if first.replace(false) && out {
                u.show_all(w, h);
            }
        });
    }

    // click: end a move, make a node, or select the one under the cursor
    let click = gtk::GestureClick::new();
    click.set_button(gtk::gdk::BUTTON_PRIMARY);
    {
        let ui = ui.clone();
        let area = area.clone();
        click.connect_pressed(move |_, _, x, y| {
            area.grab_focus();
            ui.borrow_mut().click(x, y);
            area.queue_draw();
        });
    }
    area.add_controller(click);

    // keys: i add, m move, c snap-to-nearest, Enter commit, Esc cancel
    let keys = gtk::EventControllerKey::new();
    {
        let ui = ui.clone();
        let area = area.clone();
        keys.connect_key_pressed(move |_, keyval, _, _| {
            let handled = ui.borrow_mut().key(keyval);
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
            if ui.borrow_mut().point(x, y) {
                area.queue_draw();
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

    let frame = gtk::Grid::new();
    frame.attach(&area, 0, 0, 1, 1);
    frame.attach(&bars[1], 1, 0, 1, 1);
    frame.attach(&bars[0], 0, 1, 1, 1);
    b.append(&frame);
    (b, area)
}

/// Take the hub's messages on a reader thread and apply them on the main thread:
/// a new map `def` (a map move's echo, or a VisiData edit), or the dictionary's.
fn listen_hub(
    area: &DrawingArea,
    ui: Rc<RefCell<Ui>>,
    dictionary: Rc<dyn Fn(DictMsg)>,
    say_view: Rc<dyn Fn()>,
    clip: Rc<dyn Fn(LineMsg)>,
    mut reader: BufReader<UnixStream>,
) {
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
            let Ok(msg) = serde_json::from_str::<serde_json::Value>(line.trim()) else {
                continue;
            };
            if msg["pane"] == "dictionary" {
                match serde_json::from_value(msg) {
                    Ok(m) => dictionary(m),
                    Err(e) => eprintln!("flagman-window: unreadable dictionary message: {e}"),
                }
                continue;
            }
            if msg["pane"] == "palette" {
                match serde_json::from_value(msg) {
                    Ok(m) => clip(m),
                    Err(e) => eprintln!("flagman-window: unreadable message to the command line: {e}"),
                }
                continue;
            }
            // the node just made here
            if msg["pane"] == "map" && msg["on"] == "select" {
                let mut u = ui.borrow_mut();
                let id = msg["id"].as_str().map(String::from);
                if u.moving.is_none() && u.nodes.iter().any(|n| Some(&n.id) == id.as_ref()) {
                    u.selected = id;
                }
                area.queue_draw();
                continue;
            }
            // the hub's word on a command
            if msg["pane"] == "map" && msg["on"] == "said" {
                let mut u = ui.borrow_mut();
                u.notice = msg["text"].as_str().map(String::from);
                u.marked = serde_json::from_value(msg["mark"].clone()).unwrap_or_default();
                area.queue_draw();
                continue;
            }
            let Ok(env) = serde_json::from_value::<HubEnvelope>(msg) else {
                continue;
            };
            {
                let mut u = ui.borrow_mut();
                // don't clobber a move the user is in the middle of
                if u.moving.is_none() {
                    let (w, h) = (area.width() as f64, area.height() as f64);
                    let (cell, sizes, seen) = (u.cell(), u.sizes.clone(), u.in_sight(w, h));
                    let other = u.cfg.view != env.def.cfg.view;
                    // (all of it is elsewhere then)
                    let elsewhere = u.cfg.flows() != env.def.cfg.flows() && !u.cfg.is_tree() && !env.def.cfg.is_tree();
                    let former = u.cfg.sorted.len();
                    let def = env.def.drawn();
                    (u.cfg, u.nodes, u.activity) = (def.cfg, def.nodes, def.activity);
                    if u.deleting.is_some() {
                        u.quiet(); // what it was said of may have changed
                    }
                    // a view has its own versions
                    if other {
                        (u.adding, u.linking) = (false, false);
                        u.overlay = None;
                        u.before_place = None;
                        u.rebase_moves();
                    }
                    u.take_names(former);
                    if let Some(sel) = u.selected.clone() {
                        if !u.nodes.iter().any(|n| n.id == sel) && !u.cfg.arcs.iter().any(|a| a.id == sel) {
                            u.selected = None;
                            u.linking = false;
                        }
                    }
                    u.recompute_layout();
                    u.sync_overlay();
                    u.tell_shown();
                    if u.cfg.is_tree() || u.map_view.is_some() {
                        u.turn(other, w, h);
                    // drawn in another size: keep the nodes in sight
                    } else if elsewhere || u.cell() != cell || (seen && u.sizes != sizes && !u.in_sight(w, h)) {
                        u.show_all(w, h);
                    }
                }
            }
            say_view();
            area.queue_draw();
        }
        // the hub is gone: say so, rather than drop what is done from here on
        {
            let mut u = ui.borrow_mut();
            u.hub = None;
            u.alone = true;
            (u.adding, u.linking) = (false, false);
        }
        area.queue_draw();
    });
}

// --- reflect: snapshot the current realization as a JSON + SVG version ------

/// The dictionary lists no more than this at once; there may be thousands of icons.
const MOST_ROWS: usize = 200;
/// Nor than this, if each has a picture.
const MOST_PICTURES: usize = 40;

/// How many version pairs to keep (FIFO, oldest pushed out), as in tezcatl.
const KEEP_VERSIONS: usize = 8;

/// How large a picture is made.
#[derive(Clone, Copy)]
enum Page {
    /// 1200 x 900, or as large as the map needs: versions of a map are alike
    Usual,
    /// what the map takes up
    Tight,
}

/// Render the current map to an SVG file (cairo's SVG surface), at its own size
/// (not the current pan / zoom), without a compared version or moves. Its objects have
/// their ids, and its words are text (marks.rs).
fn render_svg(ui: &mut Ui, path: &Path, page: Page) -> Result<(), String> {
    let routes = ui.routes();
    let lines = routes.iter().flatten().map(route::Route::extent).map(|((x0, y0), (x1, y1))| Rect { x0, y0, x1, y1 });
    let around = ui.regions().into_iter().map(|(_, r)| r).chain(lines);
    let around = around.chain(ui.arc_texts(&routes).0.into_iter().map(|(_, r, _)| r));
    let b = around.fold(ui.bounds(), |b, r| {
        b.join(&Rect { x0: r.x0 - 8.0, y0: r.y0 - 8.0, x1: r.x1 + 8.0, y1: r.y1 + 8.0 })
    });
    let (shift, least) = match page {
        // what lies left of or above the page is brought onto it
        Page::Usual => (((-b.x0).max(0.0), (-b.y0).max(0.0)), (1200.0, 900.0)),
        Page::Tight => ((-b.x0, -b.y0), (1.0, 1.0)),
    };
    let (w, h) = ((b.x1 + shift.0).max(least.0).ceil(), (b.y1 + shift.1).max(least.1).ceil());
    let surface =
        gtk::cairo::SvgSurface::new(w, h, Some(path)).map_err(|e| e.to_string())?;
    let cr = Context::new(&surface).map_err(|e| e.to_string())?;
    let (pan, zoom) = (ui.pan, ui.zoom);
    ui.pan = shift;
    ui.zoom = 1.0;
    let marked = marks::during(|| draw(ui, &cr, w as i32, h as i32, &REFLECTED));
    ui.pan = pan;
    ui.zoom = zoom;
    surface.finish();
    let svg = std::fs::read_to_string(path).map_err(|e| e.to_string())?;
    std::fs::write(path, marked.name(&svg)?).map_err(|e| e.to_string())
}

fn versions_dir() -> PathBuf {
    data_dir().join("versions")
}

/// Where flagman keeps its files.
fn data_dir() -> PathBuf {
    let base = std::env::var_os("XDG_DATA_HOME").map(PathBuf::from).unwrap_or_else(|| {
        PathBuf::from(std::env::var_os("HOME").unwrap_or_else(|| ".".into())).join(".local/share")
    });
    base.join("flagman")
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
            if let Some(name) = &n.name {
                o.insert("name".into(), json!(name));
            }
            if let Some(icon) = &n.icon {
                o.insert("icon".into(), json!(icon));
            }
            if let Some(w) = &n.within {
                o.insert("within".into(), json!(w));
            }
            if let Some(kind) = &n.kind {
                o.insert("kind".into(), json!(kind));
            }
            for (word, said) in [("derived", n.derived == json!(true)), ("hidden", n.hidden)] {
                if said {
                    o.insert(word.into(), json!(true));
                }
            }
            serde_json::Value::Object(o)
        })
        .collect();
    let doc = json!({
        "name": ui.cfg.name,
        "map_id": ui.cfg.map_id,
        "lattice": ui.cfg.lattice,
        "view": ui.cfg.view,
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
    let base = version_base(ui);
    let seqs = version_seqs(&dir, &base);
    let seq = seqs.last().copied().unwrap_or(0) + 1;
    let svg = dir.join(format!("{base}.{seq}.svg"));
    let jsonp = dir.join(format!("{base}.{seq}.json"));

    render_svg(ui, &svg, Page::Usual)?;
    if !ui.cfg.map_id.is_empty() {
        let text = std::fs::read_to_string(&svg).map_err(|e| e.to_string())?;
        std::fs::write(&svg, of_map(&text, &ui.cfg.map_id)).map_err(|e| e.to_string())?;
    }
    std::fs::write(&jsonp, snapshot_json(ui)).map_err(|e| e.to_string())?;
    // the hub puts the rows in it, and says in the tree where it is
    ui.emit(json!({"pane": "map", "on": "reflected", "path": jsonp}));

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
    ui.rebase_moves();
    Ok(svg)
}

/// The picture with the map's id on it.
fn of_map(svg: &str, id: &str) -> String {
    svg.replacen("<svg ", &format!("<svg data-flagman-map=\"{id}\" "), 1)
}

/// The stem of this map's version files: `flagman+<name>`, and `flow` and `direct` if these are
/// shown: a version is compared by places, and the other views have the same.
fn version_base(ui: &Ui) -> String {
    let safe = |c: char| if c.is_alphanumeric() { c } else { '_' };
    let base = format!("flagman+{}", ui.cfg.name.chars().map(safe).collect::<String>());
    let base = if ui.cfg.flows() { format!("{base}.flow") } else { base };
    if ui.cfg.directed() { format!("{base}.direct") } else { base }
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

/// Report the selected node's new place to the hub, and the one it left (the hub
/// has none for a node `place` had seated).
fn commit_move(u: &Ui) {
    if let Some(id) = u.selected.clone() {
        if let Some(at) = u.at_of(&id) {
            u.emit(json!({"pane": "map", "on": "node.move", "id": id, "at": at, "from": u.move_from, "by": u.shifted(&id)}));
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
    std::env::var_os("FLAGMAN_MAP").map_or_else(|| beside(nodes_path, "map"), PathBuf::from)
}

/// A file of the map kept beside its rows: `orders.<what>.json`.
fn beside(nodes_path: &Path, what: &str) -> PathBuf {
    let name = nodes_path.file_name().unwrap_or_default().to_string_lossy();
    let stem = name.strip_suffix(".jsonl").unwrap_or(&name);
    let stem = stem.strip_suffix(".nodes").unwrap_or(stem);
    nodes_path.with_file_name(format!("{stem}.{what}.json"))
}

/// The default node store both the window and the hub compute, so they share
/// one file without a flag: `$XDG_DATA_HOME/flagman/orders.nodes.jsonl` (else
/// `~/.local/share/...`). The committed example is only a read-only seed.
fn default_store() -> PathBuf {
    data_dir().join("orders.nodes.jsonl")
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
        // fresh rows start from the example's arcs, not a former map's, unmoved
        let _ = std::fs::remove_file(beside(&store, "map"));
        let _ = std::fs::remove_file(beside(&store, "moves"));
        for file in ["plain", "name", "text", "uid", "icon", "color", "direct", "flow"] {
            let _ = std::fs::remove_file(beside(&store, file).with_extension("jsonl"));
        }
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
fn from_hub() -> Option<(HubDef, UnixStream, BufReader<UnixStream>)> {
    let path = std::env::var("FLAGMAN_HUB").ok()?;
    let stream = match hub::connect(&path) {
        Ok(s) => s,
        Err(e) => {
            eprintln!("flagman-window: no hub at {path} ({e}); using the files");
            return None;
        }
    };
    let mut reader = BufReader::new(stream.try_clone().ok()?);
    let mut line = String::new();
    reader.read_line(&mut line).ok()?;
    match serde_json::from_str::<HubEnvelope>(line.trim()) {
        Ok(env) => {
            eprintln!("flagman-window: map from the hub at {path}");
            Some((env.def.drawn(), stream, reader))
        }
        Err(e) => {
            eprintln!("flagman-window: hub sent an unreadable def ({e}); using the files");
            None
        }
    }
}

fn load_ui(nodes_path: &Path) -> (Ui, Option<BufReader<UnixStream>>) {
    let font = std::env::var("FLAGMAN_FONT").unwrap_or_else(|_| FONT.to_string());

    if let Some((def, stream, reader)) = from_hub() {
        let mut ui = Ui::new(def.cfg, def.nodes, font, Some(stream));
        ui.activity = def.activity;
        ui.tell_shown();
        return (ui, Some(reader));
    }

    let map_src = std::fs::read_to_string(resolve_map_path(nodes_path))
        .unwrap_or_else(|_| EMBEDDED_MAP.to_string());
    let mut cfg: MapConfig = match serde_json::from_str(&map_src) {
        Ok(c) => c,
        Err(e) => {
            eprintln!("flagman-window: bad map config: {e}");
            std::process::exit(2);
        }
    };

    // with the colours, which the hub keeps in a file of their own
    let nodes_src = std::fs::read_to_string(beside(nodes_path, USUAL).with_extension("jsonl"))
        .or_else(|_| std::fs::read_to_string(nodes_path))
        .unwrap_or_else(|_| EMBEDDED_NODES.to_string());
    let mut rows = Vec::new();
    for (i, line) in nodes_src.lines().enumerate() {
        let t = line.trim();
        if t.is_empty() || t.starts_with("//") {
            continue;
        }
        match serde_json::from_str(t) {
            Ok(row) => rows.push(row),
            Err(e) => {
                eprintln!("flagman-window: bad row (line {}): {e}", i + 1);
                std::process::exit(2);
            }
        }
    }

    let (nodes, arcs) = split_rows(rows, false).unwrap_or_else(|e| {
        eprintln!("flagman-window: bad row: {e}");
        std::process::exit(2);
    });
    // (a store the hub has not taken over yet has its arcs in the config)
    if !arcs.is_empty() {
        cfg.arcs = arcs;
    }
    cfg.view = USUAL.into(); // the others are the hub's to make

    let mut ui = Ui::new(cfg, nodes, font, None);
    ui.activity = std::fs::read_to_string(beside(nodes_path, "moves"))
        .ok()
        .and_then(|s| serde_json::from_str::<Moves>(&s).ok())
        .map_or_else(Vec::new, |a| a.moves);
    ui.alone = true;
    (ui, None)
}

fn build_ui(app: &Application) {
    // started again while running: show the window there is
    if let Some(window) = app.windows().first() {
        window.present();
        return;
    }
    let nodes_path = resolve_nodes_path();
    let (ui_data, reader) = load_ui(&nodes_path);
    let ui = Rc::new(RefCell::new(ui_data));
    let title = format!("flagman — {}", ui.borrow().cfg.name);

    let (map, area) = map_pane(ui.clone());
    let (table, term) = table_pane(&nodes_path);
    let (dictionary, take) = dictionary_pane(ui.clone(), &term);
    let (button, say_view) = button_pane(ui.clone(), &area);
    let (palette, line, clip) = palette_pane(ui.clone(), &area);
    if let Some(reader) = reader {
        listen_hub(&area, ui.clone(), take, say_view, clip, reader);
    }
    colon(&area, ui.clone(), &line);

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
    let args: Vec<String> = std::env::args().skip(1).collect();
    if args.first().is_some_and(|a| a == "import") {
        return if import::run(&args[1..]) { glib::ExitCode::SUCCESS } else { glib::ExitCode::FAILURE };
    }
    if args.first().is_some_and(|a| a == "open") {
        match import::open(&args[1..]) {
            // SAFETY: nothing else runs yet
            Ok(rows) => unsafe {
                std::env::set_var("FLAGMAN_NODES", rows);
                std::env::remove_var("FLAGMAN_MAP");
            },
            Err(e) => {
                eprintln!("flagman: {e}");
                return glib::ExitCode::FAILURE;
            }
        }
    }
    let key = hub::map_key();
    if std::env::var_os("FLAGMAN_HUB").is_none() {
        // SAFETY: nothing else runs yet
        unsafe { std::env::set_var("FLAGMAN_HUB", hub::socket_path(&key)) };
    }
    // one window for each map; the plain id is what the desktop entry names
    let id = if key.is_empty() { APP_ID.to_string() } else { format!("{APP_ID}.m{}", &key[1..]) };
    let app = Application::builder().application_id(id).build();
    app.connect_startup(|_| {
        load_css();
        // the taskbar's icon, also for another map's window
        gtk::Window::set_default_icon_name(APP_ID);
    });
    app.connect_activate(build_ui);
    let code = app.run_with_args(&["flagman"]); // the words are read above
    hub::stop();
    code
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rows_are_arrows_and_a_node_goes_from_itself_to_itself() {
        let rows = |text: &str| split_rows(text.lines().map(|l| serde_json::from_str(l).unwrap()).collect(), true);
        let (nodes, arcs) = rows(EMBEDDED_NODES).unwrap();
        assert_eq!((nodes.len(), arcs.len()), (5, 3));
        // as the table saves them: blanks, a node with no ends, an arrow with one
        let (nodes, arcs) = rows(r#"{"id":"a","from":"a","to":"a","dash":null}
{"id":"n1","from":null,"to":null}
{"id":"f1","from":"a","to":"a","dash":null,"label":null,"head":null}
{"id":"f2","from":"a","to":null}
{"id":"f3","from":"a","to":"n1","kind":"contain"}"#).unwrap();
        assert_eq!((nodes[0].within.as_deref(), nodes[1].within.as_deref()), (None, Some("a")));
        assert_eq!(nodes.iter().map(|n| n.id.as_str()).collect::<Vec<_>>(), ["a", "n1"]);
        assert_eq!(arcs.iter().map(|a| a.id.as_str()).collect::<Vec<_>>(), ["f1"]);
        assert!(arcs[0].head && !arcs[0].dash);
    }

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
        render_svg(&mut ui, &path, Page::Usual).unwrap();

        let svg = std::fs::read_to_string(&path).unwrap();
        assert!(svg.contains("<svg"), "an svg element is written");
        assert!(svg.len() > 200, "the svg has content");
        // what another program changes it by (tezcatl's activity.json)
        for id in ["a", "a.id", "a.head", "b", "b.id"] {
            assert_eq!(svg.matches(&format!(" id=\"{id}\"")).count(), 1, "{id}");
        }
        assert!(svg.contains(">a</text>") && !svg.contains("glyph"), "words are text");
        assert_eq!(svg.matches("<g").count(), svg.matches("</g>").count());
        assert!(!svg.contains("100%, 0%, 100%"), "no mark is left");
        let _ = std::fs::remove_file(&path);
    }

    #[test]
    fn the_map_config_sits_beside_the_rows() {
        let beside = |p: &str| beside(Path::new(p), "map");
        assert_eq!(beside("/d/orders.nodes.jsonl"), Path::new("/d/orders.map.json"));
        assert_eq!(beside("/d/rows.jsonl"), Path::new("/d/rows.map.json"));
    }

    /// a → b, as (id, col) nodes on one row.
    fn row_map(nodes: &[(&str, f64)], arcs: &[(&str, &str)]) -> Ui {
        let def: HubDef = serde_json::from_value(json!({
            "name": "t", "lattice": "grid", "cell": [64, 64],
            "nodes": nodes.iter().map(|(id, x)| json!({"id": id, "at": [x, 1.0]})).collect::<Vec<_>>(),
            "arcs": arcs.iter().map(|(f, t)| json!({"from": f, "to": t})).collect::<Vec<_>>(),
        }))
        .unwrap();
        Ui::new(def.cfg, def.nodes, "monospace".into(), None)
    }

    fn moved(id: &str, time: u64) -> Move {
        Move { id: id.into(), from: [1.0, 3.0], to: [1.0, 1.0], time }
    }

    #[test]
    fn moves_are_those_since_the_base_of_nodes_still_there() {
        let mut ui = row_map(&[("a", 1.0), ("b", 3.0)], &[("a", "b")]);
        ui.activity = vec![moved("a", 10), moved("gone", 20), moved("b", 30)];
        let ids = |u: &Ui| u.moves().iter().map(|m| m.id.clone()).collect::<Vec<_>>();
        assert_eq!(ids(&ui), ["a", "b"]);
        ui.moves_base = Some((1, 10));
        assert_eq!(ids(&ui), ["b"]);
    }

    #[test]
    fn a_version_compares_with_the_live_map() {
        let old = row_map(&[("a", 1.0), ("b", 3.0), ("gone", 5.0)], &[("a", "b"), ("b", "gone")]);
        let new = row_map(&[("a", 1.0), ("b", 4.0), ("new", 6.0)], &[("a", "b"), ("b", "new")]);
        // through the JSON a reflect writes, as the window reads it back
        let version = overlay_from(&snapshot_json(&old), 1, "monospace").unwrap();
        assert_eq!(old.diff_from(&version.map), Diff::default(), "a version equals its map");
        let expected = Diff {
            moved: vec!["b".into()],
            added: vec!["new".into()],
            removed: vec!["gone".into()],
            arcs_added: 1,
            arcs_removed: 1,
        };
        assert_eq!(new.diff_from(&version.map), expected);
    }

    #[test]
    fn a_reflected_svg_leaves_the_comparison_out() {
        let dir = std::env::temp_dir().join(format!("flagman-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let mut ui = row_map(&[("a", 1.0)], &[]);
        render_svg(&mut ui, &dir.join("plain.svg"), Page::Usual).unwrap();
        let old = row_map(&[("a", 2.0), ("gone", 5.0)], &[]);
        ui.overlay = Some(Box::new(Overlay { seq: 1, map: old }));
        ui.activity = vec![moved("a", 1)];
        ui.show_moves = true;
        render_svg(&mut ui, &dir.join("compared.svg"), Page::Usual).unwrap();
        let read = |f: &str| std::fs::read_to_string(dir.join(f)).unwrap().len();
        assert_eq!(read("plain.svg"), read("compared.svg"));
        assert!(ui.overlay.is_some() && ui.show_moves, "the comparison is still on");
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_place_typed_in_the_table_is_read() {
        let at = |row: &str| serde_json::from_str::<Node>(row).unwrap().at;
        assert_eq!(at(r#"{"id":"a","at":[1,2]}"#), Some([1.0, 2.0]));
        assert_eq!(at(r#"{"id":"a","at":"[2, 3]"}"#), Some([2.0, 3.0]));
        assert_eq!(at(r#"{"id":"a","at":"oops"}"#), None);
        assert_eq!(at(r#"{"id":"a","at":null}"#), None);
        assert_eq!(at(r#"{"id":"a"}"#), None);
    }

    #[test]
    fn the_palette_matches_words_in_any_order() {
        assert!(matches("", "direct"));
        assert!(matches("CONC gui", "guide: concentric"));
        assert!(!matches("guide direct", "guide: grid"));
    }

    fn overlapping(ui: &Ui) -> bool {
        let b = ui.boxes();
        (0..b.len()).any(|i| b[i + 1..].iter().any(|o| o.meets(&b[i])))
    }

    #[test]
    fn fit_gives_the_labels_room_and_moves_no_node() {
        let long = ["a_rather_long_identifier", "another_long_identifier", "b"];
        let mut ui = row_map(&[(long[0], 1.0), (long[1], 2.0), (long[2], 2.5)], &[]);
        assert!(overlapping(&ui));
        let before = long.map(|id| ui.eff_at(id));
        ui.overlay = Some(Box::new(overlay_from(&snapshot_json(&ui), 1, "monospace").unwrap()));

        assert!(ui.fit_cell());
        assert!(!overlapping(&ui));
        assert_eq!(long.map(|id| ui.eff_at(id)), before);
        // the version compared with is drawn in the same cell: nothing moved
        assert_eq!(ui.diff_from(&ui.overlay.as_ref().unwrap().map), Diff::default());
        let once = ui.cfg.cell;
        ui.fit_cell();
        assert_eq!(ui.cfg.cell, once, "fit again changes nothing");

        ui.show_all(400.0, 300.0);
        let b = ui.extent();
        for (x, y) in [(b.x0, b.y0), (b.x1, b.y1)] {
            let (sx, sy) = (x * ui.zoom + ui.pan.0, y * ui.zoom + ui.pan.1);
            assert!((-0.01..=400.01).contains(&sx) && (-0.01..=300.01).contains(&sy));
        }
    }

    #[test]
    fn fit_works_on_the_rings_and_gives_up_on_nodes_in_one_place() {
        let names: Vec<String> = (0..9).map(|i| format!("node_number_{i}")).collect();
        let nodes: Vec<(&str, f64)> = names.iter().map(|n| (n.as_str(), 1.0)).collect();
        let mut ui = row_map(&nodes, &[]);
        assert!(!ui.fit_cell(), "all on one spot of the grid");
        assert!(ui.cfg.cell[0] < 200.0, "no use in a huge cell: {:?}", ui.cfg.cell);
        ui.cfg.lattice = "concentric".into();
        ui.put_places(ui.place_on_guide().into_iter().map(|(id, at)| (id, Some(at))).collect());
        assert!(ui.fit_cell());
        assert!(!overlapping(&ui));
    }

    #[test]
    fn clicks_make_nodes_while_adding_and_only_on_the_plain_map() {
        let mut ui = row_map(&[("a", 1.0), ("b", 3.0)], &[("a", "b")]);
        let (ours, hub) = UnixStream::pair().unwrap();
        hub.set_nonblocking(true).unwrap();
        ui.hub = Some(ours);
        let mut hub = BufReader::new(hub);
        let mut said = || {
            let mut line = String::new();
            let _ = hub.read_line(&mut line);
            serde_json::from_str::<serde_json::Value>(&line).unwrap_or_default()
        };
        let key = gtk::gdk::Key::from_name;
        (ui.zoom, ui.pan) = (2.0, (30.0, -10.0));
        let screen = |ui: &Ui, at| {
            let (x, y) = ui.at_px(at);
            (x * ui.zoom + ui.pan.0, y * ui.zoom + ui.pan.1)
        };

        let (x, y) = screen(&ui, [2.0, 4.5]);
        ui.click(x, y);
        assert!(said().is_null(), "a click alone makes nothing");
        assert!(ui.key(key("i").unwrap()) && ui.adding && ui.point(x, y));
        for _ in 0..2 {
            ui.click(x, y);
            assert_eq!(said(), json!({"pane": "map", "on": "node.add", "at": [2.0, 4.5]}));
        }
        // on a node: that one is selected
        let (ax, ay) = screen(&ui, ui.at_of("a").unwrap());
        ui.click(ax, ay);
        assert_eq!((said()["on"].as_str(), ui.selected.as_deref(), ui.adding), (Some("select"), Some("a"), true));
        assert!(!ui.key(key("z").unwrap()) && ui.adding);
        assert!(ui.key(key("Escape").unwrap()) && !ui.adding);
        ui.click(x, y);
        assert!(said().is_null());

        ui.cfg.view = "direct".into();
        assert!(ui.key(key("i").unwrap()) && !ui.adding && ui.notice.is_some());
        ui.click(x, y);
        assert!(said().is_null() && ui.notice.is_none());
        // no hub to name it
        (ui.cfg.view, ui.hub) = (map(), None);
        assert!(ui.key(key("i").unwrap()) && !ui.adding);
    }

    #[test]
    fn an_arrow_goes_to_the_node_nearest_the_click() {
        let mut ui = row_map(&[("a", 1.0), ("b", 3.0), ("c", 6.0)], &[("a", "b")]);
        let (ours, hub) = UnixStream::pair().unwrap();
        hub.set_nonblocking(true).unwrap();
        ui.hub = Some(ours);
        let mut hub = BufReader::new(hub);
        let mut said = || {
            let mut line = String::new();
            let _ = hub.read_line(&mut line);
            serde_json::from_str::<serde_json::Value>(&line).unwrap_or_default()
        };
        let a = gtk::gdk::Key::a;
        assert!(ui.key(a) && !ui.linking && ui.notice.is_some(), "it needs a start");
        ui.selected = Some("a".into());
        let own = ui.center("a").unwrap();
        // by b, by c, beside a itself (b is the nearest other), and on a
        let b = ui.center("b").unwrap();
        let clicks = [((b.0 + 30.0, b.1 + 40.0), "b"), ((5000.0, 0.0), "c"), ((own.0, own.1 + 30.0), "b"), (own, "a")];
        for ((x, y), to) in clicks {
            assert!(ui.key(a) && ui.linking && ui.point(x, y));
            assert_eq!(ui.link_target().as_deref(), Some(to));
            ui.click(x, y);
            assert_eq!(said(), json!({"pane": "map", "on": "arc.add", "from": "a", "to": to}));
            assert!(!ui.linking && ui.selected.as_deref() == Some("a"));
        }
        assert!(ui.key(a) && ui.key(gtk::gdk::Key::Escape) && ui.link_target().is_none());
        ui.cfg.view = "direct".into();
        assert!(ui.key(a) && !ui.linking && ui.notice.is_some());
        assert!(said().is_null());
    }

    #[test]
    fn a_sort_changes_names_and_nothing_in_a_comparison() {
        let mut ui = row_map(&[("n3", 1.0), ("n7", 3.0), ("n7_merge", 4.0)], &[("n3", "n7")]);
        let old = overlay_from(&snapshot_json(&ui), 1, "monospace").unwrap();
        ui.overlay = Some(Box::new(old));
        ui.selected = Some("n7".into());
        ui.before_place = Some(HashMap::from([("n3".to_string(), None)]));
        // n3 -> n1 frees no name for n7 -> n3: all at once
        let sorted = || serde_json::from_str::<Sorted>(r#"{"time":5,"names":{"n3":"n1","n7":"n3"}}"#).unwrap();
        ui.rename(&sorted());
        ui.cfg.sorted.push(sorted());
        ui.take_names(0);
        assert_eq!(ui.nodes.iter().map(|n| n.id.as_str()).collect::<Vec<_>>(), ["n1", "n3", "n3_merge"]);
        assert_eq!((ui.selected.as_deref(), ui.cfg.sorted.len()), (Some("n3"), 1));
        assert!(ui.before_place.as_ref().unwrap().contains_key("n1"));
        assert_eq!(ui.diff_from(&ui.overlay.as_ref().unwrap().map), Diff::default());
        // the same def again renames nothing twice
        ui.take_names(1);
        assert_eq!(ui.selected.as_deref(), Some("n3"));
    }

    #[test]
    fn a_guide_moves_no_node_and_the_keys_work_on_each() {
        use gtk::gdk::Key;
        for lattice in ["grid", "concentric"] {
            let mut ui = row_map(&[("a", 1.0), ("b", 3.0)], &[("a", "b")]);
            let before = [ui.eff_at("a"), ui.eff_at("b")];
            ui.cfg.lattice = lattice.into();
            ui.recompute_layout();
            assert_eq!([ui.eff_at("a"), ui.eff_at("b")], before);

            // m, the pointer, Enter: it stays where the pointer was
            ui.selected = Some("a".into());
            assert!(!ui.point(200.0, 230.0), "nothing follows before m");
            assert!(ui.key(Key::m) && ui.point(200.0, 230.0) && ui.key(Key::Return));
            let (x, y) = ui.center("a").unwrap();
            assert!((x - 200.0).hypot(y - 230.0) < 1e-6, "{lattice}");
            assert_eq!(ui.hit(200.0, 230.0).as_deref(), Some("a"));

            // c: onto the guide, once
            assert!(ui.key(Key::c));
            let on = ui.eff_at("a").unwrap();
            assert_eq!(ui.guide().snap(on), on);
            assert!(ui.key(Key::c) && ui.eff_at("a") == Some(on));

            // Esc: back
            assert!(ui.key(Key::M) && ui.point(10.0, 10.0) && ui.key(Key::Escape));
            assert_eq!(ui.eff_at("a"), Some(on));
        }
    }

    #[test]
    fn place_seats_every_node_on_the_guide_and_is_undone() {
        for lattice in ["grid", "concentric"] {
            let mut ui = row_map(&[("a", 1.3), ("in", 2.2), ("box", 3.0)], &[("a", "in")]);
            ui.nodes[1].within = Some("box".into());
            ui.nodes[0].at = None;
            ui.cfg.lattice = lattice.into();
            ui.recompute_layout();
            let was: Vec<_> = ui.nodes.iter().map(|n| n.at).collect();
            let to = ui.place_on_guide();
            assert!(to.len() == 2 && to.values().all(|at| ui.guide().snap(*at) == *at), "{lattice} {to:?}");
            ui.put_places(to.into_iter().map(|(id, at)| (id, Some(at))).collect());
            let back = ui.before_place.take().unwrap();
            ui.put_places(back);
            assert_eq!(ui.nodes.iter().map(|n| n.at).collect::<Vec<_>>(), was);
        }
    }

    #[test]
    fn the_scrollbars_reach_the_picture_and_what_is_in_view() {
        for lattice in ["grid", "concentric"] {
            let mut ui = row_map(&[("a", 1.0), ("b", 30.0)], &[]);
            ui.cfg.lattice = lattice.into();
            for (zoom, pan) in [(1.0, (0.0, 0.0)), (0.2, (50.0, -40.0)), (3.0, (-9000.0, 7000.0))] {
                (ui.zoom, ui.pan) = (zoom, pan);
                let b = ui.bounds();
                let [x, y] = ui.scroll_ranges(400.0, 300.0);
                for ((lower, upper, value), page, from, to, pan) in
                    [(x, 400.0, b.x0, b.x1, pan.0), (y, 300.0, b.y0, b.y1, pan.1)]
                {
                    assert_eq!(value, -pan);
                    assert!(lower <= value && value + page <= upper);
                    assert!(lower < from * zoom && to * zoom < upper);
                    assert!(upper - lower > page, "there is always room to move");
                }
            }
        }
    }

    #[test]
    fn a_version_compares_whatever_guide_is_shown() {
        let mut ui = row_map(&[("a", 1.0), ("b", 2.0), ("c", 3.0)], &[("a", "b")]);
        ui.cfg.cell = [96.0, 64.0];
        ui.overlay = Some(Box::new(overlay_from(&snapshot_json(&ui), 1, "monospace").unwrap()));
        ui.cfg.lattice = "concentric".into();
        ui.sync_overlay();
        assert_eq!(ui.diff_from(&ui.overlay.as_ref().unwrap().map), Diff::default());
    }

    #[test]
    fn fit_keeps_outsiders_off_a_region_where_it_can() {
        let mut ui = row_map(&[("in", 1.0), ("box", 1.0), ("out", 2.0)], &[]);
        ui.nodes[0].within = Some("box".into());
        ui.cfg.cell = [48.0, 48.0];
        assert!(ui.intruded());
        assert!(ui.fit_cell() && !ui.intruded());
        // one that lies between two children can not be kept off
        let mut ui = row_map(&[("a", 1.0), ("b", 3.0), ("box", 1.0), ("out", 2.0)], &[]);
        ui.nodes[0].within = Some("box".into());
        ui.nodes[1].within = Some("box".into());
        assert!(ui.fit_cell() && ui.intruded());
        assert!(ui.cfg.cell[0] < 100.0);
    }

    #[test]
    fn commands_are_in_groups_and_the_one_typed_whole_is_first() {
        let catalog = commands();
        let groups = groups(&catalog);
        assert_eq!(groups.iter().map(|(n, _)| n.as_str()).collect::<Vec<_>>(), ["view", "flow", "kind", "layout", "rows", "versions", "tree"]);
        assert_eq!(groups.iter().map(|(_, of)| of.len()).sum::<usize>(), catalog.len());
        assert!(groups.iter().all(|(_, of)| of.len() <= 9));
        let first = |q: &str| {
            let mut found: Vec<_> = catalog.iter().filter(|c| matches(q, &c.label) || named(q, &c.label)).collect();
            found.sort_by_key(|c| !named(q, &c.label));
            found.first().map(|c| c.label.clone()).unwrap_or_default()
        };
        assert_eq!([first("view color"), first("Color"), first("icon+color")], ["view: color", "view: color", "view: icon + color"]);
        assert_eq!([first("reflect"), first("guide conc"), first("nothing")], ["reflect", "guide: concentric", ""]);
    }

    #[test]
    fn a_command_that_takes_a_word_is_typed_with_it() {
        let word = |q: &str| typed(&commands(), q).map(|c| (c.verb, c.args.unwrap()["text"].as_str().unwrap().to_string()));
        assert_eq!(word(" go  icon "), Some(("go".into(), "icon".into())));
        assert_eq!(word("branch before the change"), Some(("branch".into(), "before the change".into())));
        assert_eq!([word("go"), word("go "), word("view map"), word("gone j3")], [None, None, None, None]);
    }

    #[test]
    fn the_tree_is_only_looked_at_and_the_map_lies_as_it_did_after() {
        use gtk::gdk::Key;
        let tree = json!({"name": "t", "cell": [170, 72], "view": "tree", "here": "j90",
            "nodes": [{"id": "j0", "at": [0, 0]}, {"id": "j90", "at": [0, 90], "label": "move n1"}],
            "arcs": [{"id": "e90", "from": "j0", "to": "j90"}]});
        let def = serde_json::from_value::<HubDef>(tree).unwrap().drawn();
        let mut ui = Ui::new(def.cfg, def.nodes, FONT.into(), None);
        (ui.pan, ui.zoom) = ((7.0, 9.0), 0.5);
        ui.turn(true, 600.0, 400.0);
        // the point that is here is in the middle, and stays where it is while in sight
        let c = ui.center("j90").unwrap();
        assert_eq!((ui.zoom, c.0 + ui.pan.0, c.1 + ui.pan.1), (1.0, 300.0, 200.0));
        ui.pan.1 += 50.0;
        let pan = ui.pan;
        ui.turn(false, 600.0, 400.0);
        assert_eq!(ui.pan, pan);
        ui.selected = Some("j90".into());
        for key in [Key::m, Key::c, Key::x, Key::a, Key::i] {
            assert!(ui.key(key) && ui.moving.is_none() && !ui.adding && !ui.linking && ui.deleting.is_none());
            assert!(ui.notice.as_deref().unwrap().contains("only looked at"));
        }
        ui.cfg.view = "map".into();
        ui.turn(true, 600.0, 400.0);
        assert_eq!((ui.pan, ui.zoom, ui.map_view), ((7.0, 9.0), 0.5, None));
    }

    #[test]
    fn a_question_is_told_from_the_clip_and_answered_by_its_numbers() {
        let read = |v| serde_json::from_value::<LineMsg>(v).unwrap();
        let LineMsg::Ask { ask: Some(ask), focus: true } =
            read(json!({"pane": "palette", "ask": {"id": "a", "text": "a: off", "choices": {"0": "leave", "1": "take", "3": "far"}}, "focus": true}))
        else {
            panic!("it is a question")
        };
        let numbers = |typed: &str| ask.fitting(typed).iter().map(|(n, _)| n.to_string()).collect::<Vec<_>>();
        assert_eq!((numbers(""), numbers(" 3 "), numbers("7")), (vec!["0".into(), "1".into(), "3".into()], vec!["3".into()], vec![]));
        assert!(matches!(read(json!({"pane": "palette", "ask": null, "focus": false})), LineMsg::Ask { ask: None, .. }));
        assert!(matches!(read(json!({"pane": "palette", "clip": "go icon", "focus": true})), LineMsg::Clip { clip: Some(_), focus: true }));
        assert!(matches!(read(json!({"pane": "palette", "clip": null, "focus": false})), LineMsg::Clip { clip: None, .. }));
    }

    #[test]
    fn a_flow_is_drawn_as_the_hub_places_it_and_has_versions_of_its_own() {
        let mut ui = row_map(&[("a", 1.0), ("b", 2.0)], &[("a", "b")]);
        let base = version_base(&ui);
        ui.cfg.view = "color+flow".into();
        assert!(ui.cfg.flows() && !ui.cfg.directed());
        assert_eq!(version_base(&ui), format!("{base}.flow"));
        // the shown place is where it is drawn; the rank and the lane are the hub's to say
        let rows = ui.shown_rows();
        assert_eq!(rows["b"].get("at_"), Some(&json!([2.0, 1.0])));
        assert!(!rows["b"].contains_key("rank_"));
        ui.cfg.view = "direct+flow".into();
        assert_eq!(version_base(&ui), format!("{base}.flow.direct"));
    }

    #[test]
    fn a_reflected_picture_says_of_which_map_it_is() {
        let svg = "<?xml version=\"1.0\"?>\n<svg width=\"9\"><svg x=\"1\"/></svg>";
        assert_eq!(of_map(svg, "k3f9"), "<?xml version=\"1.0\"?>\n<svg data-flagman-map=\"k3f9\" width=\"9\"><svg x=\"1\"/></svg>");
    }

    #[test]
    fn a_few_icons_are_shown_until_something_is_typed() {
        let candidates: Vec<_> = ["", "file", "user", "ant", "big-file", "file-text", "zebra"]
            .iter().map(|w| json!({"word": w, "note": ""})).collect();
        let mut def: DictDef = serde_json::from_value(
            json!({"id":"a","column":"icon","value":"","source":"icons","candidates":candidates,"few":3})).unwrap();
        let words = |def: &DictDef, q: &str| narrowed(def, q).iter().map(|c| c.word.clone()).collect::<Vec<_>>();
        assert_eq!(words(&def, ""), ["", "file", "user"]);
        assert_eq!(words(&def, "fi"), ["file", "file-text", "big-file"]);
        // what the cell has is there, and once
        def.value = "zebra".into();
        assert_eq!(words(&def, ""), ["", "file", "user", "zebra"]);
        def.value = "file".into();
        assert_eq!(words(&def, " "), ["", "file", "user"]);
        def.few = None;
        assert_eq!(words(&def, "").len(), 7);
    }

    #[test]
    fn a_dictionary_message_is_read_open_and_closed() {
        let open = r#"{"pane":"dictionary","focus":"dictionary","can":["pick","leave"],"def":{"id":"a",
            "column":"color","value":"blue","source":"colours","candidates":[{"word":"blue","note":""}]}}"#;
        let msg: DictMsg = serde_json::from_str(open).unwrap();
        assert_eq!(msg.def.unwrap().candidates[0].word, "blue");
        let msg: DictMsg = serde_json::from_str(r#"{"def":null,"focus":"table"}"#).unwrap();
        assert!(msg.def.is_none() && msg.focus == "table");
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
        let mut ui = Ui::new(cfg, vec![a, b], "monospace".into(), None);

        let doc: serde_json::Value = serde_json::from_str(&snapshot_json(&ui)).unwrap();
        let ids: Vec<&str> = doc["nodes"].as_array().unwrap().iter().map(|n| n["id"].as_str().unwrap()).collect();
        assert_eq!(ids, ["a", "b"]);
        assert_eq!(doc["arcs"][0]["from"], "a");
        assert_eq!(doc["arcs"][0]["to"], "b");
        // a view's versions are its own
        let dir = std::env::temp_dir().join(format!("flagman-views-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        for (view, seq) in [("color", 1), ("direct", 1), ("color+direct", 2)] {
            ui.cfg.view = view.into();
            std::fs::write(dir.join(format!("{}.{seq}.svg", version_base(&ui))), "").unwrap();
        }
        assert_eq!(version_seqs(&dir, &version_base(&ui)), [1, 2]);
        ui.cfg.view = map();
        assert_eq!(version_seqs(&dir, &version_base(&ui)), [1]);
        std::fs::remove_dir_all(dir).unwrap();
    }

    fn direct_ui(rows: serde_json::Value, arcs: serde_json::Value) -> Ui {
        let def = json!({"name": "t", "view": "direct", "cell": [64, 64], "nodes": rows, "arcs": arcs});
        let def = serde_json::from_value::<HubDef>(def).unwrap().drawn();
        Ui::new(def.cfg, def.nodes, FONT.into(), None)
    }

    #[test]
    fn what_is_hidden_keeps_its_place_and_is_not_drawn() {
        let def = |hidden: bool| {
            let def = json!({"name": "t", "cell": [64, 64], "hidden": if hidden { json!({"contain": 1}) } else { json!({}) },
                "nodes": [{"id": "p", "at": [0, 0], "hidden": hidden}, {"id": "x", "at": [2, 0]}, {"id": "y"}],
                "arcs": [{"id": "f1", "from": "p", "to": "x", "kind": "contain", "hidden": hidden}, {"id": "f2", "from": "x", "to": "y", "label": "go"}]});
            let def = serde_json::from_value::<HubDef>(def).unwrap();
            Ui::new(def.cfg, def.nodes, FONT.into(), None)
        };
        let (ui, dark) = (def(false), def(true));
        assert_eq!(ui.routes().iter().map(Option::is_some).collect::<Vec<_>>(), [true, true]);
        assert_eq!(dark.routes().iter().map(Option::is_some).collect::<Vec<_>>(), [false, true]);
        for id in ["p", "x", "y"] {
            assert_eq!(ui.eff_at(id), dark.eff_at(id), "{id}");
        }
        let (x, y) = ui.center("p").unwrap();
        assert_eq!((ui.hit(x, y).as_deref(), dark.hit(x, y)), (Some("p"), None));
        assert_eq!((ui.cfg.says_hidden(), dark.cfg.says_hidden().as_deref()), (None, Some("hidden: contain 1")));
        // in the SVG there is no such object, and the version says why
        let path = std::env::temp_dir().join(format!("flagman-hidden-{}.svg", std::process::id()));
        let mut drawn = |mut ui: Ui| {
            render_svg(&mut ui, &path, Page::Tight).unwrap();
            let svg = std::fs::read_to_string(&path).unwrap();
            (["p", "x", "f1", "f2"].map(|id| svg.contains(&format!("id=\"{id}\""))), snapshot_json(&ui).contains("\"hidden\": true"))
        };
        assert_eq!((drawn(ui), drawn(dark)), (([true; 4], false), ([false, true, false, true], true)));
        std::fs::remove_file(&path).unwrap();
    }

    #[test]
    fn some_kinds_have_no_node_in_direct() {
        let ui = direct_ui(
            json!([{"id": "a", "at": [0, 0]}, {"id": "b", "at": [2, 0]}, {"id": "c", "at": [2, 2]}, {"id": "p"}]),
            json!([{"id": "f1", "from": "a", "to": "b"}, {"id": "f2", "from": "b", "to": "c", "kind": "iso", "both": true}, {"id": "f3", "from": "p", "to": "a", "kind": "contain"}]),
        );
        assert_eq!(ui.nodes.iter().filter(|n| n.part.is_some()).map(|n| n.id.as_str()).collect::<Vec<_>>(), ["f1"]);
        assert!(["f2", "f3"].iter().all(|id| ui.cfg.arcs.iter().any(|a| a.id == *id)));
        // a node without a place is by what it is joined to, by such an arrow too
        let [x, y] = ui.eff_at("p").unwrap();
        assert!(x.hypot(y) < 1.5, "{x} {y}");
    }

    #[test]
    fn a_whole_has_a_second_line() {
        let size = |kind: &str| {
            let def = json!({"name": "t", "cell": [64, 64], "nodes": [{"id": "a", "at": [0, 0], "kind": kind}], "arcs": []});
            let def = serde_json::from_value::<HubDef>(def).unwrap();
            let path = std::env::temp_dir().join(format!("flagman-whole-{kind}-{}.svg", std::process::id()));
            render_svg(&mut Ui::new(def.cfg, def.nodes, FONT.into(), None), &path, Page::Tight).unwrap();
            let svg = std::fs::read_to_string(&path).unwrap();
            std::fs::remove_file(path).unwrap();
            svg.matches("<path").count()
        };
        assert_eq!(size("whole"), size("other") + 1);
    }

    fn converging() -> Ui {
        direct_ui(
            json!([{"id": "a", "at": [0, 0]}, {"id": "b", "at": [0, 4]}, {"id": "c", "at": [6, 2], "merge": [0, 0], "within": "s"}, {"id": "s", "at": [9, 9]}]),
            json!([{"id": "f1", "from": "a", "to": "c", "dash": true, "label": "go", "color": "amber", "node": [0, 0]},
                   {"id": "f2", "from": "b", "to": "c", "head": false, "node": [1, 0.5]}]),
        )
    }

    #[test]
    fn direct_is_drawn_from_the_rows_of_the_map() {
        let ui = converging();
        assert_eq!(ui.nodes.iter().map(|n| n.id.as_str()).collect::<Vec<_>>(), ["a", "b", "c", "s", "f1", "f2", "c_merge"]);
        let arcs: Vec<_> = ui.cfg.arcs.iter().map(|a| (a.id.as_str(), a.from.as_str(), a.to.as_str(), a.dash, a.head)).collect();
        assert_eq!(
            arcs,
            [
                ("a_f1", "a", "f1", true, true),
                ("f1_c_merge", "f1", "c_merge", true, true),
                ("b_f2", "b", "f2", false, false),
                ("f2_c_merge", "f2", "c_merge", false, false),
                ("c_merge_c", "c_merge", "c", false, true),
                ("s_c", "s", "c", false, true),
            ]
        );
        assert!(ui.cfg.arcs.iter().all(|a| a.label.is_none()));
        let f1 = ui.nodes.iter().find(|n| n.id == "f1").unwrap();
        assert_eq!((f1.label.as_deref(), f1.color.as_str()), (Some("go"), "amber"));
        assert_eq!(ui.arrows(), [("a", "c"), ("b", "c")].map(|(a, b)| (a.to_string(), b.to_string())));
        // a name that is taken is not given again
        let odd = direct_ui(json!([{"id": "a"}, {"id": "a_f1"}, {"id": "a_merge", "within": "a"}]), json!([{"id": "f1", "from": "a", "to": "a"}]));
        let ids: HashSet<_> = odd.nodes.iter().map(|n| &n.id).chain(odd.cfg.arcs.iter().map(|a| &a.id)).collect();
        assert_eq!(ids.len(), odd.nodes.len() + odd.cfg.arcs.len());
    }

    #[test]
    fn a_part_of_direct_follows_what_it_is_between() {
        let mut ui = converging();
        let near = |a: [f64; 2], b: [f64; 2]| (a[0] - b[0]).hypot(a[1] - b[1]) < 0.01;
        let (f1, f2) = (ui.eff_at("f1").unwrap(), ui.eff_at("f2").unwrap());
        assert!(near(f2, [ui.base["f2"][0] + 1.0, ui.base["f2"][1] + 0.5]));
        // moved by hand: how far from its own place is kept
        ui.selected = Some("f1".into());
        ui.set_at("f1", [f1[0], f1[1] - 2.0]);
        assert_eq!(ui.part("f1").unwrap().by, [0.0, -2.0]);
        // all it joins moved alike: it goes along, the shift with it
        for id in ["a", "b", "c"] {
            let at = ui.eff_at(id).unwrap();
            ui.set_at(id, [at[0] + 3.0, at[1] + 1.0]);
        }
        ui.recompute_layout();
        assert!(near(ui.eff_at("f1").unwrap(), [f1[0] + 3.0, f1[1] - 1.0]));
        assert!(near(ui.eff_at("f2").unwrap(), [f2[0] + 3.0, f2[1] + 1.0]));
        // `place`, and back
        let was: Vec<_> = ui.nodes.iter().map(|n| (n.id.clone(), ui.eff_at(&n.id).unwrap())).collect();
        ui.put_places(ui.place_on_guide().into_iter().map(|(id, at)| (id, Some(at))).collect());
        for (id, at) in ui.place_on_guide() {
            assert!(near(ui.eff_at(&id).unwrap(), at), "{id}");
        }
        let back = ui.before_place.take().unwrap();
        ui.put_places(back);
        for (id, at) in was {
            assert!(near(ui.eff_at(&id).unwrap(), at), "{id}");
        }
    }

    #[test]
    fn x_twice_deletes_and_any_other_key_does_not() {
        use gtk::gdk::Key;
        let (ours, theirs) = UnixStream::pair().unwrap();
        theirs.set_nonblocking(true).unwrap();
        let mut hub = BufReader::new(theirs);
        let mut sent = || {
            let mut line = String::new();
            let _ = hub.read_line(&mut line);
            serde_json::from_str::<serde_json::Value>(&line).unwrap_or_default()
        };
        let mut ui = row_map(&[("a", 0.0), ("b", 4.0), ("c", 8.0)], &[("a", "b"), ("b", "c")]);
        (ui.cfg.arcs[0].id, ui.cfg.arcs[1].id) = ("f1".into(), "f2".into());
        ui.hub = Some(ours);
        // nothing chosen, nothing done
        assert!(ui.key(Key::x) && ui.deleting.is_none());
        // an arrow is chosen by a click on its line, a node before it
        let (a, b) = (ui.center("a").unwrap(), ui.center("b").unwrap());
        ui.click((a.0 + b.0) / 2.0, a.1 + 3.0);
        assert_eq!((ui.selected.as_deref(), &sent()["id"]), (Some("f1"), &json!("f1")));
        assert!(ui.key(Key::m) && ui.moving.is_none());
        assert!(ui.key(Key::a) && !ui.linking);
        ui.click((a.0 + b.0) / 2.0, a.1 + 60.0);
        assert_eq!(ui.selected, None);

        ui.click(b.0, b.1);
        sent();
        ui.key(Key::x);
        assert_eq!(ui.marked, ["f1", "f2", "b"]);
        assert_eq!(ui.notice.as_deref(), Some("x again: delete b and its arrows f1, f2   (any other key: no)"));
        assert!(sent().is_null());
        // something else in between
        ui.key(Key::Escape);
        assert!(ui.marked.is_empty());
        ui.key(Key::Delete);
        assert!(sent().is_null());
        ui.key(Key::x);
        assert_eq!(sent(), json!({"pane": "map", "on": "row.delete", "ids": ["b"]}));
        // not where the rows are not edited
        ui.cfg.view = "direct".into();
        ui.key(Key::x);
        ui.key(Key::x);
        assert!(sent().is_null() && ui.deleting.is_none());
    }

    #[test]
    fn text_frames_the_name_and_gives_the_frames_room() {
        let named = |view: &str, name: serde_json::Value| {
            let def = json!({"name": "t", "view": view, "cell": [48, 48], "nodes": [{"id": "a", "at": [0, 0], "name": name}, {"id": "b", "at": [1, 0], "name": " "}],
                "arcs": [{"id": "f1", "from": "a", "to": "b"}, {"id": "f2", "from": "a", "to": "a"}]});
            let def = serde_json::from_value::<HubDef>(def).unwrap().drawn();
            Ui::new(def.cfg, def.nodes, "monospace".into(), None)
        };
        let ui = named("text", json!("a name that is rather long"));
        assert_eq!(ui.nodes.iter().map(Node::words).collect::<Vec<_>>(), ["a name that is rather long", "b"]);
        let (a, b) = (ui.outline("a").half(), ui.outline("b").half());
        assert!(a[0] > 60.0 && b[0] < 20.0 && a[1] == b[1]);
        // one cell apart they are clear of each other; the map's own cell is as it was
        assert!(!overlapping(&ui) && (ui.cell()[0] - a[0] - b[0] - BETWEEN).abs() < 1e-9 && ui.cell()[1] == 48.0 && ui.cfg.cell == [48.0, 48.0]);
        assert_eq!(ui.shown_rows()["a"]["size_"], json!([2.0 * a[0], 2.0 * a[1]]));
        // the arrow comes out where the frame ends, and a click by that end is on the node
        let route = &ui.routes()[0];
        let line = route.as_ref().unwrap().between(|p| ui.outline("a").clear(p, 0.0), |p| ui.outline("b").clear(p, 6.0));
        let (ca, cb) = (ui.center("a").unwrap(), ui.center("b").unwrap());
        assert!((line[0].0 - ca.0 - a[0]).abs() <= 1.0 && (cb.0 - line[1].0 - b[0] - 6.0).abs() <= 1.0);
        assert_eq!(ui.hit(ca.0 + a[0] - 1.0, ca.1).as_deref(), Some("a"));
        assert_eq!(ui.hit(ca.0, ca.1 + a[1] + 1.0), None);
        // digits saved as a number are a name too
        assert_eq!(named("text", json!(12)).nodes[0].words(), "12");
        // no more than it must: with the other a row away, or two cells, less will do
        let mut far = named("text", json!("a name that is rather long"));
        far.set_at("b", [2.0, 0.0]);
        far.recompute_layout();
        assert!(far.cell()[0] < 0.6 * ui.cell()[0] && !overlapping(&far));
        far.set_at("b", [1.0, 1.0]);
        far.recompute_layout();
        assert!(far.cell()[0] == 48.0 && far.cell()[1] < 60.0 && !overlapping(&far));
        far.set_at("b", [0.2, 0.1]);
        far.recompute_layout();
        assert_eq!(far.cell(), [48.0, 48.0]);
        // on the rings the cell stays square
        far.set_at("b", [1.0, 0.0]);
        far.cfg.lattice = "concentric".into();
        far.recompute_layout();
        assert!(far.cell()[0] == far.cell()[1] && far.cell()[0] > 100.0 && !overlapping(&far));
        // a version compared with is drawn in the same cell
        let mut ui = ui;
        ui.overlay = Some(Box::new(overlay_from(&snapshot_json(&named("text", json!("b"))), 1, "monospace").unwrap()));
        ui.sync_overlay();
        assert_eq!(ui.overlay.as_ref().unwrap().map.cell(), ui.cell());
        // in the others a name changes nothing
        for view in ["map", "name", "color", "direct"] {
            let ui = named(view, json!("a name that is rather long"));
            assert!(ui.sizes.is_empty() && ui.cell() == [48.0, 48.0] && ui.outline("a") == Outline::Circle(NODE_R));
        }
    }

    #[test]
    fn uid_is_the_map_drawn_twice_as_large() {
        let made = |view: &str| {
            let def = json!({"name": "t", "view": view, "cell": [56, 64], "nodes": [{"id": "a", "at": [0, 0], "name": "注文を受ける"}, {"id": "b", "at": [2, 0]},
                {"id": "service", "at": [1, 0.1], "label": "long and drawn in map only"}, {"id": "d", "at": [2.3, 0.7]}],
                "arcs": [{"id": "f1", "from": "a", "to": "b"}, {"id": "f2", "from": "a", "to": "a"}, {"id": "f3", "from": "b", "to": "a"}, {"id": "f4", "from": "d", "to": "a"}]});
            let def = serde_json::from_value::<HubDef>(def).unwrap().drawn();
            Ui::new(def.cfg, def.nodes, "monospace".into(), None)
        };
        let (mut map, mut uid) = (made("map"), made("uid"));
        for lattice in ["grid", "concentric"] {
            for ui in [&mut map, &mut uid] {
                ui.cfg.lattice = lattice.into();
                ui.recompute_layout();
            }
            assert_eq!((uid.cell(), uid.cfg.cell), (map.cell().map(|v| 2.0 * v), [56.0, 64.0]));
            for n in &map.nodes {
                let (p, q) = (map.center(&n.id).unwrap(), uid.center(&n.id).unwrap());
                let (a, b) = (map.outline(&n.id).half(), uid.outline(&n.id).half());
                // about the picture's own origin
                let o = (map.at_px([0.0; 2]), uid.at_px([0.0; 2]));
                assert!((q.0 - o.1.0 - 2.0 * (p.0 - o.0.0)).abs() < 1e-9 && (q.1 - o.1.1 - 2.0 * (p.1 - o.0.1)).abs() < 1e-9);
                assert_eq!(b, a.map(|v| 2.0 * v));
            }
            // each arrow goes the same way, past the same nodes, a loop too
            for (r, s) in map.routes().iter().zip(uid.routes()) {
                let (r, s) = (r.as_ref().unwrap(), s.unwrap());
                assert!((s.length() - 2.0 * r.length()).abs() < 1e-6);
            }
        }
        let said = uid.shown_rows();
        assert_eq!((&said["a"]["uid_"], &said["b"]["uid_"], &said["service"]["uid_"]), (&json!("a 注文を"), &json!("b"), &json!("ser…")));
        let c = uid.center("a").unwrap();
        assert_eq!((uid.hit(c.0, c.1 + 31.0).as_deref(), uid.hit(c.0, c.1 + 33.0)), (Some("a"), None));
        // `fit` gives the cell of `map`, in which these have room
        uid.cfg.lattice = "grid".into();
        assert!(uid.fit_cell() && !overlapping(&uid));
        assert_eq!(uid.cell(), uid.cfg.cell.map(|v| 2.0 * v));
        assert!(shown_columns("uid").iter().all(|(_, (f, _))| ["place", "uid", "twice"].contains(&f.as_str())));
    }

    #[test]
    fn what_is_shown_is_said_by_row() {
        let ui = converging();
        let rows = ui.shown_rows();
        let at = |row: &str, column: &str| rows.get(row).and_then(|r| r.get(column)).cloned();
        let near = |v: serde_json::Value, id: &str| {
            let (v, at): ([f64; 2], _) = (serde_json::from_value(v).unwrap(), ui.eff_at(id).unwrap());
            (v[0] - at[0]).hypot(v[1] - at[1]) < 0.002
        };
        assert_eq!(at("a", "at_"), Some(json!([0.0, 0.0])));
        assert!(near(at("f2", "node_at_").unwrap(), "f2"));
        assert!(near(at("c", "merge_at_").unwrap(), "c_merge") && near(at("c", "at_").unwrap(), "c"));
        assert_eq!((at("f2", "at_"), at("a", "merge_at_"), rows.get("s"), rows.get("c_merge")), (None, None, None, None));
        // every function named there is one of ours
        assert!(shown_columns("direct").iter().all(|(_, (f, _))| ["place", "midway"].contains(&f.as_str())));
        assert!(shown_columns("text").iter().all(|(_, (f, _))| ["place", "text_size", "room"].contains(&f.as_str())));
        assert_eq!([shown_columns("map").len(), shown_columns("color").len()], [1, 1]);
        let names = |view: &str| shown_columns(view).into_iter().map(|c| c.0).collect::<std::collections::BTreeSet<_>>();
        assert_eq!((names("color+direct"), shown_columns("color+direct").len()), (names("direct"), 3));
        // an empty shift is none, and still says that arrows meet
        let ui = direct_ui(json!([{"id": "a"}, {"id": "b", "merge": null}]), json!([{"id": "f1", "from": "a", "to": "b", "node": null}]));
        assert_eq!(ui.part("b_merge").unwrap().by, [0.0, 0.0]);
        assert!(ui.part("a_merge").is_none());
    }
}
