# flagman

flagman turns a **mermaid diagram (or JSON) into a readable point-to-point map** — an SVG you
can zoom, rearrange and edit — kept beside the **source JSON it is generated from**. Every
element is a node of one size: data, the relations between them, their junctions and their
containments are all nodes, wired to one another.

Early and under construction, but the pipeline (import → direct → place → fit), an interactive
GTK window, an Elixir hub and a VisiData table already work end to end. See **Status**.

The name is from the *flag manifold*; `flag` keeps a fresh initial.

## Run

Needs [Nix](https://nixos.org) with flakes.

- **Install**: `nix profile add .` — then `flagman`, or flagman in the application menu. (To
  try it first: `nix run .`; to take a newer checkout: `nix profile upgrade flagman`.)
- **From the checkout**: `./run/flagman`, or `nix develop .#window -c cargo run` in `window/`
- **To import**, `abstract-nonsense` is needed too, a program of its own that reads the files (`docs/how-to-use.md`).
- **Import a mermaid flowchart**, or a Markdown file with some: `flagman import FILE...` draws each as an SVG and prints where it is:
  `~/.local/share/flagman/imports/<name>/`, beside a copy of the file and the list of its objects. The
  file itself is not changed. A line that is not understood is named, and nothing is drawn.
  `flagman open <name>` opens it as a map.
- **Import icons**: `flagman import FILE.svg...`, or a folder of them, keeps copies in `~/.local/share/flagman/icons/`. In
  `view: icon`, `Shift+→` on a cell of the column `icon` offers them. None come with flagman.
- **Another map**: set `FLAGMAN_NODES` (and `FLAGMAN_MAP`) to its files. Each map has a window, a hub and
  a table of its own.
- **The engine's tests**: `nix develop .#default -c bash -c 'cd haskell && cabal test'`
- **The hub's tests**: `nix develop .#hub -c bash -c 'cd hub && mix test --no-start'`

The map is kept in `~/.local/share/flagman/`, whichever way flagman is started.

## What it does today

- **import** — a mermaid flowchart → a list of its objects and arrows, by `abstract-nonsense`; `flagman open` makes a map of it.
- **direct** — reify every edge into a relation node, insert a merge node where relations
  converge, keep containment as an arc (drawn by the window; the rows stay the map's).
- **place** — lay the nodes on a lattice (a grid, or a concentric guide sized to the map);
  coordinates are computed, not stored.
- **the window** — a mouse-operable map (click to select, `m` to move, `c` to snap to the
  nearest lattice point, wheel to zoom, middle-drag to pan), a VisiData table over the same
  rows, and map-command buttons (`view: map` / `view: direct`, `grid` / `concentric`, `reflect`).
- **live, both ways** — a move on the map shows in the table; an edit in the table shows on
  the map; through the hub, the single writer.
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

- **One kind of thing: a node, all the same size.** A relation `f : A → B` is not an edge but
  a node, drawn `A → (f) → B`. A junction where arcs meet is a node too, and containment of a
  child in a parent is the parent's *inclusion morphism* — a node's connection. Nothing is a
  special case; the drawing stays regular. (`docs/ptopmap.md`)
- **Connection is the invariant.** Every node is wired to at least one other — so there is
  nothing to tell them apart by type. The one non-visual thing a node carries is its
  *provenance*: was it in the source diagram, or did a transform create it. The diagram (the
  node ids and the arcs) is what a reflection keeps invariant; the geometry is one realization.
- **Data is the source; the SVG is a view.** A map is JSON; coordinates, ports and the picture
  are derived from it, and derived again when it changes.
- **Lazy where it pays.** A node's attachment ring is split into N only when its N arcs are
  known; an arc's path is recomputed from its answers, never stored.

## Three languages, three jobs

- **Haskell** — the engine that takes a former directed map back to its source (the importer is `abstract-nonsense` now). The `Tzp.Tool`
  pattern of `self_tools`, whose grid-cell maths (`cell`) and staged drawing (`fire`) it builds
  on. (`haskell/`)
- **Elixir** — the routing and communication hub: the single writer of the map, the seam
  between the window's panes, and where the pipeline is orchestrated. (`hub/`)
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
