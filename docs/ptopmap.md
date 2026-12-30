# PtoPmap — the map and its JSON

A PtoPmap (a *point-to-point map*) is a set of **nodes** and the **arcs** that wire them.
It is generated from mermaid or from JSON by hand, and every later form (coordinates, the
SVG) is derived from it.

## Every row is an arrow  {#d-identity}

A map is written as a list of **arrows**, one a line, each with `id`, `from` and `to`. A **node** is its
identity: the arrow from itself to itself, `id`, `from` and `to` all three the same. There is no other
kind of row (decided with Crux).

```json
{"id":"A","from":"A","to":"A","label":"Account"}
{"id":"f1","from":"A","to":"B"}
{"id":"f2","from":"B","to":"B"}
```

`f2` leaves `B` and comes back to it, and is no identity: its `id` is its own. Read as category theory:
let `C` be the category the diagram presents (by default, the free category on it). A row is an object of the comma category
`(Id ↓ Id)`, Id being `C`'s identity functor: an arrow of `C` with its two ends. The plain map lists the identities and the
generating arrows; composites are not listed. So:

- an arrow is told from another between the same two nodes by its `id`, and keeps it when that is removed;
- what a node says (`label`, `color`, `at`) is said on its identity, what an arrow says
  (`label`, `dash`, `thick`, `both`, `head`) on the arrow;
- containment is an arrow too, and the use `kind` says so over it (`#d-containment-morphism`);
- `direct` makes an arrow the node of its own id: `f1` gets its identity, and `A → f1 → B`.

Ids are shared: no arrow has a node's. Of two rows with one id the node keeps it, else the first, and the other
gets a number; a node whose id is emptied in the table keeps its name. An arrow without one gets the next of `f1`, `f2` …, a new node of
`n1`, `n2` …; the number of a deleted one is not used again (`last`, in the map's config).
A node is drawn as what it is, an arrow that goes once round and ends where it starts (`ui.md`).

The store has this form (`orders.nodes.jsonl`, the table's rows), and so has an imported list
(`#d-import`). Between the hub and the window, and in a reflected version, the two are apart, as `nodes`
and `arcs`. A store from before this had its arcs in `orders.map.json`: the hub takes them over at its
start and keeps both former files beside, as `*.old`.

## One node, one size  {#d-uniform-node}

Every element is a node, drawn at the same size. There is no edge type and no group type:

- a **relation** `f : A → B` is an arrow's row; the view `direct` draws it as a point, `A → (f) → B` (`#d-views`);
- a **junction / merge** where several arrows meet is a point of `direct`, and no row;
- **containment** of a child in a parent is an arrow from the parent to the child
  — itself a connection (see the invariant).

Why: the
picture is regular — one glyph, laid again and again. (The glyph is deliberately plain: a
ring, the id, and a colour; `ui.md`.)

## Connection is the invariant  {#d-connection-invariant}

Every node is wired to at least one other node. An isolated node is not a valid map.

Because of this there is nothing left to tell nodes apart by: a "pure data" node that
floated free would have needed a type, but it cannot exist. A container is not an exception —
its containment of a child **is** a connection (`#d-containment-morphism`).

## Containment is a morphism  {#d-containment-morphism}

It is a row like any arrow's, **parent → child**; that it stands for containment is said over the map, by `contain` in the column `kind` (`#d-kind`). (An inclusion map, as
usually written, goes the other way, from the child into the parent; this is the way a tree is read.) A node has one container and is in none that it holds; another arrow that says so holds nothing, and why is told. It counts as a connection, so a node that only contains others still satisfies
the invariant, and multi-scale falls out of it: a parent drawn at a higher altitude is one
node of the usual size; open it and its children are the map one level down.

In the source mermaid, containment may be written as a `subgraph`, or with set notation
(`⊂`, `∈`) on a link; either makes such an arrow (`#d-import`). A `within` column, as maps had it before, becomes the arrow and its kind when it
is read. (What the hub hands the window's drawing and `undirect` still says `within`, on the child.)

## Provenance, not type  {#d-provenance}

The one non-visual thing a node carries is where it came from:

- **source** — it was in the mermaid/JSON the map was made from, or a person added it (the default);
- **derived** — a transform created it. Marked `"derived": true`.

No transform makes rows any more (`#d-complexify`), so only stores from before the views have the mark; by it their made nodes are
taken out again (`#d-views`). The map is not written back to mermaid (`scope.md`).

## L0 — the map as written

No coordinates; logic only. A node may carry an optional seed position `at` that an importer
fills — it is a hint for the first draw, not
the final cell.

```json
{
  "map": "orders",
  "nodes": [
    { "id": "acc",   "label": "Account", "color": "blue"  },
    { "id": "place",                     "color": "green" },
    { "id": "ord",   "label": "Order",   "color": "blue" },
    { "id": "svc",   "label": "OrderService", "color": "grey", "at": [3, 4] }
  ],
  "arcs": [ {"id":"f1","from":"acc","to":"place"}, {"id":"f2","from":"place","to":"ord"},
            {"id":"f3","from":"svc","to":"ord"} ]
}
```

- `id` — unique; `^[A-Za-z][A-Za-z0-9_-]*$` (as tezcatlipoca's object ids). The glyph shows it.
- `label` — the full name (optional; for the table and a tooltip).
- `color` — the node's colour, which carries its kind (the per-file / per-type colouring; cf.
  the image in `ui.md`).
- `derived` — only in stores from before the views (`#d-provenance`).
- `at` — optional seed `[x, y]`.
- `arcs` — directed, with their ids and no looks. `[from, to]` will do in a map written by hand.

An **icon** per node (a simpleicons / lucide glyph) was considered for the base and dropped as
too heavy for a primordial type; it returns as a use of its own (`#uid`).

## Import: the object list  {#d-import}

A diagram file is first turned into a **list**, by `abstract-nonsense` of haskell_svgs, a repository of its own that any program may call (Crux, 2026-12-30:
it takes a file and prints the path of the JSON it made): the map's name and the source's path, and then a row for
each object and arrow, as `#d-identity` has them. Whatever the source format, the list is what flagman opens.

```json
{"map":"orders","source":"/…/orders.mmd","format":"mermaid"}
{"id":"svc","from":"svc","to":"svc","label":"Service","box":true,"line":4}
{"id":"ord","from":"ord","to":"ord","label":"Order","note":"what it is","shape":"round","line":5}
{"id":"f1","from":"place","to":"ord","label":"makes","dash":true,"line":7}
{"id":"f2","from":"svc","to":"ord","kind":"contain","line":5}
```

`box` marks a `subgraph`. An arrow also has `thick`, `both` (a head at each end) or `"head": false` when it is drawn so.
For mermaid it is made in three stages:

1. **Objects** are taken out with their labels; ids, links and the boxes' nesting remain.
2. **Arrows** are found in what remains by several **methods**, whose results are composed: the
   links as drawn; containment, completed from what stands in which `subgraph`; and membership
   stated on a link (`a -->|∈| S`, also `⊂ ⊆ ∋ ⊃ ⊇`). An object has one container: the same one
   from two methods is one arrow, a second one is dropped with a note, which says whether it follows from the first or
   the object is to be two (`#d-kind`).
3. Both are **sorted** as in the source, and keep its line number; containment is numbered after the others.

A line that is not understood is an error with its number, and there is no result: nothing is lost in
silence. An id that is only named in an arrow is noted, as a mistyped one would be. Colours and
styles (`classDef`, `style`) are passed over.

**To an SVG.** `flagman import FILE...` (decided with Crux: a command, not a window) copies the file,
has the list made, lays it out and draws it, all kept in
`$XDG_DATA_HOME/flagman/imports/<name>/` (`<name>.mmd`, `.list.jsonl`, `.svg`, and `source`, the path it
came from; another file of the same name gets `<name>-2`). It needs no display and no hub. A file with a
mistake in it leaves its last good import as it was. The nodes are seated box by box down the page and,
in each, along the flow of the arcs (`place::by_boxes`, also `place` on the grid); the cell grows until
nodes and arc texts have room. The drawing is that of the diagram as written: `direct` is not run.

**To a map.** `flagman open NAME` makes the hub's files of the list, once: the plain map, the uses over it (`#d-import-uses`), and `map`, each node with the `at` that the SVG has. From then on it is a person's map, and importing the file again does not touch it.

Checked against mermaid's own parser, on real files and generated ones, it differs in two places. In
`a---order`, with no space, mermaid takes the `o` (or an `x`) for the arrow's head and names the node
`rder`; here it is `order`. And a node that only a `style` line names is not made.

## The pipeline  {#d-pipeline}

Each step is a transform from one form to the next; the picture is the last.

1. **import** — mermaid (a flowchart; a `subgraph` contains) or JSON → the object list
   (`#d-import`) → **L0**.
2. **`place`** — put each node on the map's **lattice** (`#d-lattices`); split each node's ring
   into N for its N arcs (computed here, lazily, never stored) → **L1**. The ring split is a Rust
   primitive — a counter and a point-on-circle calculation (`structure.md#d-circle-primitive`).
   By default a node's `within` arcs (its children) seat **inside** the circle and every other arc
   **outside**, so containment radiates inward and relation outward. The nodes are seated first; the points of
   `direct` come after, from where those landed.
3. **`fit`** — choose the cell size so the labels fit (an id too long for the circle goes under
   it), and turn each arc into an arrow along
   the grid → **L2**, a placed map ready to draw.

`direct` was a step of this once, and wrote nodes into the map. It is a view now (`#d-views`): it changes no row, and import does not run it.

Interop with tezcatlipoca's `FILE.objects.jsonl` is a goal for L2, but by a **path and a
command** (the bus's tool protocol), not by flagman writing tezcatlipoca's files; whether L2
*is* that format is open (`issues.md`).

## Complexification: columns, never rows  {#d-complexify}

*Decided with Crux. The plain map and `map` are built; what is not yet so is listed at the end.*

1. **The plain map is three columns**: `id`, `from`, `to`. It says what is joined to what, and nothing else.
   Containment is an arrow's row like any other; that it is one is said in an added column.
2. **Only a person adds or removes rows** (`i`, `a`, the table). No transform does.
3. **A complexification adds columns, by `id`, and takes away neither rows nor columns.** Leave its columns
   out and the map it was made from is there again. Every use has its own: a place (`at`), an icon, an angle for
   each arrow. One may stand on another (icons on places) and then has all of that one's columns.
4. **Independent ones compose.** Two that add different columns to the same map are joined by `id`, in either
   order, with one result. What both stand on is shared, not doubled: icons and colours, each on the
   places, give one map with `at`, `icon` and `color`. Two that would write the same column are not independent:
   each names its own, or one stands on the other.

So when a person's edit takes `A` to `B`, and `A'` is a complexification of `A`, then `B'` is settled: a row that
was there keeps its values, a new one gets its by the use's rule, a deleted one is gone.

```
A  ── edit ──→  B
│               │      the same for each use, and so for uses composed
↓               ↓
A' ──────────→  B'
```

**The plain map is the base, never what is left of a fuller one.** It has a file of its own and knows of no use
made of it; no table with everything in it stands behind the others. What two give together is a new map, made from
them: where only one of them changed a value (the places, say), that one's is taken.

**`map`** (a provisional name) is the first complexification: the plain map with places,
names and the arrows' looks. Colours are the use `color` on it, which a map is opened in (`#d-candidates`).

| file | what it has |
|---|---|
| `orders.plain.jsonl` | the plain map: `id`, `from`, `to` |
| `orders.nodes.jsonl` | `map`: the same rows, all its columns, the plain ones too |

The table shows **every column** of the complexification that is open, so that what changes along with an edit is seen;
hiding some is VisiData's to do. A row added or deleted there, or on the map, is one of the plain map, and both files are
written. The plain file may be edited itself: `map` follows, keeping what it has for each `id`. Edited while no hub ran,
the file written last says which rows there are. A map from before is split so when the hub starts, its former files
kept as `*.old`.

As category theory: a complexification is a map over the plain one, two independent ones compose as their
fibre product over what they share, and a person's edit is carried to it by the ids.

`direct` needs no row of its own. An arrow's node is the arrow's row, `A → f → B`, drawn as a point; its two
halves follow from `from` and `to`; the merge before `B` is there when two or more arrive, one to a node, so
its place is a column of `B`'s row.

A use fills its columns from a rule, by hand, or from a source with the same ids: mermaid's own for
nodes, and for arrows, which have none there, what they join. What belongs to no one row is not a complexification:
it is computed when drawn (where two arrows cross), or it is another plain map (several maps made one).

What a use keeps is its own choice, as with a map of the globe. Angles given for every arrow cannot all be kept
where arrows close a loop; a scale that differs across and down keeps no angles; polar coordinates only write the
same places another way.

The first composition is `color + direct` (`#d-views`).

## A use as an adjunction: what is given, what is shown  {#d-adjoint}

*Decided with Crux. `map`, `name`, `text`, `uid`, `icon`, `color` and `direct` are so, by `window/uses.json`; the next uses are not built yet.*

```
        F: add the columns, all empty
plain  <=>  map
        U: forget them
```

A morphism of maps here takes rows to rows, keeps their ends, and keeps every value that is there; an empty one agrees
with any. Then `F` is left adjoint to `U`: `F(P) → M` is the same as `P → U(M)`. Three things follow.

- `U(F(P)) = P`: making a map of a plain one does nothing to it. Whatever is done in `map` is a change of the plain map
  (a row added or deleted, its ends or its `id`), a change of columns over the same plain map, or one and then the other
  (`i`: the row `n1`, then its `at`).
- `B'` of `#d-complexify` is `A'` and `F(B)` joined along `F(A)`: the rows of `A` keep their values, new ones are empty. A
  deletion goes the other way, so first `A'` is restricted to the rows that stay.
- Adjunctions compose: `plain <=> map <=> direct`, and so on for what stands on these.

**What is added is empty, not a default.** A default is the use's choice and does not come from the plain map. So a use has
its **columns**, only what a person gave (or a source with the same ids), empty where nothing was; and what is
**shown**, computed from them by named functions, never stored as given and not edited. A default changed later
moves nothing that a person chose.

```json
{"name": "box", "on": "map",
 "columns": {"shape": {"for": "node"}},
 "shown":   {"shape_": {"for": "node", "fn": "square_if_empty", "of": ["shape"]},
             "size_":  {"for": "node", "fn": "text_size", "of": ["label", "id", "shape_"]}}}
```

How a use is written:

- **`for`** — the rows a column is on: `node`, `arrow`, `row` (either), `relation` (an arrow of another kind than `contain` and `iso`), `merged` (a node
  at which two or more relations arrive); or `map`, one value for the whole (`cell`, the lattice).
- **`fn`** — a function of the program, by name; **`of`** — the columns it takes. Each function reaches its own `row`, the rows at its
  `ends`, or `all`: so it is known what to compute again after an edit. What one shows, another may take, but not in a ring.
- **A shown column's name ends in `_`**: beside `at`, which is empty for a node never moved, `at_` is where it is drawn. The table has
  both, and tells what a person gave from what was computed. The table saves every column, so the hub drops those with `_`
  when it reads: else a computed place would come back as one that a person gave. No given column's name ends so.

The plain map has no shown column, and what is typed in `id`, `from` and `to` is its own, whichever map the table shows.

```json
{"name": "direct", "on": "kind",
 "columns": {"node": {"for": "relation"}, "merge": {"for": "merged"}},
 "shown":   {"node_at_":  {"for": "relation", "fn": "midway", "of": ["at_", "node"]},
             "merge_at_": {"for": "merged",   "fn": "midway", "of": ["at_", "merge"]}}}
```

The window computes, for it draws; it says the values to the hub (`shown`), which writes them in the table's files. With no window
open they stay as they were. A new use needs its entry in `window/uses.json`, and a function if none there will do.

## Going back: chosen, not given  {#d-back}

*Decided with Crux (2026-12-30). `flow` is built so: its functions are in [haskell_svgs](https://github.com/Crux-xurC/haskell_svgs/blob/main/docs/back.md), and the hub runs them beside it.*

`U` forgets columns, and does not say what a use's picture means for the map below: its `at_` is dropped, and `map` is drawn by its own `at`. Where
it should mean something, the use says so, by a named function for each column that is written: `back`, beside `columns` and `shown`.

```json
{"name": "flow", "on": "kind",
 "columns": {"lane": {"for": "node"}},
 "shown":   {"rank_": {"for": "node", "fn": "rank",    "of": ["from", "to", "kind"]},
             "lane_": {"for": "node", "fn": "lane",    "of": ["rank_", "lane"]},
             "at_":   {"for": "node", "fn": "by_rank", "of": ["rank_", "lane_"]}},
 "back":    {"lane":  {"when": "move",   "fn": "across", "of": ["at_"]},
             "at":    {"when": "settle", "fn": "same",   "of": ["at_"]}}}
```

- **`move`**: a node is let go of in the use's picture. What is written is the use's own column, as far as the place is a person's to choose. The `shift` of
  `direct` (how far a point is from its own place) is one of these, there already.
- **`settle`**: the map below is given what the use shows. It is an edit of `map`, done before its columns are forgotten; so `U` and the adjunction stay as they are.

There are three ways from a use to `map`, and they are kept apart:

| | what it is | `at` of `map` | the use's columns |
|---|---|---|---|
| the dropdown | another picture of the same rows | stays | stay |
| the command, answered "back" | `U` | stays | kept by `id`, for the next time it is opened |
| the command, answered "settle" | a change by a named function | written | the same |

Nothing is settled unasked: to look at `flow` would else lay out `map` anew. The command asks, and only where the two differ: nodes joined by
arrows that kept their direction and length are one piece, with one question. The answer is a number: `0`, the default, is "back"; `1` settles by the use's
function; `2` to `9` are a person's to define, as other parameters of it. The nodes of a loop have one rank, and no column says where it might be cut: the
rank is an order to go on editing from in `map`.

**In the window.** `view: flow`, or with others (`color + flow`, `text + flow`). The hub gives `flow` the rows and draws each node where it says; that `at_` is said
anew over `map`'s, as a use may of what it stands on (two beside each other may not: `text + uid`). A container has no place of its own there. A node let go of, or
added, gets a `lane`, and its row's `at` is not touched; `place` does nothing. The moves of `map` are not shown, and reflected versions are apart, for both are places of `map`.

The command `back` goes from there to the view without `flow`. Alone it asks on the command line, piece by piece, the nodes of the piece ringed on the map: a number, `Enter` alone for `0`, `Esc` to leave with
nothing changed. All is written at once, after the last answer. `back 0` and `back 1` say one number for all. Any other command, or an edit, closes the question. A person's own numbers are in
`flow.choices.json` in the data folder (`{"2": {"say": "to the right", "towards": "right"}}`). Gone back, `flow` is done in the tree.

What a pair of ways keeps to: `map` changes in no column that `back` does not name; settled and shown again, the picture is the same; settled twice is once;
renamed and then shown is shown and then renamed. These are a lens's laws. It is no adjunction, and no pullback: that is two uses together (`#d-views`).

## Kinds: what an arrow stands for  {#d-kind}

*Decided with Crux, and built (2026-12-30).*

Containment is a result of complexification, not a part of the base. The plain map has the arrow `P → x` like any other; that it contains
is said over it, in a column. Two uses, as `name` and `text` are two: one is given, the other drawn from it.

| use | given | what it does |
|---|---|---|
| `kind` | `kind` (row) | says what a row stands for. It took the place of a column `in` of `map` |
| `contain` | — | reads `kind`, and draws what is contained in a region |

| `kind` | on | what it says | in `flow` |
|---|---|---|---|
| empty | any | an arrow, or a node, and no more | an arrow is a step |
| `contain` | an arrow | its first end contains its second | not counted |
| `iso` | an arrow | its two ends are the same thing, written twice | both ends have one rank |
| `whole` | a node | what it holds is one whole | nothing |

- `map` draws an arrow of kind `contain` as an arrow, and its container as a node with a place. Only `contain` makes a region of it: `view: contain`, or with others (`color + contain`,
  `contain + flow`). `direct` and `flow` stand on `kind`, and alone draw no region.
- `iso` is one row. `flow` is given it as an arrow each way, for alone it would be a step. It is drawn with a head at each end, and has no point in `direct`.
- An import gives no kind but `contain`: dashes and thick lines are looks, and what they mean is not guessed.

**No node is in two containers.** Where it seems to be, it is one of two things:

- **a chain**: `x` is in `P`, and `P` in `Q`. That `x` is in `Q` is the composite, and composites are not listed (`#d-identity`);
- **two nodes**: `P` and `Q` are independent. Then `x` in `P` and `x'` in `Q` are two rows, with an arrow of kind `iso` between them. It is between the
  nodes, not the containers: {1, 2} and {1, 3} share the 1, and are not the same.

So containers that overlap in part can be written as well. A map that says neither is told so, with the rows; none is dropped in silence, and no copy is made unasked.

**`whole` marks, and does nothing**: a program's entry point, the name of an organisation, "`C` is a category". An arrow that changes none it is
composed with is the identity (`e = e∘id = id`). So the mark is on the node's own row, which is its identity (`#d-identity`), and needs no second
arrow. A person gives it, by the command `whole`, which marks at once all that hold several and have none; an import only says how many these are. One that
holds a single node, or nothing, may be marked too, in the table. A node so marked has a second line round it; its region, an unbroken edge.

`iso` alone goes beyond the free category, which has no isomorphism but the identities: it adds an inverse and the relations that make it one. `C` is then
the category presented by the arrows and these.

**`hide KIND`, `show KIND`** (`hide contain`): the arrows of that kind are not drawn. It is only looked at: no row and no place changes, and `flow` counts as
before. The map says what is hidden and how many (`hidden: contain 30`), so that hidden is not taken for absent. A node marked `whole` stays in sight; another container
that is left with no arrow in sight is hidden too. A reflected SVG and the draft of `activity` leave out what is hidden. In the view `contain` its arrows are regions, and are not
hidden. `show` alone shows every kind. What is hidden is kept in the map's file (`"hidden": ["contain"]`), and is no edit in the tree.

### An import is a copy, on the plain map  {#d-import-uses}

*Decided with Crux, and built (2026-12-30).*

- **The plain map comes first**: `id`, `from` and `to` of each row of the list. That a person adds the rows (`#d-complexify`) holds: a person asked for the copy.
- **Each other column goes to the use that owns it**, by `window/uses.json`. The list says what the source says, and the program that makes it knows of no view.
  `label` is copied to `name` too: else `uid`, `text` and `icon` find no name and show the `id` alone.
- What no use owns (`box`, `shape`, `note`, `line`) stays in the list, and is not put in `map`.
- It is drawn and opens in the view asked for (`flagman import --view icon+contain FILE`), or in the usual one for its format: `color + contain` for mermaid. The SVG has
  no `direct` or `flow`: these are made when it is opened.
- Which program reads a format is to be chosen in one place, outside those programs (in `window/src/import.rs`); the first line of the list says the `format`. Only mermaid and icons are read now; for a table, a person would have to
  say which columns are the ids and the ends.

A sign for display beside the `id` was considered and dropped: what was missing was the name.

### Still open  {#kind-open}

- Built as proposed, to be judged in use: a container without the mark is hidden with its arrows; an `iso` has no point in `direct`; what is hidden is left out of the
  reflected SVG and the draft.
- A name or a colour given at one end of an `iso` is not copied to the other. That a difference is told is not built.
- A container that was a region when imported has no `at`; `map` seats it amid what it holds, until it is moved.
- Maps from before are not changed over: a column `in` in one is a column of no use.

## Candidates, and what each needs  {#d-candidates}

*`name`, `text`, `uid`, `shape`, `icon` and `color` are decided with Crux; the others are candidates. Built are `kind`, `name`, `text`, `uid`, `icon`, `color`, `contain`, `direct` and `flow`.*

A use that needs much is cut into uses that need little, each on the one before: gathering by colour is a use of a map that
has colours, not one that gives them. **Given**: columns a person fills. **Taken**: columns of what it stands on. **For the whole**:
one value for the map. **Reach**: what a value is computed from (`#d-adjoint`).

| use | on | given | taken | for the whole | shown | reach |
|---|---|---|---|---|---|---|
| `cycle` | plain | — | `from` `to` `kind` | — | `cycle_` | all |
| `rank` | `cycle` | — | `from` `to` `kind` `cycle_` | `count`: longest / shortest | `rank_` | all |
| `ends` | `cycle` | — | `from` `to` `kind` `cycle_` | — | `end_`: start / end | ends |
| `name` (built) | `map` | `name` (row) | — | — | — | row |
| `color` (built) | `map` | `color` (row) | — | — | — | row |
| `paint` | `map` + `rank` | — | `rank_` | `palette` | `color_` | row |
| `kind` (`#d-kind`, built) | `map` | `kind` (row) | — | — | — | row |
| `contain` (`#d-kind`, built) | `kind` | — | `from` `to` `kind` | — | — | all |
| `flow` (`#d-back`, built) | `kind` | `lane` (node) | `from` `to` `kind` | — (`towards`, `step` only in going back) | `rank_` `lane_` `at_` | all |
| `gather` | `color` | — | `at_` `color` | `gap` | `at_` | all |
| `lanes` | `flow` + `color` | — | `at_` `color` | `gap` | `at_` | all |
| `polar` | `map` | — | `at_` | `center`: a node | `r_` `theta_` | row, and the centre |
| `rings` | `polar` + `rank` | — | `theta_` `rank_` | `step` | `at_` | row, and the centre |
| `angle` | `map` | `angle` `length` (relation) | `from` `to` `at_` | — | `at_` | all |
| `text` (built) | `name` | — | `id` `name` `at_` `cell` | — | `size_` `cell_` | row; all for `cell_` |
| `shape` | `text` | `shape` (node) | `size_` `at_` `cell_` | — | `outer_` `cell_` | row; all for `cell_` |
| `uid` (built) | `name` | — | `id` `name` `cell` | — | `uid_` `cell_` | row |
| `icon` (built) | `uid` | `icon` (node) | — | — | — | row |
| `direct` (built) | `map` | `node` (relation), `merge` (merged) | `from` `to` `at_` | — | `node_at_` `merge_at_` | ends |

- **On more than one** (`a + b`) is their composition, joined over what both stand on. So `on` is to take a list.
- `cycle`, `rank` and `ends` need no place, so they stand on the plain map. An arrow that is an identity or containment is not counted.
- The strict initial object, with exactly one morphism to each, is rare where ways part and meet: `ends` takes the
  nodes with no arrow in as starts, and with none out as ends.
- `at` and `cell` are not rewritten: a use shows an `at_` or `cell_` of its own over the one it takes.
- **Reach is naturality.** With reach `row`, adding a row and then making the use is making it and then adding: nothing
  else moves. With `all` this holds only for renaming, and an edit may move the rest.

### `name`

The first to make on a map: a column `name` for each node and arrow, and nothing shown. The drawing is `map`'s, and it is
not the `id`: arrows go by that, two rows may have one name, and a changed name renames nothing. The table is where it is
typed and seen. It is not `label`, which `map` has and draws. A map is worked on in steps: names first (`name`), then a
frame set by each name (`text`) and then its shape; or, beside that, a short sign of one size (`uid`) and then a picture (`icon`).

### `color` is not `map`'s

What was called `map` was `color` made on `map`: places and names, and colours over them. So `color` is a use of its own, with
its one column, and `map` alone is drawn in one colour. A store from before is parted when the hub starts: the colours go to
`orders.color.jsonl` by `id`, the former files stay as `*.old`, and what was open is opened with its colours. `direct` stands on `map`
and has none: with colours it is the composition `color + direct`, the first one built. A column
that no use names stays in `map`, as it was given.

### `text` and `shape`

`text` stands on `name`: it draws each node as the least rectangle that holds its name, or its `id` while it has none, and the identity
arrow goes round it. It asks for nothing more, so its table has the column `name` too, and a name typed there sets the frame anew. `size_` is
its width and height as drawn, in pixels. A long name is broken into lines, as elsewhere. An arrow's name stays in the table, and a node's `label` is not drawn here.
`cell_` is `cell`, or as much larger as it must be to part the frames that would meet, with room for an arrow between; of the two sides, the one that has
to grow less. So one long name far from the others widens nothing. It is found again when a move ends, not during it; `cell` stays as it was given.
Nodes less than a cell apart both ways are left as they are, and may overlap.

`shape` is what is laid over that rectangle; empty, it is the rectangle.

- An arrow's line runs from centre to centre and what lies over it hides it: a shape changes no direction, only where
  the line comes out. The head cannot be hidden, and is put where the line crosses the outline.
- `shape` widens the cell by one factor for both sides, so straight lines keep their direction. `text` may change it.

### `uid` and `icon`  {#uid}

`uid` stands on `name` too, and goes the other way: every node stays one size, and what is said of it is cut to that. Its **UID** is the `id`
over the first three characters of the name, seven at most; the `id` tells nodes apart, and the three only remind of the name (many
share them). An `id` of more than four is cut to three and `…`; `sort` gives short ones. With no name there is the `id` alone. `uid_` holds it as drawn.

- One size needs no search for room: circles and cell are both twice `map`'s (`outline.rs`, `TWICE`), so the drawing is
  `map`'s, twice as large, with letters and lines as they were. Nothing meets that did not there, arrows go the same way, and it fits either guide. `cell` is not rewritten.
- Twice is room for the widest three characters with a picture of 20 pixels between the two lines, so `icon` changes no size.
- A node's `label` is not drawn here; the table has the whole name, and a container is titled by it.
- `text` and `uid` both say what a node looks like, and `cell_`; so they are not composed.

`icon` stands on `uid` and adds the picture only, between the two lines: the column `icon` has its name. The pictures are a person's own, none
come with flagman: `flagman import FILE.svg` (or a folder) keeps a copy as `$XDG_DATA_HOME/flagman/icons/<name>.svg`, and
the dictionary pane offers what is there, picture and name (`icon.rs`): 16 before anything is typed, the last picked first (`icons.few.json`, one for all
maps; at first some common names of lucide's), as there may be thousands.

- A picture is a shape. It is drawn in its node's colour, which `icon + color` gives; its own colours would be lost on the dark ground, or be lost as a sign of kind.
- A name that has no picture leaves the node as in `uid`, and is said under the map. One name stands for one picture: another file
  of that name is refused, unless `--replace` says so, as maps may use it.
- What cannot be read, or shows nothing, is not kept, and why is said; the others of the folder are. Only the folder's own files are taken, not those in folders within it.
- A reflected SVG has the pictures in it.

## Views: `map`, `name`, `text`, `uid`, `icon`, `color`, `direct`, and two together  {#d-views}

A **view** is a use, or several joined over what they stand on. Its file has every row and column of `map` and those of its uses:
`orders.name.jsonl`, `orders.text.jsonl`, `orders.uid.jsonl`, `orders.icon.jsonl`, `orders.color.jsonl`, `orders.direct.jsonl`, and `orders.color+direct.jsonl`, which is made when it is opened. In the hub a use's values are
kept by the row's `id`, once, and each file is written from them; a composition has nothing of its own.

Rows are added and deleted in `map`, `name`, `text`, `uid`, `icon` and `color`, where there is a point for each node and a line for each arrow. `direct` draws more than
there are rows, so not there (`"rows": "fixed"` in `uses.json`). It adds two columns:

| column | on | what is drawn |
|---|---|---|
| `node` | an arrow's row | the arrow as a node of its id, `A → f1 → B` |
| `merge` | the row of a node at which two or more arrows arrive | the point before it where they meet, `B_merge` |

The value is how far a person moved that point, in cells, from where it stands by itself: between what it joins.
So it follows when these are moved. The columns are empty until then, and `node_at_` and `merge_at_` say where the point is drawn; what
was moved by hand stays under its `id`. The halves of the arrows and the merges are no rows: the window draws them.

Places are `map`'s, so a node moved while `direct` is shown is moved in `map` (`place` too). The table has the
file of what the map shows, with all its columns; an edit there goes to the one whose column it is. A column hidden there is in no row of what
it saves: that is read as unchanged, not as emptied. The reflected versions are
kept apart for `direct`, as they are compared by places, which the others share; the logged moves of `map` are shown in all. The lattice and the cell size are shared.

A store from before the views, with `direct` written over it, is taken back to what it was when the hub
starts (`undirect` of haskell_svgs); the former files stay beside it as `*.old`.

## Sorting  {#d-sort}

Editing never changes a number or the order: a new row takes the next number. `sort`, a command, closes
them up when it is asked for (decided with Crux): the nodes `n1`, `n2` … in the order they stand in, then the
arrows by the nodes they join, `f1`, `f2` …. Only such numbers change; a name of another form is somebody's.

It is refused, and nothing changes, while a node is joined to nothing (it has only its identity, holds
nothing and is in no container; compare `#d-connection-invariant`) or an arrow lacks an end, as when its
node was deleted. The map names those rows and rings the nodes.

What goes by the names follows: ends, containers, the views' places, the logged moves. Each sort's former and
new names are kept in the map's config (`sorted`), so that a version reflected before it still compares.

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
