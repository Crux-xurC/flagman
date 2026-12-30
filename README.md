# flagman

flagman turns a **mermaid diagram (or JSON) into a readable point-to-point map** — an SVG you
can zoom, rearrange and edit — kept beside the **source JSON it is generated from**. Every
row is an arrow, and a node is the arrow from itself to itself; nodes are drawn at one size, and in the
view `direct` the relations between them and their junctions are drawn as points, too.

Early and under construction, but the pipeline (import → place → fit → draw), an interactive
GTK window, an Elixir hub and a VisiData table already work end to end. See **Status**.

The name is from the *flag manifold*; `flag` keeps a fresh initial.

## Run

Needs [Nix](https://nixos.org) with flakes.

- **Install**: `nix profile add .` — then `flagman`, or flagman in the application menu. (To
  try it first: `nix run .`; to take a newer checkout: `nix profile upgrade flagman`.)
- **From the checkout**: `./run/flagman`, or `nix develop .#window -c cargo run` in `window/`
- **Import a mermaid flowchart**, or a Markdown file with some: `flagman import FILE...` draws each as an SVG and prints where it is:
  `~/.local/share/flagman/imports/<name>/`, beside a copy of the file and the list of its objects. The
  file itself is not changed. A line that is not understood is named, and nothing is drawn.
  `flagman open <name>` opens it as a map.
- **Import icons**: `flagman import FILE.svg...`, or a folder of them, keeps copies in `~/.local/share/flagman/icons/`. In
  `view: icon`, `Shift+→` on a cell of the column `icon` offers them. None come with flagman.
- **Another map**: set `FLAGMAN_NODES` (and `FLAGMAN_MAP`) to its files. Each map has a window, a hub and
  a table of its own.
- **The hub's tests**: `nix develop .#hub -c bash -c 'cd hub && mix test --no-start'`

The map is kept in `~/.local/share/flagman/`, whichever way flagman is started.

## What it does today

- **import** — a mermaid flowchart → a list of its objects and arrows, by `abstract-nonsense` of [haskell_svgs](https://github.com/Crux-xurC/haskell_svgs); `flagman open` makes a map of it.
- **direct** — a view: every relation is drawn as a point, `A → f → B`, and where several arrive at one node, a
  point where they meet. No row is made: the window draws them, and two columns keep how far each was moved by hand.
- **flow** — a view: each node as far down as the arrows lead to it. The map's places stay; `back` asks which are to be taken over.
- **place** — lay the nodes on a lattice (a grid, or a concentric guide sized to the map);
  coordinates are computed, not stored.
- **the window** — a mouse-operable map (click to select, `m` to move, `c` to snap to the
  nearest lattice point, wheel to zoom, middle-drag to pan), a VisiData table over the same
  rows, and map-command buttons (`view: map` / `view: direct`, `grid` / `concentric`, `reflect`).
- **live, both ways** — a move on the map shows in the table; an edit in the table shows on
  the map; the table saves its file, the hub reads it before it writes, and tells every pane.
- **reflect** — snapshot the current map as a versioned `JSON + SVG` pair.
- **compare** — lay a reflected version under the live map, with what was added, removed and
  moved (the `versions` dropdown).
- **fit** — choose the cell size so no node or label covers another, and show the whole map.
- **the palette** — every command and version in one searchable list.
- **the dictionary** — `Shift+→` on a table cell offers what fits its column (colours, containers,
  words); `Enter` puts it in the cell.
- **moves** — each change of place is logged; show them as arrows since the last (or the
  compared) version.

## The idea

- **One kind of row: an arrow.** `id`, `from`, `to`; a node is the arrow from itself to itself, and
  containment is an arrow from the parent to the child, of kind `contain`. Nodes are drawn at one
  size; `direct` draws a relation `f : A → B` as a point as well, `A → (f) → B`. (`docs/ptopmap.md`)
- **Connection is the invariant.** Every node is wired to at least one other — so there is
  nothing to tell them apart by type. No transform adds a row: only a person does. The diagram (the
  node ids and the arcs) is what a reflection keeps invariant; the geometry is one realization.
- **Data is the source; the SVG is a view.** A map is JSON; coordinates, ports and the picture
  are derived from it, and derived again when it changes.
- **Lazy where it pays.** A node's attachment ring is split into N only when its N arcs are
  known; an arc's path is recomputed from its answers, never stored.

## Three languages, three jobs

- **Haskell** — pure transforms of data, as programs of their own in another repository,
  [haskell_svgs](https://github.com/Crux-xurC/haskell_svgs). Called from here are `abstract-nonsense` (a diagram's file → the list of its objects),
  `recipe` (what is saved of a map, and the tree of it), `undirect` (a store from before the views → its source), `flow` (the places its arrows give, and the way back) and `activity` (a draft of what happens in the picture).
- **Elixir** — the hub: it holds the map, settles between what the table saved and what is done on the
  map, and is the seam between the window's panes. (`hub/`)
- **Rust** — the window (GTK4): the interactive map, the table and the panes, drawn fresh and
  reflected live. It also does `place` / `fit` — the geometry, where it is drawn. (`window/`)

`place` / `fit` live in the window because placement is interactive and SVG-facing; the data
pipeline runs through the hub.

## Status

Early. The pipeline, the window, the hub and the table work end to end, both directions live.
Still to come: the honeycomb lattice. See `docs/issues.md`.

## Read in this order

1. this README — what it is and how to run it
2. `docs/how-to-use.md` — from a diagram to a map, step by step; `docs/scope.md` — what is not promised
3. `docs/ptopmap.md` — the map: its one node, the connection invariant, the JSON, the pipeline
4. `docs/structure.md` — the principles, what already exists, the three-language division, the decisions (`D-…`)
5. `docs/ui.md` — the window's panes, their layout and contract, the commands, the image it is after
6. `docs/bus.md` — the hub and the pane ↔ hub messages
7. `docs/issues.md` — the current state, what is not yet decided, and the next steps

The conversation is in Japanese; these documents are in English, following tezcatlipoca. A
Japanese companion sits beside each (`*.ja.md`, kept out of git).
