"""flagman: the table pane's VisiData config (vd --config this FILE nodes.jsonl).

Six things, so the table and the map stay in step through the shared file (the
table and the hub both write it, and the hub settles between them;
docs/structure.md D-pane-view, docs/ui.md D-table-visidata):

  * flagman_watch   — reload a sheet when its source file changes on disk, so a
                      map edit (the hub rewriting the rows) shows up here;
  * flagman_autosave — save the sheet to its source on every cell edit, so a
                      table edit reaches the map at once (no Ctrl+S) — the hub
                      watches the file and broadcasts. This keeps it within the
                      table pane: no new event, no hub change;
  * flagman_edit    — e: no reload while a cell is being typed; if the file changed
                      meanwhile, it is read first and the value goes to the row of
                      the same id, so neither change is lost;
  * flagman_open_cell — Shift+Right: ask the hub to open the dictionary on the
                      current cell; what is picked comes back through the file. In the tree
                      the row's command goes to the command line, for Tab to type;
  * flagman_listen  — put the cursor on the row of the node selected on the map,
                      and show the file of the view that the map shows;
  * flagman_delete  — d, x and Del delete the row through the hub, at once, a node
                      with its arrows (gd, gx, gDel: the selected rows).

Imports live inside the functions: @VisiData.api rebinds their globals to
VisiData's module, so module-level imports here would not be in scope."""

from visidata import vd, Sheet, VisiData


@VisiData.api
def flagman_show(vd):
    """The sheet of the map, over the file of the view shown: called again and again,
    as the hub may say which before there is a sheet, or while a cell is typed."""
    from visidata import UNLOADED, Path

    if not vd.flagman_shown or vd.flagman_typing:
        return
    for sheet in list(getattr(vd, "sheets", [])):
        source = str(getattr(sheet, "source", "") or "")
        if source not in vd.flagman_files or source == vd.flagman_shown:
            continue
        # (a load is still to come or running: its rows would mix with the others)
        if sheet.rows is UNLOADED or sheet.currentThreads:
            continue
        sheet.source = Path(vd.flagman_shown)
        sheet.name = sheet.source.name.removesuffix(".jsonl")
        sheet.columns.clear()  # it has columns of its own
        vd.flagman_seen[id(sheet)] = None  # loaded by the watch


@VisiData.api
def flagman_watch(vd):
    """Poll each loaded sheet's source file; reload it when its mtime moves, and
    once when first seen: a write between its load and now would go unnoticed."""
    import os
    import threading
    import time

    from visidata import UNLOADED

    def mtime(path):
        try:
            return os.path.getmtime(path)
        except OSError:
            return None

    def loop():
        seen = vd.flagman_seen
        while True:
            time.sleep(0.4)
            vd.flagman_show()
            for sheet in list(getattr(vd, "sheets", [])):
                path = str(getattr(sheet, "source", "") or "")
                if not path or not os.path.exists(path):
                    continue
                # a load is still to come or running: a second would mix its rows
                if sheet.rows is UNLOADED or sheet.currentThreads or vd.flagman_typing:
                    continue
                m = mtime(path)
                key = id(sheet)
                if seen.get(key) != m:
                    seen[key] = m
                    try:
                        sheet.reload()  # @asyncthread; safe to trigger from here
                    except Exception:
                        pass

    threading.Thread(target=loop, daemon=True).start()


@VisiData.api
def flagman_autosave(vd):
    """Save a .jsonl sheet to its source whenever a cell is set (edit, paste).
    Uses the jsonl saver directly, so there is no overwrite prompt. The file is put
    in place whole: the hub may read it at any moment."""
    import os

    from visidata import Column, Path

    original = Column.setValue

    def setValue(self, row, value):
        original(self, row, value)
        sheet = getattr(self, "sheet", None)
        source = getattr(sheet, "source", None)
        if sheet is not None and source is not None and str(source).endswith(".jsonl"):
            try:
                whole = f"{source}.saving"
                vd.save_jsonl(Path(whole), sheet)
                os.replace(whole, str(source))
            except Exception:
                pass

    Column.setValue = setValue


vd.flagman_seen = {}  # the time of the file each sheet was last loaded from
vd.flagman_typing = False  # a cell is being typed


@VisiData.api
def flagman_edit(vd, sheet, row, col):
    """Edit a cell. A reload replaces the rows, and a value typed for a former one
    would be lost."""
    import os

    if row is None:
        vd.fail("no rows to edit")
    path = str(getattr(sheet, "source", "") or "")
    if not path.endswith(".jsonl"):
        col.setValues([row], sheet.editCell(sheet.cursorVisibleColIndex))
        return
    vd.flagman_typing = True
    try:
        value = sheet.editCell(sheet.cursorVisibleColIndex)
        if str(sheet.source) != path or os.path.getmtime(path) != vd.flagman_seen.get(id(sheet)):
            vd.flagman_seen[id(sheet)] = os.path.getmtime(str(sheet.source))
            vd.sync(sheet.reload())
        # (a reload may also have been running when the typing began)
        if not any(r is row for r in sheet.rows):
            row = next((r for r in sheet.rows if r.get("id") == row.get("id")), None)
        col = next((c for c in sheet.columns if c.name == col.name), None)
        if row is None or col is None:
            vd.fail("not written: the row is no longer there")
        col.setValues([row], value)
    finally:
        vd.flagman_typing = False


@VisiData.api
def flagman_open_cell(vd, sheet, row, col):
    """Send the cell to the hub ($FLAGMAN_HUB), which opens the dictionary on it."""
    import json
    import os

    if not str(getattr(sheet, "source", "")).endswith(".jsonl"):
        sheet.execCommand("slide-right")  # not the map's rows: the usual key
        return
    if not os.environ.get("FLAGMAN_HUB"):
        vd.warning("the dictionary needs the hub (run/flagman)")
        return
    event = {"pane": "table", "on": "cell.open", "id": row.get("id"), "column": col.name}
    try:
        vd.flagman_hub.sendall((json.dumps(event) + "\n").encode())
    except (AttributeError, OSError):  # not connected, or no longer
        vd.warning("the hub does not answer")


vd.flagman_hub = None  # the socket to the hub, while connected
vd.flagman_can = None  # what the map shown can be asked for, while connected
vd.flagman_files = set()  # the files of its views, each since the start
vd.flagman_shown = None  # the one of the view shown


@VisiData.api
def flagman_delete(vd, sheet, rows, usual):
    """Delete rows of the map. VisiData's own keys leave the file as it was (d, x)
    or clear one cell (Del); in any other sheet they do as `usual`."""
    import json
    import os

    ours = str(getattr(sheet, "source", "")) in vd.flagman_files
    if not ours and not (os.environ.get("FLAGMAN_HUB") and str(sheet.source).endswith(".nodes.jsonl")):
        sheet.execCommand(usual)
        return
    if not vd.flagman_can or "row.delete" not in vd.flagman_can:
        vd.warning("rows are not deleted here: view `map` or `color` first" if vd.flagman_can else "the hub does not answer")
        return
    ids = [r.get("id") for r in rows]
    event = {"pane": "table", "on": "row.delete", "ids": ids}
    try:
        vd.flagman_hub.sendall((json.dumps(event) + "\n").encode())
    except (AttributeError, OSError):
        vd.warning("the hub does not answer")
        return
    # here at once, for the next key; the hub's file, with the same, comes after
    nodes = {r.get("id") for r in rows if r.get("id") and r.get("from") == r.get("to") == r.get("id")}
    gone = {id(r) for r in rows}
    sheet.rows[:] = [r for r in sheet.rows
                     if id(r) not in gone and r.get("from") not in nodes and r.get("to") not in nodes]
    sheet.clearSelected()
    sheet.cursorRowIndex = max(0, min(sheet.cursorRowIndex, len(sheet.rows) - 1))


@VisiData.api
def flagman_listen(vd):
    """Stay connected to the hub ($FLAGMAN_HUB), as a pane: a node selected on the
    map moves the cursor to its row. Connects again when the hub is restarted."""
    import json
    import os
    import socket
    import threading
    import time

    hub = os.environ.get("FLAGMAN_HUB")
    if not hub:
        return

    def select(node):
        for _ in range(20):  # up to 1 s: a new row comes with the next reload
            for sheet in vd.sheets:
                if not str(getattr(sheet, "source", "")).endswith(".jsonl") or sheet.currentThreads:
                    continue
                for i, row in enumerate(sheet.rows):
                    if row.get("id") == node:
                        sheet.cursorRowIndex = i
                        return
            time.sleep(0.05)

    def loop():
        while True:
            try:
                with socket.socket(socket.AF_UNIX) as s:
                    s.connect(hub)
                    vd.flagman_hub = s
                    for line in s.makefile("r", encoding="utf-8"):
                        try:
                            msg = json.loads(line)
                            if msg.get("pane") == "table" and msg.get("on") == "select":
                                select(msg.get("id"))
                            if msg.get("pane") == "map" and msg.get("files"):
                                vd.flagman_can = msg.get("can")
                                vd.flagman_files.update(msg["files"].values())
                                vd.flagman_shown = msg["files"][msg["def"]["view"]]
                        except Exception:
                            pass  # one bad message must not end the listening
            except OSError:
                pass
            vd.flagman_hub = vd.flagman_can = None
            time.sleep(1)

    threading.Thread(target=loop, daemon=True).start()


Sheet.addCommand("Shift+Right", "flagman-dictionary",
                 "vd.flagman_open_cell(sheet, cursorRow, cursorCol)",
                 "open the dictionary on this cell")

# (by its usual name: Tab, in a cell, goes on to the next by it)
Sheet.addCommand("e", "edit-cell", "vd.flagman_edit(sheet, cursorRow, cursorCol)",
                 "edit this cell, whatever changes on the map meanwhile")

for _key, _usual, _rows in [
    ("d", "delete-row", "[cursorRow]"), ("x", "cut-row", "[cursorRow]"), ("KEY_DC", "delete-cell", "[cursorRow]"),
    ("gd", "delete-selected", "selectedRows"), ("gx", "cut-selected", "selectedRows"), ("gKEY_DC", "delete-cells", "selectedRows"),
]:
    Sheet.addCommand(_key, "flagman-" + _usual, f"vd.flagman_delete(sheet, {_rows}, {_usual!r})",
                     "delete from the map (elsewhere: " + _usual + ")")

# Idle, VisiData stops redrawing until a key; a reload must show without one.
vd.timeouts_before_idle = -1
vd.curses_timeout = 400  # ms between idle redraws, to stay light (100 by default)

# In a narrow pane the box of messages covers the cells until a key is pressed:
# show it for warnings and errors only (Ctrl+P lists every message). No option
# turns it off, and the message of the day, fetched from the net, would open it.
vd.options.motd_url = ""
_messages = VisiData.recentStatusMessages.fget


@VisiData.property
def recentStatusMessages(vd):
    return _messages(vd) if any(pri > 0 for pri, _ in vd.statuses) else ""


vd.flagman_watch()
vd.flagman_autosave()
vd.flagman_listen()
