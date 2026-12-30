# The bus — the hub and its messages

flagman's Elixir hub is tezcatlipoca's bus, used as the model behind the panes.

## The loop (model – view – update)

- The hub holds the one model: the map (L0 and its derived L1 / L2) and the panes.
- The hub sends each pane a **definition**; Rust renders it.
- A pane turns a user action into an **event** (a verb) and sends it to the hub.
- The hub updates the model — at times by calling a Haskell program (a tool) — re-derives, and
  pushes new definitions to the panes it changed.

So a pane shows what the hub says, the hub settles what the map is, and a change in one pane reaches
the others for free: live reflection, and several panes or windows on one model. (As
`grid.ex` is the one writer of a canvas's objects in tezcatlipoca.)

**Two write the rows' files**: the hub, and the table, which is VisiData and saves its file at each edit. {#two-writers} The
hub knows its own writes by their text, looks for others every 400 ms, and **before each event** from a pane that may change the map:
an event writes every file anew, and what the table saved just before would be written over. Both put a file in place
whole, so neither reads half of one.

## Two kinds of client

- **tools** — called *by* the hub (`tools.ex`): modes `resident` / `oneshot` / `server`, a
  `path` parameter expanded whole. `recipe` is a resident one, `undirect` a oneshot.
- **views** — the Rust panes: they subscribe to their definitions and emit events (the bus's
  `provide` and topics, as in tezcatlipoca).

## Topics (provisional)

- `flagman/<map>/def/<pane>` — the hub pushes a pane's definition.
- `flagman/<map>/event` — a pane sends an event to the hub.

## The messages

The envelope and event are defined with the panes in `ui.md#the-pane-contract`:

```json
{ "pane": "map", "rev": 7, "def": { ... }, "can": ["node.move", "node.add", "arc.add", "select"] }   // hub → pane
{ "pane": "map", "on": "node.move", "id": "ord", "at": [8, 5] }                 // pane → hub
```

The dictionary's round — the hub says which pane has the focus:

```json
{ "pane": "table", "on": "cell.open", "id": "acc", "column": "color" }                    // VisiData → hub
{ "pane": "dictionary", "focus": "dictionary", "can": ["pick", "leave"],                  // hub → pane
  "def": { "id": "acc", "column": "color", "value": "blue", "source": "colours",
           "candidates": [{ "word": "green", "note": "" }] } }
{ "pane": "dictionary", "on": "pick", "value": "green" }                                  // pane → hub; or "leave"
{ "pane": "dictionary", "focus": "table", "def": null, "can": ["pick", "leave"] }         // hub → pane: closed
```

## Map and table, linked

A map `select {id}` is passed on by the hub to the table (`{"pane": "table", "on": "select",
"id": "acc"}`), and VisiData moves its cursor to that node's row. VisiData is connected to the hub
as a pane for this (`window/visidata/flagman_vd.py`); keys sent through tmux would end up in a cell
being edited. The dictionary's `Shift+→` goes the other way, from the table's cell to the
candidates and back (`ui.md`). Both go through the hub, so the picture and the table stay on one selection.

## The recipe: what was made of a map, saved  {#d-recipe}

*Decided with Crux (2026-12-30), in place of a history of each step.* A map's own files (`orders.*.jsonl`) hold what it has **now**: provisional, and there when the window opens again. What is
saved is a recipe, in one file for all maps, `recipes.jsonl` at the top of the data folder; a row has the map's id (`map_id`, four letters and digits, in `orders.map.json`, in each reflected JSON, and on the SVG as
`data-flagman-map`). A map whose id has no row there was never saved: nothing in its tree is done.

```
map, table, dictionary, command line ──→ hub ──→ what the map has now (its files)
                                          │  save, branch NAME ──→ recipes.jsonl
                                          └── recipe (haskell_svgs) ──→ the tree, anew each time: only looked at
```

| `run` | |
|---|---|
| `save` | over what was saved here, the trunk or a branch; on the trunk each column goes to its use, so every branch over it has the change |
| `branch` {`text`} | saved as a new branch of here, and the map is in it |
| `drop` | back to what was saved here |
| `done` | what is empty in this view may stay so |
| `go` {`text`} | to a branch, or a view of the trunk. From one to the other it is refused while something is not saved |
| `take` {`text`} | what the last reflected file of that point has, as what the map has now; saved only by `save` |
| `tree` | the tree in the map's place, or the map again |

- The hub alone writes the recipe, from what is decided in use; the tree's table is not read, and what is typed there is put back.
- A use is begun when it is opened or something is decided in it, and done when every point is settled: its column (`counts` in `uses.json`) is there, or it was left empty on purpose (the empty one picked in the dictionary, or `done`).
- `"needs"` in `uses.json` are the programs a use runs: is one not there, the tree says so, and `go` refuses.
- `reflected` {`path`}, from the window: the hub puts the map's state in that JSON, and the path and the command `take ID` in the recipe. Is the file changed or gone since, the tree says so (`file_`).
- The look of the tree is `window/tree.look.json`; rules in `tree.look.json` in the data folder go before these. The icons are the imported ones, by name.
- Without the program `recipe` the map is edited as ever, and these say why they cannot.

## Interop with tezcatlipoca

By a path and a command (`structure.md#d-interop-path-command`): a tezcatlipoca tool is handed
the map's path and asked to read it or lightly edit it; flagman does not write tezcatlipoca's
files directly.

## The draft of effects  {#d-activity-draft}

*Decided with Crux (2026-12-30).* SCADA and sequence diagrams move in tezcatl, not here (`ui.md#names`). What moves there is named by the ids of the map, so flagman gives a list to write
the rules from. `run activity` asks `activity`, a program of haskell_svgs ([docs/activity.md](https://github.com/Crux-xurC/haskell_svgs/blob/main/docs/activity.md)), and the hub writes `orders.effects.jsonl`
beside the rows:

```json
{"id":"f1","name":"sent","from":"n1","to":"n2","when":"","effects":[]}
```

- The arrows have lines too, as in `direct`: effects are for them as well. What contains is an arrow too, but not in a view with `contain`; what is hidden has no line.
- It is no view: nothing is drawn of it, the table does not open it, and it is not in the recipe. It is a person's file; the hub reads it only to keep what is in it.
- `sort` gives rows other ids. The draft goes along; an `activity.json` and an SVG made before do not.
