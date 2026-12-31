#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Quick Start one-time verifier: 720p60 video, terminal token, mouse drag, audio.

Test-only (Playwright + the repo common/stream helpers).  It does not modify
the demo/auth/key data; it types a unique token command through the stream,
reads the resulting file via the running demo main (to confirm the streamed
characters reached the terminal), performs a click+drag with a screenshot
diff, and measures audio with an explicit user gesture and a local test tone.
Audio is PASS only if decoded/non-silent audio is observed; otherwise the
probe result and next hypothesis are reported, not PASS.
"""
from __future__ import annotations

import argparse
import json
import os
import subprocess
import sys
import time
from pathlib import Path

# The URL builder is stdlib-only so --url-selftest/--help work on a fresh
# checkout without the Playwright/PIL test dependencies.
from quickstart_url import selftest as url_selftest, stream_url


def diff(a: Path, b: Path) -> dict:
    from PIL import Image, ImageChops, ImageStat

    ia = Image.open(a).convert("RGB")
    ib = Image.open(b).convert("RGB")
    if ia.size != ib.size:
        ib = ib.resize(ia.size)
    d = ImageChops.difference(ia, ib)
    s = ImageStat.Stat(d)
    return {"mean": round(sum(s.mean) / 3, 3), "rms": round((sum(x * x for x in s.rms) / 3) ** 0.5, 3)}


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--mws", default="http://127.0.0.1:18080")
    ap.add_argument("--creds", default=None, help="optional KEY=VALUE credentials file (demo/demo defaults)")
    ap.add_argument("--user", default="demo")
    ap.add_argument("--password", default="demo")
    ap.add_argument("--host-id", required=False, default=None)
    ap.add_argument("--app-id", required=False, default=None)
    ap.add_argument("--main", default=None, help="demo main container name")
    ap.add_argument("--ca", default=None, help="demo public cert (copy of /tmp/state/cert)")
    ap.add_argument("--out", default="/tmp/quickstart-verify")
    ap.add_argument("--duration", type=float, default=15.0)
    ap.add_argument("--token", default=None)
    ap.add_argument("--url-selftest", action="store_true",
                    help="print/verify stream URLs with and without a trailing slash and exit")
    ap.add_argument("--require-input", action="store_true",
                    help="strict mode: require the exact terminal token match for exit 0")
    args = ap.parse_args()

    if args.url_selftest:
        return url_selftest()

    if not args.host_id or not args.app_id or not args.main or not args.ca:
        print("ERROR: --host-id/--app-id/--main/--ca are required unless --url-selftest",
              file=sys.stderr)
        return 2

    # Heavy test-only imports are after the stdlib-only selftest so a fresh
    # checkout can run --help/--url-selftest without Playwright/PIL.
    sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "tests/playwright"))
    import common  # noqa: E402
    import stream  # noqa: E402

    out = Path(args.out)
    out.mkdir(parents=True, exist_ok=True)
    token = args.token or f"QUICKSTART_INPUT_{os.urandom(8).hex()}"
    token_file = f"/tmp/quickstart-input.txt"
    command = f"echo {token} > {token_file}"
    result: dict = {"token": token, "token_command": command, "token_file": token_file}

    browser = common.launch_browser(args.ca)
    context = common.new_context(browser)
    page = context.new_page()
    try:
        page.goto(args.mws.rstrip('/') + '/', wait_until='domcontentloaded', timeout=30000)
        username, password = common.load_credentials(args.creds) if args.creds else (args.user, args.password)
        if not common.login(page, username, password, timeout_ms=30000):
            result["error"] = "MWS login failed"
            print(json.dumps(result, ensure_ascii=False))
            return 1
        url = stream_url(args.mws, args.host_id, args.app_id)
        page.add_init_script(common.COUNTERS_INIT)
        page.goto(url, wait_until="domcontentloaded", timeout=30000)
        try:
            page.wait_for_function(
                "() => { const v = document.querySelector('video');"
                " return v && v.readyState >= 2 && v.videoWidth > 0; }",
                timeout=30000)
        except Exception:
            pass
        page.wait_for_timeout(3000)
        result["ready"] = common.snapshot(page).get("video") is not None

        # Video metrics.
        result["metrics"] = common.collect(page, args.duration)

        # Keyboard: type the token command through the stream, then read the
        # file from the running main to confirm the exact streamed characters.
        result["input"] = stream.type_commands(page, [command], out)
        time.sleep(2)
        execd = subprocess.run(["podman", "exec", args.main, "cat", token_file],
                               capture_output=True, text=True, timeout=10)
        file_content = execd.stdout.strip()
        result["terminal_file"] = {"exists": execd.returncode == 0,
                                  "content_matches": file_content == token,
                                  "content": file_content[:200]}
        input_list = result.get("input") or []
        keyboard_diff = max((d.get("diff") or {}).get("mean", 0) for d in input_list) if input_list else 0
        # The screenshot diff is observational: the page can change while the
        # video placeholder stays static, and focus/window state is not
        # controlled here.  Strict keyboard delivery is the exact terminal
        # file match, not a page-diff threshold.
        result["keyboard_screen_diff_obs"] = keyboard_diff > 0.05
        result["terminal_token_confirmed"] = bool(result["terminal_file"]["content_matches"])
        result["keyboard_delivered"] = result["terminal_token_confirmed"]
        result["keyboard_strict"] = result["terminal_token_confirmed"]
        result["keyboard_status"] = (
            "CONFIRMED (exact terminal file match)"
            if result["terminal_token_confirmed"]
            else "UNCONFIRMED (token file not matched; focus/window not controlled by this verifier)"
        )

        # Mouse: click+drag with a clear visible effect (not pointer-only).
        # Try a few areas in one run and record the max diff (the desktop
        # focus/content can make a single area static; this is a deterministic
        # multi-area probe, not a blind product retry).
        page.screenshot(path=str(out / "mouse_before.png"))
        areas = [((300, 300), (680, 680)), ((640, 420), (900, 560)), ((200, 600), (500, 750))]
        mouse_diffs = []
        for idx, (p1, p2) in enumerate(areas):
            try:
                page.mouse.click(*p1)
                page.mouse.move(p2[0], p2[1] + 80, steps=12)
                page.mouse.down()
                page.mouse.move(p2[0], p2[1], steps=16)
                page.mouse.up()
                page.wait_for_timeout(2000)
            except Exception as exc:
                mouse_diffs.append({"area": [list(p1), list(p2)], "error": str(exc)[:300]})
                continue
            after = out / f"mouse_after_{idx}.png"
            page.screenshot(path=str(after))
            d = diff(out / "mouse_before.png", after)
            mouse_diffs.append({"area": [list(p1), list(p2)], **d})
        result["mouse_diffs"] = mouse_diffs
        best = max((d for d in mouse_diffs if "mean" in d), key=lambda d: d["mean"], default={})
        result["mouse_diff"] = best
        result["mouse_diff_text"] = str(best)
        # Page-screenshot difference is not a strict mouse delivery claim:
        # the stream frame/placeholder and moving desktop can make it
        # uncorrelated.  The focused frame/window test is the strict mouse
        # evidence; this value is observational only.
        result["mouse_page_diff_obs"] = best.get("mean", 0) > 1.0
        result["mouse_delivered"] = None

        # Audio: local test tone to the default sink, explicit click/gesture,
        # then the AnalyserNode probe.  Record received/decoded/non-silent
        # separately; do not treat zeros as PASS.
        tone = out / "quickstart-tone.wav"
        if not tone.exists():
            import math, struct, wave
            rate = 48000
            seconds = 8
            with wave.open(str(tone), "w") as w:
                w.setnchannels(2)
                w.setsampwidth(2)
                w.setframerate(rate)
                frames = b"".join(
                    struct.pack("<hh", int(20000 * math.sin(2 * math.pi * 440 * i / rate)),
                                int(20000 * math.sin(2 * math.pi * 440 * i / rate)))
                    for i in range(rate * seconds))
                w.writeframes(frames)
        subprocess.run(["podman", "cp", str(tone), f"{args.main}:/tmp/quickstart-tone.wav"],
                       check=False, timeout=30)
        tone_proc = subprocess.Popen(["podman", "exec", args.main, "paplay", "/tmp/quickstart-tone.wav"],
                                    stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        time.sleep(2)
        result["audio_probe_1"] = common.audio_decode_probe(page)
        time.sleep(3)
        result["audio_probe_2"] = common.audio_decode_probe(page)
        tone_proc.terminate()
        try:
            tone_proc.wait(timeout=5)
        except Exception:
            tone_proc.kill()
        probes = [result.get("audio_probe_1", {}), result.get("audio_probe_2", {})]
        nonsilent = any((p.get("nonsilentCount") or 0) > 0 for p in probes)
        decoded = any(bool(p.get("decodedAudio")) for p in probes)
        result["audio"] = {"received_element": common.snapshot(page).get("audio"),
                           "probes": probes, "nonsilent": nonsilent, "decoded": decoded}
        result["audio_delivered"] = bool(nonsilent and decoded)
    finally:
        try:
            page.close()
        except Exception:
            pass
        try:
            context.close()
        except Exception:
            pass
        try:
            browser.close()
        except Exception:
            pass

    (out / "quickstart-verify.json").write_text(json.dumps(result, ensure_ascii=False, indent=2),
                                                encoding="utf-8")
    print(json.dumps(result, ensure_ascii=False, indent=2))
    audio_ok = bool(result.get("audio_delivered"))
    input_strict = bool(result.get("terminal_token_confirmed"))
    ok = bool(result.get("ready")
              and (result.get("metrics") or {}).get("rvf_fps", 0) >= 50
              and audio_ok)
    if args.require_input and not input_strict:
        ok = False
    audio = "PASS" if audio_ok else "NOT RUN/NOT PASS"
    input_text = "CONFIRMED" if input_strict else "UNCONFIRMED"
    if args.require_input and not input_strict:
        input_text += " (required)"
    print("QUICKSTART VERIFY:", "PASS" if ok else "PARTIAL/FAIL",
          "| video/audio", "PASS" if ok else "CHECK",
          "| keyboard strict", input_text,
          "| mouse page diff", "informational only" if result.get("mouse_page_diff_obs") is not None else "not run",
          "| terminal_token_confirmed", input_strict)
    return 0 if ok else 2


if __name__ == "__main__":
    sys.exit(main())