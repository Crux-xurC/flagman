# The window — layout and panes

One Rust window (option A): the panes are widgets in it, laid out by a three-level split,
each pane defined by the Elixir hub and rendered by Rust (`bus.md`).

## Layout

In tezcatlipoca's split coordinates (primary.secondary.tertiary):

| pane | coord | where |
|---|---|---|
| **map** (SVG) | 1.1.1 | left, top |
| **table** | 1.2.1 | left, bottom-left |
| **dictionary** | 1.2.2 | left, bottom-right |
| **button** | 2.1.1 | right, top (map-command buttons) |
| **palette** | 2.2.1 | right, bottom (the dialogue swaps in here) |

```
primary (axis h): [ 1 = left | 2 = right ]
  1 left  (v):  1.1 map
                1.2 (h): 1.2.1 table | 1.2.2 dictionary
  2 right (v):  2.1 button (map-command buttons)
                2.2 palette  (dialogue swaps in)
```

The same as a skin (ratios provisional):

```json
{
  "name": "flagman",
  "axis": "h",
  "ratio": [3, 2],
  "columns": [
    [
      { "id": "map", "ratio": 3 },
      { "ratio": 2, "parts": [
        { "id": "table",      "ratio": 2 },
        { "id": "dictionary", "ratio": 1 }
      ] }
    ],
    [
      { "id": "button", "ratio": 1 },
      { "id": "palette", "ratio": 4 }
    ]
  ]
}
```

## The panes (five slots, six surfaces)

Panes come in two kinds. **Declarative** panes (map, dictionary, button, palette) are flagman
widgets the hub defines and Rust renders. **Terminal** panes (table, dialogue) are a VTE running
an existing program, defined by a path and a command and kept in step by a topic, not by a JSON
definition. The dialogue shares the palette's slot (six surfaces in five slots).

| pane | kind | what it is | the hub ↔ it |
|---|---|---|---|
| **map** | declarative | the placed map (L2) as SVG + grid, with draggable node ids | def → pane; events `node.move {id, at}`, `select {id}` (zoom / pan local) |
| **table** | terminal | **VisiData over the map's rows, under tmux** | a path + a topic; events are VisiData's bus lines (`cell.edit`, `row.add` / `row.del`) |
| **dictionary** | declarative | candidates for the table's current cell | def → pane; events `pick`, `leave` |
| **button** | declarative | **map-command buttons** — a simplified, composed form of the palette: run the pipeline (`direct` / `place` / `fit`, in bulk or in sequence) and change the guide (the lattice). Per-element edits are not here — they are resolved in the table (a cell) and the map (select → verb) | def → pane; event `run {verb, args}` |
| **palette** | declarative | a command line over the full list; a button is a composed, pinned command from it | def → pane; events `run {verb, args}`, `pick` |
| **dialogue** | terminal | a VTE running the Haskell engine's interactive mode; it **swaps into the palette's slot** when launched | a path + a command |

The **dictionary is a fixed pane** (chosen over a floating window for simpler state); a
floating candidate over the map can be added later as an overlay.

Why VisiData for the table, not a flagman widget: the sheet, its editing, its reload-on-topic
and its cell-edit-to-the-bus already exist in tezcatlipoca (`tzp_sheets.py`: a `Said` cell is
*said* to the hub, the sheet reloads on the map's topic — the `grid:FILE` pattern). tmux keeps
the session so the hub can drive it (send-keys) and it survives a redraw. Unlike a `Said`
cell, an edit here is no event: VisiData saves the file, and the hub reads it (`bus.md#two-writers`).

## The dictionary, bound to the table's cell

The dictionary is tezcatl's suggestion shell applied to the table (`tezcatl …#d-suggestions`,
`#d-dictionary`): pure candidates, chosen by a person, never run; it does not resolve the Shift
keys itself — the hub, which knows the layout, does.

- **The source switches by the cell's column**: a `color` cell offers a colour palette;
  an arrow's `from` and `to` offer the nodes, and for one of kind `contain` only those that may contain (not the
  node itself nor what it holds);
  `kind` offers `contain` and `iso` on an arrow, `whole` on a node, and what the column already has;
  `icon` offers the pictures that were imported, each beside its name (`ptopmap.md#uid`): 16 at hand, where a pick comes first and pushes the last out; typing searches all, 40 at once;
  any other column offers the dictionary's words, then those the column already has. `id`, `at`
  and `derived` offer nothing. One source is shown at a time, named.
- **The words** are in `$XDG_DATA_HOME/flagman/dict.json` (else `$FLAGMAN_DICT`), in the shape of
  tezcatl's: `{"lists": {"<name>": [{"word": "…", "note": "…"}]}}`; edited by hand for now.
- **The flow**:
  - `Shift+→` — a VisiData key binding carries the current cell (row, column) to the hub
    (`cell.open`), which moves the focus to the dictionary; the hub remembers the origin cell and
    seeds the filter with its value;
  - arrows, or a digit while nothing is typed, choose a candidate (only shown, not run); typing
    narrows them (so `hjkl` are letters here). The seed narrows nothing until it is edited;
  - `Enter` — the hub inserts the chosen value into the origin cell (the hub writes, the topic
    reloads VisiData);
  - `Shift+←` or `Esc` — leave the dictionary with nothing chosen; focus returns to the table.

## The map pane's definition

What the hub sends the map pane (the view of L2; the ring + id + colour glyph is `ptopmap`'s):

```json
{ "pane": "map", "rev": 7,
  "def": {
    "lattice": "grid",                  // grid | honeycomb | concentric (ptopmap#d-lattices)
    "cell": [16, 16],                   // the cell, as tzp grid make
    "grid": "<path to the tiled grid svg, overlaid>",
    "nodes": [
      { "id": "acc", "at": [8, 5], "color": "blue", "label": "Account", "drag": true }
    ],
    "arcs": [
      { "from": "acc", "to": "place", "d": "M…", "dash": false, "head": true, "ticks": [[x, y]] }
    ]
  },
  "can": ["node.move", "node.add", "arc.add", "select"]
}
```

- `at` is in cells, `[across, down]`, whichever guide is shown (fractions allowed).
- a node draws as its identity arrow (`ptopmap.md#d-identity`): a ring in `color` that ends in a head where
  it began, the `id` in it, or under it when too long. An arrow to its own node is a loop over the ring.
  In `text` the ring is a frame round the name, and in `uid` twice as large, with the UID in it (`outline.rs`).
- an arc's `d` is computed fresh from its answers (`ptopmap#d-pipeline`), never stored in L0;
  `dash` / `head` / `ticks` are the look `direct` chose.
- the **grid** background is tezcatlipoca's tiled cell, overlaid (`tezcatlipoca …#d-grid-cell`).

## Map and table, linked by the bus

A click on a node in the map is a `select {id}` event; the hub routes the id to VisiData, which
moves its cursor to that node's row (over the hub's socket, `bus.md`). So picking in the picture and
editing in the table meet: click a node and its row is there to recolour — edit the `color` cell,
or `Shift+→` to the colour candidates. The dictionary's `Shift+→` (table → dictionary → back to
the cell) and this (map → table) are the two directions of the one link.

## Map interaction — select, then a verb  {#map-interaction}

The map is edited by **selecting a node, then pressing a one-letter verb that acts on the
selection** — not by a persistent, window-wide mode (`i` is the one that lasts, and the map says so). A click selects a node (and sends
`select {id}`, so the table follows). With a node selected, the map pane reads:

- `i` — **add**, with no node needed: each click on the map makes a node there (`node.add {at}`), until
  `Esc`, `Enter` or another verb; a click on a node selects that one. The hub names it `n1`, `n2` …, past the
  last number ever given on this map (`last`, in its config), and answers with `select`, so that it is the
  selected one here and in the table, where its row has an id and nothing else. In the views `map`, `name`, `text`, `uid`, `icon` and `color`
  (`ptopmap.md#d-views`), and only with the hub;
- `m` — **move**: the node follows the pointer; a click or `Enter` commits `node.move {id, at}`,
  `Esc` cancels (live locally while dragging; the hub is written on commit);
- `c` — **closest**: snap the node to the nearest lattice point — one `node.move {id, at}`;
- `a` — **arrow**: the next click draws one from the selected node to the node nearest the click
  (`arc.add {from, to}`); a dashed arrow shows which that is, `Esc` cancels. To itself only with the click
  on it. The hub names it `f1`, `f2` … and the table goes to its row; the node stays selected, for another
  `a`. Another arrow between the same two is drawn beside the first. In the views `map`, `name`, `text`, `uid`, `icon` and `color`, and with the hub;
- `x` or `Delete` — **delete** the selected node with its arrows, or the selected arrow. The first shows in red what goes,
  the second does it (`row.delete {ids}`); any other key or a click leaves it. What a container held stays.
  In the views `map`, `name`, `text`, `uid`, `icon` and `color`, also with `contain`, and with the hub. In `contain` a container is a region and cannot be selected: it goes in the table, or in `map`.

In the **table** `d`, `x` and `Del` delete the row by the same event, at the first press and at once on the map; `gd`, `gx`
and `gDel` the selected rows. (VisiData's own would leave the file as it was, or clear one cell.) While a cell is being typed the table does not reload, and
the value goes to the row of the same `id` as the file then is, so a change on the map meanwhile is kept too. The command
`delete: undo` brings the last deletion back, and then the one before, until the map is sorted or the hub ends.

A click on an arrow's line selects the arrow (in `direct`, its node), here and in the table.

The verbs are read **only while the map holds the selection / focus**, so they never collide with
the terminal panes' own typing (VisiData, the dialogue). That is why it is select-then-verb and
not a global mode.

Pan and zoom are **view transforms, not tied to a selection**: the wheel zooms, a drag on empty
space (or the middle button) pans; both are local to the pane and send nothing to the hub.

Immediacy: the pane keeps the transient state (the selection, the node being dragged, pan / zoom)
and draws it at once; only the **result** of a verb (`node.move`, `select`) is an event to the hub,
which holds the model. So the picture is fast locally and the model stays consistent — a move updates
the table's `at`, and a colour edit in the table reflects back into the picture: the two ways of
the one link.

## Commands — buttons, the palette, the pipeline  {#commands}

A command is a **verb** on a **target**, with **args**. The target is almost always the whole
**map**: these are the *bulk* operations, not the per-element ones. Per-element editing — a node's
colour, a rename, delete, relate, move — is resolved where it is seen: in the **table** (edit a
cell) and in the **map** (select → verb). So the button and palette carry only map-level work:

- choose the **view** — `map`, `name` (a column in the table), `text` (the names in frames), `uid` (the id and three letters in larger circles), `icon` (with a picture), `color` or `direct` (arrows as nodes, merges), which stand on it, or `color + direct` (`ptopmap.md#d-views`);
- **sort** — close up the numbers and the order (`ptopmap.md#d-sort`);
- run the **pipeline** — `place` (lay out on the guide), `fit` — one
  step, or a sequence;
- change the **guide** — the lattice (grid / honeycomb / concentric), a guide part
  (`ptopmap.md#d-lattices`);
- **reflect** — snapshot the current realization as a version.

<a id="layers"></a>**Layers.** The picture is laid in layers, bottom first: the guide, the containers'
regions, the compared version, the arcs and nodes, the logged moves. Only the map itself (regions,
arcs, nodes) is acted on. The guide, a former version and the moves are laid with it to look at: no
click or key reaches them, and no node's place depends on them. A reflected SVG keeps the guide and the map.

**Reflect and versions.** `reflect` writes a `<project>+<name>.<seq>.{json,svg}` pair to
`$XDG_DATA_HOME/flagman/versions/` and pushes out the oldest beyond a fixed count (FIFO, as in
tezcatl). The JSON is the diagram with its current geometry; the SVG is cairo's render. The
**invariant a reflection keeps is the diagram — the node ids and the arcs (the connectivity)**;
the geometry (coordinates, arc routes, a frame) is one *realization* and may differ between
versions. So the check is topological (same ids + arcs), not pixel-identical; adding a column with
no visual binding is the special case that also leaves the picture unchanged. Versions are
compared by overlay — the button pane's `versions` dropdown lays one faintly under the live map,
with added nodes ringed green, removed ones red, and the changes counted — and by the log of what moved (`orders.moves.json`), drawn as arrows
over the map since that version (`moves: show / hide`). Neither goes into a reflected SVG. Reflect is done in the window (the SVG is cairo's, as with `place` / `fit`); the data
pipeline stays in the hub.

**Names in the SVG**  {#names}. *Decided with Crux (2026-12-30).* What `reflect` and `import` write can be changed by another program, by the ids of the map; tezcatl's
`activity_map` does, by the rules of an `activity.json`. So SCADA and sequence diagrams are shown there, and flagman gives the picture.

| id | what |
|---|---|
| `n1`, `f1` | a node (or a container, with its edge), an arrow: a group. Its `fill` and `stroke` are the group's: a node's circle and ring, an arrow's head and line |
| `n1.id`, `n1.label` (then `n1.label.2` …), `f1.label` | its words, each line a `<text>`, set about its middle |
| `f1.line` | the arrow's line, a path with its points as they are on the page, to travel along |
| `n1.head` | the head of a node's own arrow, in the ring's colour |

The command `activity` lists these ids with the names, as a draft for the rules (`bus.md#d-activity-draft`).
The words are text, so the program that opens the file chooses the font where it has not the one named. An arrow of an old map without an id has no names. The places are found by marks that are
drawn while cairo writes, and are gone from the file (`window/src/marks.rs`).

> Tip (for the mathematically inclined): the diagram is the invariant and each reflected SVG is a
> non-canonical realization of it — many realizations over one diagram, identified by the shared
> node ids.

A **button** is a composed, pinned command (its verb and args fixed); pressing it resolves the
target and sends `run {verb, args}` over the bus. The **palette** is the full list; a button is a
simplified form of it.

The button pane is built of **dropdowns** (a `MenuButton` holding a list), one for each `group` of the **command
catalog** (`commands.json`: `group`, `verb`, `label`, optional `args`, and `local` for a verb the window
runs itself, like `reflect`): `view`, which says the one shown, `flow`, `layout`, `rows`, `tree` and `versions`, where the versions follow the commands.
A new command or group is a line there. The catalog provider and the dropdown widget are kept apart, so each
is reused — the palette has the same catalog (and the versions), and a dropdown can hold any list.

**The palette is a line to type in** (Crux, 2026-12-30). What fits is listed under it only while something is typed, or after `↓`, which lists all; what is
typed whole (`view color`, or `color`) comes first; `↑` `↓` choose, `Enter` or a click runs the chosen row, and the line is empty for the next. `:` on the map goes to it, `Esc` back.
The rest of the pane stays free: the slot is kept for the `dialogue`, for programs that talk.

**The pipeline runs through Elixir.** A `run` reaches the hub, which changes the model (`save` and the tree by the program
`recipe`; places are computed in the window and sent with it), writes the store and broadcasts the new `def`. The window and table only send commands and
render the result. `view: direct` does not change the map: the hub sends the same rows with two columns more, and the
window draws the rest from them (`ptopmap.md#d-views`).

## The clip: from a row to the command line  {#clip}

*Decided with Crux (2026-12-30).* The hub holds one text for the command line, apart from the desktop's clipboard, which it never touches:

```json
{ "pane": "palette", "clip": "go icon", "focus": false }     // hub → pane
```

The empty line says it (`Tab: go icon`), and `Tab` types it. Nothing runs before `Enter`, so what it does is seen first. With no clip `Tab` goes on to the next pane; `Shift+Tab` does always.

In the tree (`bus.md#d-recipe`) each row has such a text, `go_`, and one that was reflected `open_`, too. Selecting a point puts it on the clip; `Shift+→` in the
table does, and goes to the line too (from `open_` or `path` it is that one). So: a point → its row → `Shift+→` → `Tab` → `Enter`, or straight from the picture `:` → `Tab` → `Enter`; and one is there on the map.

A command that takes a word (`go icon`, `branch NAME`; `"typed": true` in `commands.json`) is only typed: it is in no dropdown.

**A question** is answered on the same line (`back`, `ptopmap.md#d-back`). While it is open its text stands under the line, and the list has the answers, by number; `Enter` with nothing typed is the first, `Esc` leaves:

```json
{ "pane": "palette", "ask": { "id": "n1", "text": "n1 n2: off by 1 across, 2 down, together (3 left)",
                              "choices": { "0": "leave the map's place", "1": "take the flow's" } }, "focus": true }   // hub → pane; "ask": null closes it
{ "pane": "palette", "on": "answer", "id": "n1", "number": "1" }                                                       // pane → hub; null: left
```

## The pane contract

```json
// hub → pane (a definition; rev lets the pane drop a stale draw)
{ "pane": "map", "rev": 7, "def": { ... pane-specific ... }, "can": ["node.move", "node.add", "arc.add", "select"] }

// pane → hub (an event)
{ "pane": "map", "on": "node.move", "id": "ord", "at": [8, 5] }
```

Rust is then a generic renderer — receive the envelope, draw `def`, pick up only the actions
in `can`, send the event — with one drawing routine per pane kind. Because each pane is
defined on its own, a pane can later be moved to its own window or embedded in a tezcatlipoca
panel without changing the contract. **Terminal panes (table, dialogue) are the exception**:
the hub gives them a path and a command and keeps them in step by a topic, not a `def`.

## How it is rendered (option A)

One GTK4 window; the panes are widgets. The split layout is borrowed from tezcatlipoca; the
rendering is flagman's:

- **map** — flagman's own interactive Rust drawing (tezcatlipoca's picture panel is still and
  non-interactive, `tezcatlipoca …#d-still-svg`, so it cannot drag a node);
- **button**, **palette**, **dictionary** — flagman widgets;
- **table** — a VTE running VisiData under tmux;
- **dialogue** — a VTE running the engine, shown in the palette's slot when launched.

## The image it is after — `image/image.jpg`

The inspiration (a sci-fi "SUBSPACE COM NET", BASILL 2011). What reads across to flagman:

- nodes on a grid, with labels beside them (there, in green);
- arrows (directed), **ticks** along a line (one per cell crossed), **dashed** arcs, and
  colour by kind;
- a panel of numbers along the bottom — the table / dictionary — inside a rounded frame;
- shaded cell regions — a candidate for how containment or a selection shows.

One difference: there the node size varies. flagman keeps nodes one size and lets size carry
no meaning (`structure.md#d-uniform-node`).
