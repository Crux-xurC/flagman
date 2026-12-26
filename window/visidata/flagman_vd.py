"""flagman: the table pane's VisiData config (vd --config this FILE nodes.jsonl).

Four things, so the table and the map stay in step through the shared file (the
hub is its one map-writer; docs/structure.md D-pane-view, docs/ui.md
D-table-visidata):

  * flagman_watch   — reload a sheet when its source file changes on disk, so a
                      map edit (the hub rewriting the rows) shows up here;
  * flagman_autosave — save the sheet to its source on every cell edit, so a
                      table edit reaches the map at once (no Ctrl+S) — the hub
                      watches the file and broadcasts. This keeps it within the
                      table pane: no new event, no hub change;
  * flagman_open_cell — Shift+Right: ask the hub to open the dictionary on the
                      current cell; what is picked comes back through the file;
  * flagman_listen  — put the cursor on the row of the node selected on the map,
                      and show the file of what the map shows (`map` or `direct`).

Imports live inside the functions: @VisiData.api rebinds their globals to
VisiData's module, so module-level imports here would not be in scope."""

from visidata import vd, Sheet, VisiData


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
        seen = {}
        while True:
            time.sleep(0.4)
            for sheet in list(getattr(vd, "sheets", [])):
                path = str(getattr(sheet, "source", "") or "")
                if not path or not os.path.exists(path):
                    continue
                # a load is still to come or running: a second would mix its rows
                if sheet.rows is UNLOADED or sheet.currentThreads:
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
    Uses the jsonl saver directly, so there is no overwrite prompt."""
    from visidata import Column

    original = Column.setValue

    def setValue(self, row, value):
        original(self, row, value)
        sheet = getattr(self, "sheet", None)
        source = getattr(sheet, "source", None)
        if sheet is not None and source is not None and str(source).endswith(".jsonl"):
            try:
                vd.save_jsonl(source, sheet)
            except Exception:
                pass

    Column.setValue = setValue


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

    def show(files, view):
        # the same sheet, over the other file: the watch sees another time, and loads it
        from visidata import Path

        for sheet in vd.sheets:
            if str(getattr(sheet, "source", "")) in files.values() and str(sheet.source) != files[view]:
                sheet.source = Path(files[view])
                sheet.name = sheet.source.name.removesuffix(".jsonl")
                sheet.columns.clear()  # it has columns of its own
                sheet.reload()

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
                                show(msg["files"], msg["def"]["view"])
                        except Exception:
                            pass  # one bad message must not end the listening
            except OSError:
                pass
            vd.flagman_hub = None
            time.sleep(1)

    threading.Thread(target=loop, daemon=True).start()


Sheet.addCommand("Shift+Right", "flagman-dictionary",
                 "vd.flagman_open_cell(sheet, cursorRow, cursorCol)",
                 "open the dictionary on this cell")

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
