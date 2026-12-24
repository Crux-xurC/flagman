# Open questions and next steps

Nothing is built yet; everything here is a decision still to make or a task not begun.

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
- **Node glyph.** A circle + id + colour; colour carries kind. Icons are dropped from the base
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
- **Icons (later).** Dropped from the primordial type (`ptopmap.md`). If a node glyph later
  gains an optional icon, simpleicons / lucide must be vendored (the build has no network) —
  which subset, selected how.
- **mermaid.** Parse the flowchart subset ourselves, or take a dependency?
- **Lattice maths.** `grid` reuses the `cell` tool; `honeycomb` and `concentric` need new
  cell maths beside it. Grid is first; the other two come later.
- **Reuse vs duplicate.** Fix the boundary between flagman's new code and the reuse of
  `self_tools`' `fire`/`cell` + the bus, before the first slice.
- **Node size.** The inspiration varies it; flagman keeps it uniform — confirm nothing is lost.

## The plan (order agreed with taro)

JSON throughout. Reuse tezcatl's netlist / matrix *pattern* (`tezcatl …#d-netlist`,
`#d-matrix-edit`): a graph is a table, edits are pure, another command saves (sha256 `base`
guard) and renders to SVG.

**(a) Copy into flagman, and the procedure**

1. **Import mermaid → L0 (JSON).** — **done**: `haskell/` (`flag-import`, `Flagman.Mermaid`),
   test green. Flowchart subset, `subgraph` → `within`, labels kept, edges as arcs; every node
   grey for now (colour by kind later). Written here, as no literal mermaid→JSON converter
   existed to copy (tezcatl's precedent is structural).
2. **The procedure — add the intermediate and containment objects** (`direct`): reify each edge
   into a relation node, insert merge nodes where arcs converge (all `derived`), resolve `within`.

**(b) The table → SVG command**

3. `place` (grid lattice first) + `fit` → the map's SVG `def` (`ui.md`), driven as a command on
   the table, under the `base` guard. The renderer is flagman's Haskell engine.

The guide part (lattice) is acquired or generated and composed (`ptopmap.md#d-lattices`); grid is
first. Then the hub and live reflection; then mouse editing.

State: flagman is its own git repo with the Haskell engine scaffold (`haskell/`, a `flake.nix`)
and `flag-import` (step 1). The Elixir hub, the Rust window, and `direct` / `place` / `fit` are
still to come.
