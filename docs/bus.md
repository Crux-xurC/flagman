# The bus — the hub and its messages

flagman's Elixir hub is tezcatlipoca's bus, used as the model behind the panes.

## The loop (model – view – update)

- The hub holds the one model: the map (L0 and its derived L1 / L2) and the panes.
- The hub sends each pane a **definition**; Rust renders it.
- A pane turns a user action into an **event** (a verb) and sends it to the hub.
- The hub updates the model — often by calling the Haskell engine (a tool) — re-derives, and
  pushes new definitions to the panes it changed.

So every pane is a pure view, the hub is the single writer, and a change in one pane reaches
the others for free: live reflection, and several panes or windows on one model. (As
`grid.ex` is the one writer of a canvas's objects in tezcatlipoca.)

## Two kinds of client

- **tools** — called *by* the hub (`tools.ex`): modes `resident` / `oneshot` / `server`, a
  `path` parameter expanded whole. The Haskell engine is a resident tool.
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

## Interop with tezcatlipoca

By a path and a command (`structure.md#d-interop-path-command`): a tezcatlipoca tool is handed
the map's path and asked to read it or lightly edit it; flagman does not write tezcatlipoca's
files directly.
