# flagman

An interactive editor for **PtoPmap** (a *point-to-point map*): maps whose every element
is a node of one size — data types, implementation units, the relations between them,
their merges and their containments are all nodes, wired to one another. A map is generated
mechanically from mermaid or JSON, drawn as a mouse-operable SVG you can zoom and
rearrange, with a table and a dictionary of icons and candidate words beside it.

The name is from the *flag manifold*; `flag` keeps a fresh initial (only `forbidden` has
used `f` so far).

## The idea

- **One kind of thing: a node, all the same size.** A relation `f : A → B` is not an edge
  but a node, drawn `A → (f) → B`. A junction where arcs meet is a node too. Containment of
  a child in a parent is a node's *inclusion morphism*. Nothing is a special case; drawing
  stays regular. (`docs/ptopmap.md`)
- **Connection is the invariant.** Every node is wired to at least one other — so there is
  nothing to distinguish by type. The only non-visual thing a node carries is its
  *provenance*: was it in the source diagram, or did a transform create it.
- **Data is the source; the SVG is a view.** A map is JSON; coordinates, ports and the
  picture are derived from it, and derived again when it changes.
- **Lazy where it pays.** A node's attachment ring is split into N only when its N arcs are
  known; an arc's path is recomputed from its answers, never stored.

## Three languages, three jobs — and much already exists

- **Haskell** — the drawing/transform engine. Pure and lazy. This is the `Tzp.Tool` pattern
  of `~/my_app/self_tools`, which already has the grid-cell maths (`cell`) and the
  staged-drawing design (`fire`): a table settled stage by stage, arcs routed by a tool that
  stores its *answers*, not its coordinates. flagman's `direct`/`place`/`fit` are of that kind.
- **Elixir** — the routing and communication hub. This is tezcatlipoca's **bus**: its
  `tools.ex` already calls a tool by a path and a command (modes `resident`, `oneshot`,
  `server`; a `path` parameter is expanded whole). The hub connects the SVG, the table and
  the dictionary, and is the seam to tezcatlipoca.
- **Rust** — the window. Area A is the mouse-operable SVG (zoom, overlay); area B is the
  table and the dictionary; it carries the command bar and the Haskell screen, and reflects
  every change live. (`docs/ui.md`) This is the genuinely new part.

See `docs/structure.md` for what already exists and what flagman has to add.

## Relation to tezcatlipoca and self_tools

A canvas of cells, named objects and the bus live in `tezcatlipoca`; the Haskell tool
pattern and the staged-drawing `fire` live in `self_tools`; more in `tezcatl netlist`.
flagman is its own program all the same — one interactive, mouse-driven map, its model its
own — and it meets the rest through the bus, by a path and a command, rather than writing
their files directly. (`docs/structure.md#d-new-project`)

## Status

Day 0 — nothing of flagman is built yet, and its git is not set up (it will be its own repo;
today it sits outside `~/my_app`'s git). These documents are the design.

## Read in this order

1. this README — what it is
2. `docs/ptopmap.md` — the map: its one node, the connection invariant, the JSON, the pipeline
3. `docs/structure.md` — the principles, what already exists, the three-language division, the decisions (`D-…`)
4. `docs/ui.md` — the window's five panes, their layout and contract, and the image it is after
5. `docs/bus.md` — the hub and the pane ↔ hub messages
6. `docs/issues.md` — what is not yet decided, and the next steps

Conversation is in Japanese; these documents are in English, following tezcatlipoca. A
Japanese companion sits beside each (`*.ja.md`, kept out of git).
