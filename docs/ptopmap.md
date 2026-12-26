# PtoPmap — the map and its JSON

A PtoPmap (a *point-to-point map*) is a set of **nodes** and the **arcs** that wire them.
It is generated from mermaid or from JSON by hand, and every later form (coordinates, the
SVG) is derived from it.

## One node, one size  {#d-uniform-node}

Every element is a node, drawn at the same size. There is no edge type and no group type:

- a **relation** `f : A → B` is a node, wired `A → (f) → B`;
- a **junction / merge** where several arcs meet is a node;
- **containment** of a child in a parent is the parent's *inclusion morphism* onto the
  child — itself a connection (see the invariant).

Why: when relations are nodes, every arc is a plain, attribute-free adjacency, and the
picture is regular — one glyph, laid again and again. (The glyph is deliberately plain: a
circle, the id, and a colour; `ui.md`.)

## Connection is the invariant  {#d-connection-invariant}

Every node is wired to at least one other node. An isolated node is not a valid map.

Because of this there is nothing left to tell nodes apart by: a "pure data" node that
floated free would have needed a type, but it cannot exist. A container is not an exception —
its containment of a child **is** a connection (`#d-containment-morphism`).

## Containment is a morphism  {#d-containment-morphism}

`within: <parent-id>` reads as a morphism **parent → child**: the inclusion of the child in
the parent. It counts as a connection, so a node that only contains others still satisfies
the invariant, and multi-scale falls out of it: a parent drawn at a higher altitude is one
node of the usual size; open it and its children are the map one level down.

In the source mermaid, containment may be written as a `subgraph`, or with set notation
(`⊂`, `∈`) on a link; either maps to `within` (`#d-import`).

## Provenance, not type  {#d-provenance}

The one non-visual thing a node carries is where it came from:

- **source** — it was in the mermaid/JSON the map was made from (the default);
- **derived** — a transform created it (a merge inserted by `direct`, a relation reified
  from an edge). Marked `"derived": true`.

Provenance is what lets the map be written back to mermaid, and tells layout which nodes it
is free to move or reshape.

## L0 — the map as written

No coordinates; logic only. A node may carry an optional seed position `at` that an importer
fills from mermaid, or that `direct` assigns at random — it is a hint for the first draw, not
the final cell.

```json
{
  "map": "orders",
  "nodes": [
    { "id": "acc",   "label": "Account", "color": "blue"  },
    { "id": "place",                     "color": "green" },
    { "id": "ord",   "label": "Order",   "color": "blue",  "within": "svc" },
    { "id": "svc",   "label": "OrderService", "color": "grey" },
    { "id": "m1",                        "color": "green", "derived": true, "at": [120, 40] }
  ],
  "arcs": [ ["acc","place"], ["place","ord"], ["place","m1"] ]
}
```

- `id` — unique; `^[A-Za-z][A-Za-z0-9_-]*$` (as tezcatlipoca's object ids). The glyph shows it.
- `label` — the full name (optional; for the table and a tooltip).
- `color` — the node's colour, which carries its kind (the per-file / per-type colouring; cf.
  the image in `ui.md`).
- `within` — the parent for the inclusion morphism (optional).
- `derived` — present and true only for nodes a transform made.
- `at` — optional seed `[x, y]`.
- `arcs` — directed `[from, to]`, no attributes.

An **icon** per node (a simpleicons / lucide glyph) was considered for the base and dropped as
too heavy for a primordial type; it may return later as an optional glyph over the circle
(`issues.md`).

## Import: the object list  {#d-import}

A diagram file is first turned into a **list**, one object or arrow a line (`flag-import list FILE`).
Whatever the source format, the list is what flagman opens.

```json
{"kind":"map","name":"orders"}
{"kind":"box","id":"svc","label":"Service","line":4}
{"kind":"node","id":"ord","label":"Order","note":"what it is","shape":"round","within":"svc","line":5}
{"kind":"arc","from":"place","to":"ord","label":"makes","dash":true,"line":7}
```

An arc also has `thick`, `both` (a head at each end) or `"head": false` when it is drawn so.
For mermaid it is made in three stages:

1. **Objects** are taken out with their labels; ids, links and the boxes' nesting remain.
2. **Arrows** are found in what remains by several **methods**, whose results are composed: the
   links as drawn; containment, completed from what stands in which `subgraph`; and membership
   stated on a link (`a -->|∈| S`, also `⊂ ⊆ ∋ ⊃ ⊇`). An object has one container: the same one
   from two methods is one arrow, a second one is dropped with a note. Containment is written as `within`.
3. Both are **sorted** as in the source, and keep its line number.

A line that is not understood is an error with its number, and there is no result: nothing is lost in
silence. An id that is only named in an arrow is noted, as a mistyped one would be. Colours and
styles (`classDef`, `style`) are passed over.

**To an SVG.** `flagman import FILE...` (decided with taro: a command, not a window) copies the file,
makes the list from the copy, lays it out and draws it, all kept in
`$XDG_DATA_HOME/flagman/imports/<name>/` (`<name>.mmd`, `.list.jsonl`, `.svg`, and `source`, the path it
came from; another file of the same name gets `<name>-2`). It needs no display and no hub. A file with a
mistake in it leaves its last good import as it was. The nodes are seated box by box down the page and,
in each, along the flow of the arcs (`place::by_boxes`, also `place` on the grid); the cell grows until
nodes and arc texts have room. The drawing is that of the diagram as written: `direct` is not run.

Checked against mermaid's own parser, on real files and generated ones, it differs in two places. In
`a---order`, with no space, mermaid takes the `o` (or an `x`) for the arrow's head and names the node
`rder`; here it is `order`. And a node that only a `style` line names is not made.

## The pipeline  {#d-pipeline}

Each step is a transform from one form to the next; the picture is the last.

1. **import** — mermaid (a flowchart; a `subgraph` is `within`) or JSON → the object list
   (`#d-import`) → **L0**.
2. **`direct`** — a directed graph decides the flow direction, reifies edges into relation
   nodes, and inserts merge nodes where arcs converge (all `derived`). First rough
   coordinates come from `at` or at random. It also gives each arc its **route parameters,
   not only its direction**: which way to bulge, what to avoid, dashed or solid, arrowhead or
   none, the ticks. These are the arc's *answers* (as in `self_tools`' `fire`); the arc's
   path is recomputed from them, never stored.
3. **`place`** — put each node on the map's **lattice** (`#d-lattices`); split each node's ring
   into N for its N arcs (computed here, lazily, never stored) → **L1**. The ring split is a Rust
   primitive — a counter and a point-on-circle calculation (`structure.md#d-circle-primitive`).
   By default a node's `within` arcs (its children) seat **inside** the circle and every other arc
   **outside**, so containment radiates inward and relation outward. `place` runs in stages: the
   mermaid-known nodes (`derived: false`) are seated first, the reified relation and merge nodes
   after, from where those landed (`issues.md`).
4. **`fit`** — choose the cell size so the labels fit (an id too long for the circle goes under
   it), and turn each arc into an arrow along
   the grid → **L2**, a placed map ready to draw.

Interop with tezcatlipoca's `FILE.objects.jsonl` is a goal for L2, but by a **path and a
command** (the bus's tool protocol), not by flagman writing tezcatlipoca's files; whether L2
*is* that format is open (`issues.md`).

## The lattice  {#d-lattices}

`place` snaps the nodes to one lattice (one map, one lattice; shown in the map's def, `ui.md`):

- **grid** (square) — the default. The tezcatlipoca cell: one cell W × H laid again and again
  from a corner (`tzp grid make`, the `cell` tool, `tezcatlipoca …#d-grid-cell`). Four (or eight)
  neighbours; it matches the image in `ui.md`. **The first slice uses this.**
- **honeycomb** (hex) — up to six neighbours a node; denser, arcs at 60°, a ring split into six
  falls out. Needs hex-cell maths (a new tool beside `cell`).
- **concentric** (radial) — a centre and rings; suits a hub and its spokes (point to point) and
  depth: `within` can read as an inner ring. Sized from the object count: `short = N + 2` (the
  objects could line up straight, with a cell of margin each end), so the guide is `short` rings
  with `short` dots on each. Built in the window (`guide.rs`).
  `place` seats the nodes on the dots, and the ring follows the structure: the deeper a node is nested the further in, a relation or merge
  node outside every container furthest out. A container, drawn as a region, takes no dot: it is
  in the middle of what it holds.

The background is laid the tezcatlipoca way — a one-cell SVG tiled and overlaid
(`tezcatlipoca …#d-grid-cell`) — square reusing it directly, honeycomb and concentric each
getting their own tiled background. Whichever the lattice, the node glyph (circle + id + colour)
sits at its place and its ring is split into N for its arcs (`#d-uniform-node`).

A lattice is a **guide part**: either **acquired** (a user-defined JSON, as a declared matrix
kind is in tezcatl) or **generated** (computed by a tool at a granularity), then composed with
the map and run. So grid / honeycomb / concentric are the first generated parts, and a hand-made
guide drops in the same way.

The guide is a **layer** (`ui.md#layers`): it is drawn, and it says which of its points is nearest
(`c`). It does not decide where a node is: an `at` is in cells, `[across, down]`, on every guide, so
changing the guide moves nothing. Only `place` lays the nodes out on it, and that can be undone.
