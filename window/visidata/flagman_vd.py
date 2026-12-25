"""flagman: the table pane's VisiData config (vd --config this FILE nodes.jsonl).

Two things, so the table and the map stay in step through the shared file (the
hub is its one map-writer; docs/structure.md D-pane-view, docs/ui.md
D-table-visidata):

  * flagman_watch   — reload a sheet when its source file changes on disk, so a
                      map edit (the hub rewriting the rows) shows up here;
  * flagman_autosave — save the sheet to its source on every cell edit, so a
                      table edit reaches the map at once (no Ctrl+S) — the hub
                      watches the file and broadcasts. This keeps it within the
                      table pane: no new event, no hub change.

Imports live inside the functions: @VisiData.api rebinds their globals to
VisiData's module, so module-level imports here would not be in scope."""

from visidata import vd, VisiData


@VisiData.api
def flagman_watch(vd):
    """Poll each loaded sheet's source file; reload it when its mtime moves."""
    import os
    import threading
    import time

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
                m = mtime(path)
                key = id(sheet)
                if key in seen and seen[key] != m:
                    try:
                        sheet.reload()  # @asyncthread; safe to trigger from here
                    except Exception:
                        pass
                seen[key] = m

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


vd.flagman_watch()
vd.flagman_autosave()
