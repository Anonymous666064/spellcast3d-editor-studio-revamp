"""The types a tool's web page is served with, whatever this PC's registry says. STDLIB ONLY: it runs inside the
tool venvs, which never have the hub package.

Python's mimetypes reads Windows' registry at its start (HKEY_CLASSES_ROOT\\.js, "Content Type"), and another
program may have written text/plain there. A server that asks mimetypes then hands the page's scripts out as plain
text; browsers refuse to run a module script that is not typed as JavaScript, and the page stays empty with nothing
in any log. A tool whose server is not Spellcast3D's own (Instant Meshes' viewer) is set right for its whole process:
set_web_types() before it serves its first file. The hub types its own files itself (server.py MEDIA_TYPES).
"""

from __future__ import annotations

import mimetypes

WEB_TYPES = {".js": "text/javascript", ".mjs": "text/javascript", ".css": "text/css", ".html": "text/html",
             ".json": "application/json", ".svg": "image/svg+xml", ".wasm": "application/wasm",
             ".png": "image/png", ".jpg": "image/jpeg", ".jpeg": "image/jpeg", ".webp": "image/webp"}


def set_web_types() -> None:
    """What this process answers for a web page's files from now on (over the registry's entries)."""
    for suffix, media in WEB_TYPES.items():
        mimetypes.add_type(media, suffix)
