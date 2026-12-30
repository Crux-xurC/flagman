# How to use

How a diagram becomes a map, and how the map is put in order. Why things are so: [ptopmap.md](ptopmap.md), [ui.md](ui.md). What is not
promised: [scope.md](scope.md).

## 1. Install

```sh
nix profile add .                                  # in flagman's checkout; later: nix profile upgrade flagman
```

`import` calls `abstract-nonsense` ([haskell_svgs](https://github.com/Crux-xurC/haskell_svgs)), which comes along; `ABSTRACT_NONSENSE` names another. `flagman` alone opens the map `orders`, an example at first.

## 2. Icons (once)

```sh
flagman import ~/ダウンロード/SVG/lucide-main/icons
flagman import ~/ダウンロード/SVG/simple-icons-develop/icons
```

The first set has the name where both have one: 35 of the second are named and left out. Copies are kept in `~/.local/share/flagman/icons/`.

## 3. From a diagram to a map

```sh
flagman import 道具.mmd          # a flowchart; or a .md: one import for each of its mermaid blocks
flagman open 道具                # the same, in a window
```

`import` prints the path of an SVG, to look at. `--view icon+contain` draws and opens it in another view. `open` takes the name of the folder it is in; without one, or with a wrong one, it lists what there is.
Everything is in `~/.local/share/flagman/imports/<name>/`:

| File | What |
|---|---|
| `<name>.list.jsonl` | what the diagram said: the objects, then the arrows |
| `<name>.svg` | the drawing |
| `<name>.nodes.jsonl` | the map, from the first `open` on; yours |
| `<name>.plain.jsonl`, `.name.jsonl`, `.icon.jsonl` … | the plain map, and a file for each use |

**A table of planned tools.** What is kept as a table for `gen.py` (`old/chicomecoatl/notes/mermaid/`) becomes mermaid first, the planned rows over those there are:

```sh
python3 -I gen.py 道具.tsv OUT 予定.tsv && cp OUT/全体.mmd 道具と予定.mmd
flagman import 道具と予定.mmd && flagman open 道具と予定
```

## 4. Putting it in order

`:` on the map (or a click) goes to the command line, right, below: type some of a command, `Enter` runs the chosen one, `Esc` goes back. The same
commands are in the dropdowns above it: `view`, `flow`, `kind`, `layout`, `rows`, `versions`, `tree`.

1. **Places.** `view: map`. Click a node, `m`, move, click; `c` puts it on the nearest point of the guide. `place: all nodes on the guide`
   lays all of them out anew (`place: undo`). `fit: cells to the labels` shows everything.
2. **Names.** `view: name`, then type in the column `name` of the table. A click on a node goes to its row. `view: text` frames each name.
3. **Icons.** `view: icon`. On a cell of the column `icon`, `Shift+→`: a few are at hand. `↑` `↓` or a digit choose, `Enter` puts it in.
   Typing searches all of them (`data`, `git`). What is picked is first the next time, and the last of the 16 goes. `Shift+←` leaves.
4. **Colours.** `view: icon + color`, and `Shift+→` on a cell of the column `color`: what is there in one colour, what is planned in another.
5. **The order the arrows give.** `view: color + flow`: each node below what leads to it. `m` moves one across (its `lane`; how far down it is, the arrows say). The map's own places are kept.
   `back` returns, and asks for each group that stands elsewhere: `0` or `Enter` leaves it as the map had it, `1` takes it from the flow; `Esc` leaves everything. `back 1` takes all, `back 0` none.
   `save` first: then `drop` undoes it.
6. **What contains, and what is the same.** An import opens with its boxes as regions (`view: color + contain`); in `view: map` they are nodes, with an arrow to each node they hold.
   `view: kind`, and `Shift+→` on a cell of the column `kind`: `contain`; `iso` for an arrow between two nodes that are one thing (put a node that is in two boxes in each of them, and join the two); `whole` on a node, for what is one whole. The command `whole` marks all that hold several.
   `hide contain` leaves those arrows out of the picture, and the map says so; `show` brings them back. Nothing moves.
7. **Keep it.** `reflect` writes the map as JSON and SVG to `~/.local/share/flagman/versions/`; the last 8 stay. The dropdown `versions` also lays one under the map.

**A picture that moves.** tezcatl's `activity_map` moves a reflected SVG by an `activity.json`. `activity` writes a list to make that from, `orders.effects.jsonl` beside the map (its path is said): each
node and arrow with its name and id. Write in `when` something happens, and which `effects`. Run it again after the map has changed: what you wrote stays.

Before an SVG is given to anyone: one made in `icon` has the pictures in it ([scope.md](scope.md)).

### Saving, branches, and the tree

What you edit is kept, but provisional, until `save` in the command line. `branch NAME` saves it as a branch instead, and leaves the rest as it was; `drop` goes back to what was saved.

`tree` shows what was made of the map, and how far: grey is not begun, blue is begun, green is done, `icon 8/11` says how many points are settled, ` *` that it is not saved. The point with the light is where you are.

1. Click a point. The command line says `Tab: go icon`.
2. `:`, then `Tab`, then `Enter`, and you are there. From the table: `Shift+→`, `Tab`, `Enter`.
3. With something unsaved, going to a branch or back is refused: `save`, `branch NAME` or `drop` first.

A point that needs no icon: pick the empty one in the dictionary, or `done` for all that are left in this view. After `reflect`, `take icon` goes on from that file.

To change the tree's colours and icons, write rules in `~/.local/share/flagman/tree.look.json`, as `[{"match": {"id": "icon"}, "set": {"color": "amber"}}]`.

## 5. A demonstration, in five minutes

| Step | To show |
|---|---|
| `flagman import 道具.mmd`, open the SVG | the diagram as written: tools in boxes, files between them |
| `flagman open 道具` | the same in a window, and its rows in the table |
| click `t_xipe` | the table goes to its row; and `m` moves it, and `at` follows |
| `view: name`, name three nodes; `view: text` | one kind of thing at a time |
| `view: icon`, `Shift+→`, pick `database`; then type `ocaml` | few at hand, all within reach |
| open `道具と予定`, colour the tools of 予定 | what is there and what is planned, in one map |
| `reflect` | the result as a file |
