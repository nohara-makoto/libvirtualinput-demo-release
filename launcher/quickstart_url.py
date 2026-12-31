#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""MWS stream URL builder and static trailing-slash fixture.

Stdlib-only so ``quickstart-verify.py --url-selftest`` and ``--help`` work on
a fresh checkout without the Playwright/Pillow test dependencies.  The verifier
must normalize its own base URL: the first stream cycle used a runner value
ending in ``/`` and produced ``//stream.html``/zero frames.
"""
from __future__ import annotations

import json
import sys


def stream_url(base: str, host_id: str, app_id: str) -> str:
    """Build the MWS stream URL with exactly one slash after the base origin.

    ``base`` may be ``http://host:port`` or ``http://host:port/``; both must
    produce the same ``.../stream.html?...`` URL.  The MWS stream page reads
    these query params.
    """
    base = base.rstrip("/")
    return (f"{base}/stream.html?hostId={host_id}&appId={app_id}"
            f"&dataTransport=websocket&videoSize=custom"
            f"&videoSizeCustom.width=1280&videoSizeCustom.height=720"
            f"&fps=60&bitrate=10000&videoCodec=h264")


def selftest() -> int:
    """Static fixture: trailing slash and no trailing slash must agree."""
    cases = [
        "http://127.0.0.1:18080",
        "http://127.0.0.1:18080/",
        "http://127.0.0.1:18080",
    ]
    ok = True
    for base in cases:
        url = stream_url(base, "1", "2")
        good = url.count("/stream.html?") == 1 and "//stream.html" not in url
        print(json.dumps({"base": base, "url": url, "ok": good}, ensure_ascii=False))
        ok = ok and good
    # The two distinct spellings must produce identical URLs.
    if stream_url(cases[0], "1", "2") != stream_url(cases[1], "1", "2"):
        print(json.dumps({"ok": False, "reason": "slash spellings differ"}, ensure_ascii=False))
        return 2
    return 0 if ok else 2


if __name__ == "__main__":
    raise SystemExit(selftest())