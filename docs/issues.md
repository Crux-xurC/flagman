# Open questions and next steps

The **"State" section near the end is the authoritative current snapshot** (what is built, how to
run it, and what is next). Above it: the decisions taken (`Decided`), the open questions (`Open`),
and the original plan (`The plan`), kept as the record of how we got here.

## Decided

- **The name.** PtoPmap = a *point-to-point map*; the project is flagman (from *flag
  manifold*).
- **Window toolkit.** GTK4 + librsvg + VTE, reusing tezcatlipoca's window.
- **Window & panes.** One Rust window (option A); five slots, six surfaces by the split in
  `ui.md`. Declarative widgets — `map` (flagman's own interactive drawing), `command` (a
  one-line commandlet), `palette` (the command list; `command` is its shortcut), `dictionary`
  (fixed). Terminal panes — `table` (**VisiData over the map's rows under tmux**, reusing
  `tzp_sheets.py`) and `dialogue` (a VTE on the engine, swapping into the palette's slot). The
  hub defines each (declarative: a `def`; terminal: a path + command + topic).
- **Node glyph.** A ring + id + colour, the node's identity arrow (`ptopmap.md#d-identity`); colour carries kind. Icons are dropped from the base
  (too heavy for a primordial type).
- **Map ↔ table link.** A click on a node sends its id over the bus to VisiData, which moves its
  cursor to that row; the dictionary's `Shift+→` is the other direction (`ui.md`, `bus.md`).
- **Lattice.** Nodes sit on one of grid / honeycomb / concentric (`ptopmap.md#d-lattices`); the
  background is tezcatlipoca's tiled grid. The map pane's `def` is specified in `ui.md`.
- **The dictionary.** tezcatl's suggestion shell bound to the table's current cell; the
  candidate source switches by the cell's column. `Shift+→` opens it on the cell, `Enter`
  inserts back, `Shift+←` leaves (`ui.md`).
- **L2 ↔ tezcatlipoca.** By a **path and a command** through the bus's tool protocol
  (`tools.ex`: a `path` parameter, modes resident/oneshot/server), not by writing
  tezcatlipoca's files directly.
- **The arrow.** A route tool that keeps its *answers* (as in `self_tools`' `fire`'s
  `arrow`); `direct` hands each arc its parameters, and the path is recomputed, not stored.
- **Build.** One `~/my_app` flake over Haskell, Elixir and Rust (`self-tools` is already a
  flake package).
- **Doc language.** English committed, with a Japanese companion (`*.ja.md`, kept out of git).

## Open

- **self_tools under the one flake.** A Haskell tool's manifest `cmd` must point at a built
  binary the bus can find. Review `self_tools/haskell/README.md` ("For the bus") and settle
  how flagman's tools get their `cmd`.
- **mermaid.** Parse the flowchart subset ourselves, or take a dependency? — ourselves (`ptopmap.md#d-import`).
- **Lattice maths.** `grid` reuses the `cell` tool; `honeycomb` and `concentric` need new
  cell maths beside it. Grid is first; the other two come later.
- **Reuse vs duplicate.** Fix the boundary between flagman's new code and the reuse of
  `self_tools`' `fire`/`cell` + the bus, before the first slice.
- **Node size.** The inspiration varies it; flagman keeps it uniform — confirm nothing is lost.
- **`direct`: coordinates & answers (deferred).** `d-pipeline` has `direct` also seed rough
  coordinates (`at`, or random) and give each arc its route **answers** (bulge, avoid, dash,
  head, ticks; as in `self_tools`' `fire`). Both are left out of this slice — `direct` settles the
  graph, and `place` / `fit` bring the picture, in stages (see `place` below). `at` is not yet on
  `Node`.
- **The grid lattice vs the containment circle.** `place`'s first lattice is `grid`
  (`d-lattices`), but a parent's children seed equidistant on its *circle* (below). These are a
  provisional seed and a final snap; settle how the circle seed meets the grid snap when `place`
  is built.

## The plan (order agreed with Crux)

JSON throughout. Reuse tezcatl's netlist / matrix *pattern* (`tezcatl …#d-netlist`,
`#d-matrix-edit`): a graph is a table, edits are pure, another command saves (sha256 `base`
guard) and renders to SVG.

**(a) Copy into flagman, and the procedure**

1. **Import mermaid → L0 (JSON).** — **done**: `haskell/` (`flag-import`, `Flagman.Mermaid`),
   test green. In three stages, by way of the object list (`ptopmap.md#d-import`); every node
   grey for now (colour by kind later). Written here rather than taking mermaid's own parser, which
   needs Node and 120 MB; that one served to check it, on real files and generated ones.
2. **The procedure — add the intermediate objects** (`direct`) — **done**: `haskell/`
   (`flag-direct`, `Flagman.Direct`; since then the window's, `window/src/direct.rs`), test green. What follows is how it was then: now it is a view, and makes no rows (`ptopmap.md#d-views`). L0 JSON → directed L0 JSON. It **reifies**
   each arc `(A,B)` into a derived relation node `r` (`A→r→B`), **merges** relations that
   converge on a node behind a derived merge node, and marks every node it makes `derived`. Ids
   are minted from the endpoints (`A_B`, `B_merge`, with a numeric suffix on a clash), so it is a
   pure function of its input. `Node` gained a `derived` field and L0 gained `FromJSON`/`decodeL0`
   so `flag-import | flag-direct` is a JSON pipeline.
   - **Containment is a connection** (decided with Crux): a source node's `within: P` is emitted
     as a bare arc `P → child` (`d-containment-morphism`), kept
     unreified and unmerged. As one of `P`'s arcs it takes a ring slot, so `place` can seat the
     children around `P` by the same ring-split-into-N. (The source is now an arrow's row of kind `contain`.) References are **validated** (a dangling `within` errors); a derived
     node **inherits** a parent only when its two neighbours agree, as a drawing hint (no arc).

**(b) The table → SVG command**

3. `place` (grid lattice first) + `fit` → the placed map — **done** (the window; the arcs' routes, `fit`'s other half, are still
   straight lines). The output SVG is produced by `reflect`
   (a versioned snapshot), not a Haskell renderer.
   - **`place` is staged** (agreed with Crux). First seat only the **mermaid-known** nodes
     (`derived = false`): a parent's children go **equidistant on its circle** (the
     ring-split-into-N, `ptopmap.md#d-uniform-node`) — a provisional seed, so equidistant is
     enough. **Then**, in a following stage, seat the **derived connection objects** (the relation
     and merge nodes, which the table alone does not show) from where the source nodes landed. The
     `derived` flag `direct` sets is what separates the two stages.
   - **The circle is a Rust primitive** (`structure.md#d-circle-primitive`): a counter and a
     point-on-circle calculation. `place` / `fit` ended up **in the window (Rust)** too, so there
     is no cross-language call; it lives in `window/src/place.rs`. Default sides: `within` arcs
     **inside** the circle, other arcs **outside**.

The guide part (lattice) is acquired or generated and composed (`ptopmap.md#d-lattices`); grid is
first. **(a) and (b) are done; the live progress and the next steps are in the "State" section
below — the authoritative snapshot.**

State: flagman is its own git repo with

- the **Haskell programs**, in [haskell_svgs](https://github.com/Crux-xurC/haskell_svgs), an input of the flake: `abstract-nonsense` (the importer), `recipe`,
  and `undirect` (a former directed store → its source). There is no Haskell in this repository any more;
- the **Rust window** (`window/`, `flagman-window`, gtk4-rs): one GTK4 window with the five panes
  laid out by the skin's split tree (nested `gtk::Paned`). The **map** pane draws the scene with
  cairo (grid, containment regions, directed arcs with ticks, node glyphs); the **table** pane is
  VisiData under tmux (a VTE), on the same file the map draws from. The other three panes are
  tagged placeholders. Run it with `nix develop .#window -c cargo run`; a static preview is
  `mock/layout.html`. When `$FLAGMAN_HUB` names the hub's socket it renders the hub's `def`;
  otherwise it reads the files. **Map interaction** (`D-map-interaction`): a click selects a node;
  with one selected, `m` moves it (drag; click/Enter commit, Esc cancel) and `c` snaps it to the
  nearest lattice point; `select` and `node.move` go to the hub (else the log). In hub mode it also
  **takes the hub's later `def` updates** on a reader thread (an `async-channel` to the main loop)
  and redraws, so a table edit reaches the map. The table's VisiData is loaded with
  `window/visidata/flagman_vd.py`, which reloads the sheet when the node file changes (a map move
  shows in the `at` column) and saves to the file on each cell edit (a table edit reaches the map
  with no `Ctrl+S`). **Placement** (`window/src/place.rs`, `#d-circle-primitive`):
  a node without an `at` is positioned — children on a ring around their parent, others at the
  average of their placed neighbours, isolated ones on a grid — computed when the model changes,
  not stored. The
  wheel **zooms** (centred on the pointer) and a middle-button drag **pans**; both are local view
  transforms, so select / move / hit-testing work in world coordinates;
- the **canonical store** both views share: node rows JSONL (the editable surface) + a map config
  (name, lattice, cell). The rows are arrows, nodes and all (`ptopmap.md#d-identity`). The committed `window/examples/orders.*` are **read-only seeds**: a
  plain run reads/writes a working copy at `$XDG_DATA_HOME/flagman/orders.nodes.jsonl` (the window
  and hub compute the same path; seeded from the example when missing), so running never dirties
  the repo. Override with `$FLAGMAN_NODES` / `$FLAGMAN_MAP`; the font with `$FLAGMAN_FONT`. The
  map config is saved beside the rows as `orders.map.json`, by the hub, on a guide or cell change. Delete the rows' working copy to reset both,
  and the movement log;
- the **hub** (`hub/`, `flag_hub`, Elixir/OTP, no deps): a small flagman hub — chosen with Crux
  over reusing tezcatlipoca's bus now. It listens on a Unix socket (`$FLAGMAN_HUB`, else
  `$TMPDIR/flagman.sock`), speaks newline-delimited JSON (the pane contract of `ui.md`), reads the
  same canonical store, and on connect sends the map pane its `def`. It keeps the connected panes
  and **broadcasts** a fresh `def` to them on a change. It is the writer for map edits (a
  `node.move` updates its model and rewrites the rows) and it **watches the node file**, so an
  outside write — a VisiData save — is reloaded and broadcast too (it tells its own writes from
  outside ones by the raw text, so no loop). Run it with `nix develop .#hub -c mix run --no-halt`.
  Built-in `JSON` (Elixir 1.18); OTP 27;
- a `flake.nix` pinned to `~/my_app`'s nixpkgs rev (shared GHC toolchain, no fresh download) with
  three dev shells: `default` (Haskell: cabal, HLS), `window` (Rust + the GTK4 stack mirrored from
  tezcatlipoca, plus visidata and tmux for the table) and `hub` (Elixir). **Packages**
  (`nix build .#hub`, `.#window`; the default is the app: launcher, desktop entry, icon):
  the hub is an escript with the example compiled in, the window has VisiData and tmux on its PATH.
  Their tests run in the build.
  The **window starts its hub** (`window/src/hub.rs`)
  and ends it, so every way of starting it is the whole app: the menu, `run/flagman`, `cargo run`. One
  map has one window, one hub (`$XDG_RUNTIME_DIR/flagman.sock`, a second ends at once) and one table;
  another map (`$FLAGMAN_NODES`) has its own. Without a hub the map says so. The table's tmux session is taken up again only if it was
  started with the same plugin, rows and hub. Deps are
  **pinned**: `flake.lock` + `window/Cargo.lock` are committed, the hub has none.

Both directions are live now (through the hub, in hub mode): a map move writes the rows and the
table's `at` follows; a table cell edit shows on the map at once (VisiData auto-saves each edit,
the hub broadcasts, the window redraws). `place` positions nodes without an `at`. The map
zooms with the wheel and pans with its scrollbars or a middle-button drag.

The **button** pane (`2.1.1`, was `command`) carries map-level commands (`D-button-palette`,
`D-pipeline-elixir`):

- `view: map` / `name` / `text` / `uid` / `icon` / `icon + color` / `color` / `direct` / `color + direct` — `run {verb: "view", args: {view}}`. `direct` has the rows of
  `map` and the columns `node` and `merge`; the window draws the arrows' nodes and the merges from them, and the map
  says when it is shown (`ptopmap.md#d-views`);
- `sort` — `run {verb: "sort"}`: the hub closes up the numbers, or refuses (`ptopmap.md#d-sort`). It answers
  with a word for the map, `{"pane":"map","on":"said","text":…,"mark":[ids]}`: shown until the next key or
  click, the marked nodes ringed red;
- `grid` / `concentric` — `run {verb: "guide", args: {lattice}}`; the hub sets `cfg.lattice` and
  broadcasts. On **concentric** the window sizes the guide from the object count — `short = N + 2`
  rings, `short` dots each (decided with Crux) — and draws the rings and dots (`guide.rs`). No node moves, and `m` / `c` work on
  either guide: `at` is in cells on both, `c` goes to the guide's nearest point. The cell is square on
  the rings, so that they are round;
- `place: all nodes on the guide` — a new `at` for every node, by structure (rings) or by neighbours
  (grid), sent as one `run {verb: "place", args: {at, from}}`; `place: undo` gives the former ones
  back, for as long as the window is open;
- `reflect` — snapshot the current realization as a version (`ui.md#commands`): a
  `flagman+<name>.<seq>.{json,svg}` pair under `$XDG_DATA_HOME/flagman/versions/`, FIFO
  (`KEEP_VERSIONS = 8`). The SVG is cairo's render of the map; the JSON is the diagram with its
  geometry. Window-local (the SVG is cairo's, as with `place` / `fit`). The reflection keeps the
  **diagram (ids + arcs) invariant**; the geometry is one realization. Unit-tested: render writes
  an SVG, the snapshot keeps ids + arcs.

The button pane is **dropdowns** (`MenuButton`s), one for each group, built from a command catalog
(`window/commands.json`) by two reusable pieces — `commands()` (the catalog provider) and
`dropdown()` (the widget); a `local` verb (`reflect`) runs in the window, the rest send `run`.
A second dropdown, **versions**, compares: it lays a reflected version faintly under the live map
(`Overlay` / `diff_from`), rings added nodes green and removed ones red, and counts the changes.
**Moves**: the hub logs each change of place, from the map or the table, to
`orders.moves.json` beside the rows (`{"moves": [{id, from, to, time}]}`, the last 200), and
sends it in the `def`; `moves: show / hide` draws them as amber arrows over the map, since the
compared version, else since the last reflect. A record; it was `orders.activity.json`
until 2026-12-30, the name of tezcatl's rules file, and one of that name is taken over. The window alone (no hub) saves no moves, so it logs none.
The **palette** pane is a command line over every catalog command and version (`:` from the map; a list only while typing; Up / Down,
Enter or a click; Esc goes back), running them through the same `dispatch` as the dropdowns.
The **dictionary** pane works on the table's cell (`ui.md`, `bus.md`): `Shift+→` in VisiData sends
`cell.open`, the hub (`FlagHub.Dictionary`) answers with the column's candidates, and a pick is
written to the cell. It needs the hub.
A **click** on a node moves the table's cursor to its row (`bus.md`); the focus stays on the map, for its
verbs.
**`fit`** (a local verb) chooses the smallest cell in which the nodes and their text do not overlap,
shows every node, and has the hub keep the size (`run {verb: "cell"}`). An id too long for the
circle is drawn under it: every node stays one size. The cell is only how large the map is drawn,
so a compared version is drawn in the live cell. A reflected SVG is as large as its map.
**Concentric placement** is by structure (`window/src/rings.rs`, `ptopmap.md#d-lattices`): containment
goes inward, relations outward, and a search along the rings lowers crossings, arcs through nodes and
nodes in foreign regions. It is a pure function of the graph, run by `place`.
**Layers** (`Layer` in `main.rs`, `ui.md#layers`): what is laid with the map (guide, version, moves) is
drawn apart from it and never acted on.
**Arcs** are straight, unless that would lead them through another node or along another arc
between the same two: then they are bent as little as will do (`window/src/route.rs`). An arc to its own node is a loop;
its text, a second head and a thick line are drawn. A region has its container's label for a title and
holds the text of its nodes. A long id or label is broken into lines.
Still to come: a sequence of commands in the catalog; honeycomb; adding words from the dictionary
pane. Rows are deleted in the table, not on the map (Crux). The hub carries an arc's `dash` / `head` onto
the two arcs it is reified into (what leaves a merge node is shared, so it takes the defaults); `reflect` is window-local (the hub does not own the versions store yet).
