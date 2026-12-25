"""flagman: the table pane's VisiData config (vd --config this FILE nodes.jsonl).

It reloads a sheet when its source file changes on disk, so a map edit — the
hub rewriting the node rows after a `node.move` — shows up here without a key.
Decoupled on purpose: the file is the shared state, the hub is its one writer
(docs/structure.md D-pane-view, docs/ui.md D-table-visidata).

Imports live inside the function: @VisiData.api rebinds its globals to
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


vd.flagman_watch()
