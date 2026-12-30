# Structure — principles, what exists, division, decisions

## Principles

- **One kind of thing** (`ptopmap.md#d-uniform-node`): a node, all one size.
- **Connection is the invariant** (`ptopmap.md#d-connection-invariant`): nothing floats, so
  nothing needs a type.
- **Data is the source, the SVG a view**: a map is JSON; the picture is derived and re-derived.
- **Lazy where it pays**: ports and arc paths are computed when drawn, not stored.
- **Meet tezcatlipoca at a seam, not inside it**: interop goes through the bus, by a path and
  a command.
- **JSON throughout**: L0 / L1 / L2, the table's rows, the import's output — all JSON.
- **The hub is the model, each pane a view**: Elixir defines a pane, Rust renders it, and a
  user action is a message back to the hub (`bus.md`, `ui.md`).

## Who does what  {#d-three-languages}

| Language | Job | What already exists |
|---|---|---|
| **Haskell** | pure transforms of data, as programs called by a command: `abstract-nonsense` (a diagram's file → the object list), `recipe` (what is saved, and its tree), `undirect` (a store from before the views → its source), `flow` (the places the arrows give, and the way back), `activity` (a draft for tezcatl's `activity.json`). All are in [haskell_svgs](https://github.com/Crux-xurC/haskell_svgs), none here. `direct`, `place` and `fit` are the window's (`#d-circle-primitive`) | `self_tools`' `Tzp.Tool` (a resident line protocol). `cell` (grid maths) and `fire` (staged drawing; arcs keep their *answers*, not coordinates). |
| **Elixir** | the routing/comms hub: carry changes between the SVG, the table and the dictionary; be the seam to tezcatlipoca | tezcatlipoca's bus. `tools.ex` calls tools by `resident`/`oneshot`/`server`, expanding a `path` parameter whole. |
| **Rust** | the window (option A: one window, panes as widgets): `map` is flagman's own interactive drawing, `table`/`dictionary`/`command` are widgets, `dialogue` is a VTE on the engine; live reflection. It also does **`place` / `fit`** — the circle/ring geometry primitive (`#d-circle-primitive`) and the lattice — since placement is interactive and SVG-facing, done where it is drawn | GTK4 + librsvg + VTE; the split layout is borrowed from tezcatlipoca, the rendering is new (`ui.md`). **The genuinely new part.** |

The rows' files have two writers, the table (VisiData saves its file) and the hub, which settles between
them (`bus.md#two-writers`). All else of a map, and its recipe, the hub alone writes.

## What already exists — build on it, not from nothing  {#existing}

- **The Elixir call definition** is `tezcatlipoca/app/bus/lib/tools.ex`. Declare a tool in
  `~/.config/tezcatlipoca/tools/NAME.json` (`mode`, `cmd`, `verbs`) and its verbs become the
  bus's. Three modes:
  - `resident` — kept running; a request a line on stdin, its answer a line on stdout, matched
    by id (idle timeout 600 s);
  - `oneshot` — `cmd ++ ["--once", VERB, PARAMS-JSON]`, the answer the JSON on stdout;
  - `server` — a WebSocket the tool listens on (`ws://127.0.0.1:PORT/PATH`), the same messages
    as resident.
  - A `path`-typed parameter is expanded whole from where it was asked — this **is** the
    "path and command" interop.
- **The Haskell engine** is `self_tools`' `Tzp.Tool`: `cell` (cell.of / cell.at), and the
  staged drawing `fire` (a JSONL table: `at` / `from`-`to` / `size` / `arrow`+`answers` /
  `look`). Still **missing** there: `arrow` and the line-drawing tools, table → SVG,
  canvas-rectangle → table.
- **The arrow is already designed** in `self_tools/haskell/docs/fire.md` (`arrow <tool>
  <row>`; the tool asks the questions, the row keeps `answers`, the path `d` is not stored).
  The parameters flagman's `direct` hands each arc are those `answers`.
- **A table edited into a drawing already exists**: tezcatl's netlist / matrix
  (`tezcatl …#d-netlist`, `#d-matrix-edit`). A graph is a table, edited (pure: set a cell, add /
  delete a row), saved by another command under a sha256 `base` guard, and rendered to SVG.
  flagman reuses this *pattern* for `table` → SVG; the renderer is flagman's Haskell engine
  (netlist_server stays for circuits).
- **The table and the dictionary already have their mechanisms.** tezcatlipoca's VisiData
  (`tzp_sheets.py`): a `Said` cell edit is *said* to the bus, the sheet reloads on a topic
  (the `grid:FILE` pattern) — flagman's `table` is that over the map's rows, under tmux.
  tezcatl's suggestion shell (`tezcatl …#d-suggestions`, `#d-dictionary`): pure candidates a
  person chooses, the shell not resolving the Shift keys (the layout does) — flagman's
  `dictionary` is that, bound to the table's current cell.

## Decisions

| `D-` | What | Where |
|---|---|---|
| `D-new-project` | a separate program, not a mode of tezcatlipoca | this file, below |
| `D-identity` | every row is an arrow (`id`, `from`, `to`); a node is the one from itself to itself | `ptopmap.md#d-identity` |
| `D-views` | a view is a use or several joined (`color + direct`), each value kept once by id; rows are edited in `map`, `name`, `text`, `uid`, `icon` and `color`; `direct` adds two columns and no rows | `ptopmap.md#d-views` |
| `D-sort` | numbers are closed up only by the `sort` command, which refuses a node joined to nothing | `ptopmap.md#d-sort` |
| `D-complexify` | the plain map, `id`, `from`, `to`, is the base; a complexification (`map` the first) adds columns, never rows, and independent ones compose | `ptopmap.md#d-complexify` |
| `D-adjoint` | a use adds empty columns (left adjoint to forgetting them); what a person gave and what is computed from it are kept apart (`window/uses.json`) | `ptopmap.md#d-adjoint` |
| `D-recipe` | what is edited is provisional; `save` and `branch` put only what each use adds in one file for all maps, by the map's id; the tree of it is computed and only looked at, and a row's command goes to the command line by the hub's own clip | `bus.md#d-recipe`, `ui.md#clip` |
| `D-back` | what a use's picture means for the map below is chosen by named functions (`back`), and asked for, not done by itself (`flow`, the command `back`) | `ptopmap.md#d-back` |
| `D-candidates` | uses are cut small and stacked, each listed with what it needs; `text` on `name`, then `shape` over it; `uid` on `name`, then `icon` over it (`shape` decided, not built) | `ptopmap.md#d-candidates` |
| `D-uniform-node` | one node kind, one size; relations and merges are points in `direct`, not rows | `ptopmap.md#d-uniform-node` |
| `D-connection-invariant` | every node wired; no type needed | `ptopmap.md#d-connection-invariant` |
| `D-containment-morphism` | containment is an arrow, parent → child | `ptopmap.md#d-containment-morphism` |
| `D-kind` | what a row stands for is said over the map, in `kind`: `contain`, `iso`, `whole`; `contain` draws the regions | `ptopmap.md#d-kind` |
| `D-provenance` | no transform makes a row, so none is marked `derived`, but in a store from before the views | `ptopmap.md#d-provenance` |
| `D-pipeline` | import → place → fit → draw; `direct` is a view | `ptopmap.md#d-pipeline` |
| `D-three-languages` | Haskell transforms (haskell_svgs) / Elixir hub / Rust window | this file, above |
| `D-reuse-substrate` | the engine and hub reuse self_tools and the tezcatlipoca bus | `#existing` |
| `D-interop-path-command` | interop is the bus's path + command, not direct file writes | `#existing` |
| `D-window-one` | one Rust window (option A), the five panes as widgets | `ui.md` |
| `D-pane-view` | the hub is the model; each pane a view it defines and Rust renders; a pane action is a message to the hub | `ui.md`, `bus.md` |
| `D-table-visidata` | the table is VisiData over the map's rows, under tmux (reusing `tzp_sheets.py`), not a new widget | `ui.md` |
| `D-dictionary-cell` | the dictionary is tezcatl's suggestion shell bound to the table's current cell; its source switches by the cell's column | `ui.md` |
| `D-node-glyph` | the node glyph is a ring (its identity arrow) + id + colour (colour carries kind); icons are a use, not in the base | `ptopmap.md#d-uniform-node` |
| `D-button-palette` | the `button` pane (was `command`) holds map-level commands (bulk pipeline, guide changes); the `palette` is the full list, a button its composed, pinned form; per-element edits are not here (table / map resolve them); both emit `run` | `ui.md#commands` |
| `D-pipeline-elixir` | every command runs through the hub (Elixir): it runs the Haskell binaries and triggers place / fit; the window and table only send `run` and render | `ui.md#commands` |
| `D-map-table-link` | a click in the map sends the node id over the bus to VisiData, which moves its cursor to that row | `ui.md`, `bus.md` |
| `D-lattices` | nodes placed on one of three lattices — grid (square, reuses tezcatlipoca's cell) / honeycomb / concentric; background tiled the tezcatlipoca way | `ptopmap.md#d-lattices` |
| `D-guide-parts` | a lattice is a guide part, acquired (user JSON) or generated, composed and run | `ptopmap.md#d-lattices` |
| `D-circle-primitive` | equidistant-on-circle placement = a counter + a point calculation, written in Rust (SVG-direct); `within` arcs inside the circle, other arcs outside | this file, below |
| `D-map-interaction` | the map is edited select-then-verb (`m` move, `c` snap-to-nearest); verbs are read only while the map holds the selection, so they never clash with the terminal panes; pan / zoom are local view transforms | `ui.md#map-interaction` |

### D-new-project  {#d-new-project}

The tools exist already — a canvas, objects and a bus in tezcatlipoca, the Haskell tool
pattern and `fire` in `self_tools`, more in `tezcatl netlist`. flagman is still its own
program: its concern (one live, mouse-driven map), its model (PtoPmap) and its new part (the
Rust interactive window) are its own, and it would distort the others to fold them in. It
reaches them through the bus instead, by a path and a command.

### D-circle-primitive  {#d-circle-primitive}

Seating a node's arcs around its circle is split into two small pieces:

- a **counter** — how many arcs the ring carries and which slot each takes, counted separately
  for the two sides (see the default below);
- a **point calculation** — from a centre, a radius and a slot `k` of `N`, the `(x, y)` on the
  circle (equidistant, angle `2π·k/N` with an offset). Provisional, so equidistant is enough.

Both are written in **Rust**, not Haskell: the ring is foundational and maps straight onto what
the renderer draws (SVG coordinates), so it belongs next to the drawing. With Crux, `place` (and
`fit`) as a whole moved to the window for the same reason — placement is interactive — so there is
no cross-language call to make. Done in `window/src/place.rs`: nodes that carry an `at` are kept,
the rest are placed (children on a ring around their parent, others at the average of their placed
neighbours, isolated ones on a grid), computed each time the model changes, not stored.

**The default sides.** A node's containment arcs — seat **inside** the
circle (children nested within the parent's disk); every other arc — its relations to peers —
seats **outside**. So containment radiates inward and relation outward, and the two never fight
for the same slots. This is the default a map can later override.

This is why `direct` emits containment as a bare arc (`ptopmap.md#d-containment-morphism`): it is
one of the parent's arcs, so the counter can place it — on the inside.
