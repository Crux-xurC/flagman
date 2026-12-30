# Scope

What flagman does not promise and will not become, what happens there, and what a person does; before it, what may be relied on.
How it is used: [how-to-use.md](how-to-use.md). What is being worked on: [issues.md](issues.md).

**Status (2026-12-30).** Early. The files a map is kept in may still change; a former store is taken over when the hub starts, and kept beside as `*.old`.

## How to read it (for people and AI reviewing or verifying)

- Something **inside the scope** that does not work is a bug: report it with the steps.
- Something **outside** that happens as written here is not a bug. Report it if something else happens, or if rows are lost without a word.
- A boundary not in these tables: ask first; once decided, it gets a row here.

## What flagman is for

To look at a diagram as points and arrows, and to put it in order by hand: names, places, pictures, colours, one kind at a time.
It is **a person's reading of a diagram, not a source of truth** about the program that the diagram is of.

## Outside the scope

| What | What happens | What a person does |
|---|---|---|
| **Reading files of other formats.** flagman reads no mermaid and no SVG collection itself: `abstract-nonsense`, a program of its own, makes JSON of them, with [a scope of its own](https://github.com/Crux-xurC/haskell_svgs/blob/main/docs/scope.md) | Without it `import` says that it is not there, and nothing is made. All else works | It comes with the Nix package; else name it in `ABSTRACT_NONSENSE` |
| **Any diagram but a flowchart** (sequence, class, state, gantt …) | Refused, with the line | — |
| **The look of the source**: its colours, styles and direction | Not taken over. Shapes are kept in the column `shape`, and not drawn yet | Give colours in `color` |
| **Following the source.** An import is a copy | A changed file changes nothing. Importing it again makes a new list and SVG; **a map that was opened stays as it is**, without the changes | Put the change in by hand; or move the map's files (`<name>.nodes.jsonl` and those beside it) away, and open it anew |
| **Writing mermaid back** | Not done | — |
| **Whether the diagram is true** of the program, up to date, or free of mistakes | A mistake in the source is drawn as it stands (an arrow to itself is a loop) | Read it; correct the source |
| **A layout without crossings** | `place` and `import` give a start; in a large map long arrows cross and pass over texts | Move nodes (`m`, `c`), or cut the map into smaller ones |
| **Moving pictures.** flagman's SVG stands still | SCADA and sequence diagrams are for tezcatl's `activity_map`, with an SVG of flagman | Write its `activity.json` by the ids |
| **`activity.json` itself.** `activity` writes a draft of it, a list by id | The rules are written by a person, and tezcatl alone checks them | Take from the draft what has a `when` |
| **The letters of an SVG.** They are text, not outlines | Without the named font another is taken, and a line may be wider or narrower | Set `FLAGMAN_FONT` to one that is there |
| **A tidy `flow`.** Nodes stand by rank and lane, as listed | Arrows may cross and pass over nodes; a loop is one row; boxes may overlap; nodes given one lane lie on each other | Move them across; or go `back` and arrange the map |
| **Taking `back` back** | The places it wrote are an edit like others: no command undoes it alone | `save` before it; then `drop` |
| **Very large maps** | The largest imported so far have some hundred nodes. Nothing is promised for thousands | Import a part |
| **Icons.** None come with flagman, and it gives no rights in any | Imported ones are the person's copies in `~/.local/share/flagman/icons/`, outside the repository; `.gitignore` names `/icons/` and `/SVG/` besides | Keep to their licences; brands' pictures are trademarks too |
| **Giving away what `reflect` and `import` write** | **An SVG made in `icon` has the pictures in it.** An import's folder has a copy of the source and its path (`source`, and in the list) | Look before publishing one |
| **The colours of an icon** | A picture is drawn as a shape in its node's colour. One with a background is a filled square, and is said to be | Choose one without |
| **Two icons of one name** | The second is refused, by name; `--replace` puts it in place, in every map that uses it | Rename the file |
| **Many people on one map, or a map over a network** | One window and one hub for a map, on a Unix socket of the user's | — |
| **Safety against hostile files** | An SVG is read by librsvg, which loads nothing from outside the file; there is no wall beyond that | Import files that you would open anyway |
| **Backup, and undo for all** | There is no history: `drop` goes back to the last `save` and no further; the last deletions and the last `place` can be undone while the hub runs; the last 8 versions are kept, all beside the map or above it: with the folder they are gone | `save` often; copy the folder |
| **Two edits at the same instant.** The files are not locked | A save that falls in the few milliseconds in which the hub writes, or the plain map's file changed by a program within 400 ms of a save in the table, may be written over | Look at the cell; type it again |
| **Joining, renaming or deleting a branch** | Not done. What the trunk gets, a branch has, but for what it changed itself; that the two differ there is not said | Go to one, and do the other's edits again |
| **Maps copied by hand** | A copy of a map's files has the same id, so the same recipe | Take `map_id` out of the copy's `*.map.json` |
| **Platforms** | Linux x86_64 with Nix, GTK 4. Nothing else is tried | — |

## Inside the scope

| Promise | Watched by |
|---|---|
| A map is JSON lines, one row an arrow; a node is the arrow from itself to itself. `id`, `from`, `to` alone are the plain map; every other column belongs to a use | the hub's tests |
| The table and the hub both write, and the hub settles between them (`bus.md#two-writers`): a change on the map shows in the table, one in the table on the map, and a cell saved in the table is kept by whatever is done next on the map | the hub's tests |
| A use adds columns and takes nothing away; an empty cell stays empty, and what is computed ends in `_` and is not read back | the hub's tests |
| `flagman import` only reads the source; a file with a mistake in it leaves its last good import as it was | the window's tests; by hand |
| `flagman open NAME` opens an import as a map of its own, its nodes where the SVG has them, every column kept. It is made once, and no later import touches it | the window's tests; by hand, 55 nodes |
| 16 icons at most are offered before anything is typed; one that is picked comes first and pushes the last out. Typing searches all, 40 shown at once, names that begin so first | the hub's and the window's tests |
| What is saved is brought back whole: every row and column, the cells, the lattice. What is not saved is never given up but by `drop`. Without the program `recipe` there is no saving and no tree, and all else works | the hub's tests; by hand |
| `Tab` in the command line types and runs nothing; the desktop's clipboard is not touched | by hand; no code of the command line uses that clipboard |
| `flow` changes no place of the map. `back` changes `at` alone, and only where an answer says so; left half way, nothing. Without the program `flow` that view is not opened, and all else works | the hub's tests; by hand |
| What was written in the draft of `activity` stays when it is made again, and goes along when `sort` gives other ids; is a line not understood, the file is left as it is | the hub's tests; haskell_svgs' |
| Each object of a written SVG has the id it has in the map, once, and its words are text ([ui.md](ui.md#names)) | the window's tests; by hand, with tezcatl's effects in a browser |
| An icon is kept only if it can be drawn; what is refused is named, and the others are kept | the window's tests; by hand, 5,657 icons |

## Planned

`shape` over `text`; the honeycomb lattice.
