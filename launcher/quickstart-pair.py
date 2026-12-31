#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Quick Start pin helper for the CPU demo candidate (review 8207367483).

Performs the normal MWS/Sunshine PIN pairing flow (no paired-info injection,
no manual cert replacement, no TLS verification disable):

  MWS login -> list/add host -> DELETE stale Sunshine pending -> /api/pair
  PIN -> poll the fresh Sunshine pending -> POST /api/pin -> verify MWS
  Paired and /api/apps 200.

The PIN value is not printed (only its length/acceptance).  The Sunshine CA
is the demo main's public certificate (copy it out; the private key stays in
the demo volume).  Python 3 standard library only.
"""
from __future__ import annotations

import argparse
import base64
import http.cookiejar
import json
import ssl
import sys
import time
import urllib.error
import urllib.request


def log(msg: str) -> None:
    print(msg, flush=True)


def parse_json_body(body: bytes):
    """MWS /api/hosts is newline-delimited JSON; accept a single object or
    the first line (the first line carries the host list)."""
    text = body.decode("utf-8", "replace")
    try:
        return json.loads(text)
    except Exception:
        pass
    for line in text.splitlines():
        line = line.strip()
        if not line:
            continue
        try:
            return json.loads(line)
        except Exception:
            continue
    return None


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--mws", default="http://127.0.0.1:18080")
    parser.add_argument("--sun", default="https://localhost:47990")
    parser.add_argument("--sun-ca", required=True, help="demo main public cert (copy of /tmp/state/cert)")
    parser.add_argument("--host-name", default="quickstart-main")
    parser.add_argument("--host-address", default="127.0.0.1")
    parser.add_argument("--host-port", type=int, default=47989)
    parser.add_argument("--user", default="demo")
    parser.add_argument("--password", default="demo")
    parser.add_argument("--timeout", type=float, default=45.0)
    args = parser.parse_args()

    sun_ctx = ssl.create_default_context(cafile=args.sun_ca)
    mws_base = args.mws.rstrip("/")
    sun_base = args.sun.rstrip("/")
    sun_auth = base64.b64encode(f"{args.user}:{args.password}".encode()).decode()

    mws_opener = urllib.request.build_opener(
        urllib.request.HTTPCookieProcessor(http.cookiejar.CookieJar()))

    def mws_request(path: str, data: bytes | None = None, timeout: float = 15.0):
        headers = {"Accept": "application/json"}
        if data is not None:
            headers["Content-Type"] = "application/json"
        request = urllib.request.Request(mws_base + path, data=data, headers=headers,
                                        method="POST" if data is not None else "GET")
        try:
            with mws_opener.open(request, timeout=timeout) as response:
                return response.status, response.read()
        except urllib.error.HTTPError as exc:
            return exc.code, exc.read()

    def sun_request(path: str, data: bytes | None = None, method: str | None = None):
        headers = {"Authorization": f"Basic {sun_auth}", "Accept": "application/json"}
        if data is not None:
            headers["Content-Type"] = "application/json"
        request = urllib.request.Request(sun_base + path, data=data, headers=headers,
                                        method=method or ("POST" if data is not None else "GET"))
        try:
            with urllib.request.urlopen(request, context=sun_ctx, timeout=15) as response:
                return response.status, response.read()
        except urllib.error.HTTPError as exc:
            return exc.code, exc.read()

    # MWS login (first login creates the admin in the fresh volume).
    status, body = mws_request("/api/login",
                              json.dumps({"name": args.user, "password": args.password}).encode(),
                              timeout=10)
    if status != 200:
        log(f"ERROR: MWS login failed: HTTP {status}: {body[:300]!r}")
        return 1
    log("MWS login: OK")

    # Reuse an existing host with the same address/port, otherwise add it.
    status, body = mws_request("/api/hosts", timeout=10)
    if status != 200:
        log(f"ERROR: MWS /api/hosts failed: HTTP {status}: {body[:300]!r}")
        return 1
    payload = parse_json_body(body)
    if not isinstance(payload, dict):
        log(f"ERROR: MWS /api/hosts non-JSON: {body[:300]!r}")
        return 1
    hosts = payload.get("hosts", [])
    host = next((h for h in hosts
                 if str(h.get("address")) == args.host_address
                 and int(h.get("http_port", h.get("port", 0))) == args.host_port), None)
    if host is None:
        status, body = mws_request("/api/host",
                                  json.dumps({"name": args.host_name, "address": args.host_address,
                                              "port": args.host_port}).encode(), timeout=10)
        if status not in (200, 201):
            log(f"ERROR: MWS host add failed: HTTP {status}: {body[:500]!r}")
            return 1
        try:
            payload = json.loads(body)
        except Exception:
            log(f"ERROR: MWS host add non-JSON: {body[:500]!r}")
            return 1
        host = payload.get("host", payload)
    host_id = host.get("host_id")
    if not host_id:
        log("ERROR: MWS host_id not found")
        return 1
    log(f"MWS host: id={host_id} address={args.host_address}:{args.host_port} paired={host.get('paired')}")

    # Remove stale pending pairings (normal cleanup; not paired-info injection).
    status, body = sun_request("/api/pin")
    stale = []
    if status == 200:
        try:
            stale = json.loads(body).get("pairings", [])
        except Exception:
            stale = []
    for item in stale:
        sid = item.get("id")
        if sid:
            sun_request("/api/pin", json.dumps({"pairing_id": sid}).encode(), method="DELETE")
    log(f"Sunshine stale pending pairings removed: {len(stale)}")

    # Start the MWS pairing and read the PIN from the streamed response.
    # The PIN value is not printed.
    pin = None
    pair_response = None
    try:
        request = urllib.request.Request(
            mws_base + "/api/pair", data=json.dumps({"host_id": host_id}).encode(),
            headers={"Content-Type": "application/json", "Accept": "application/json"},
            method="POST")
        # Keep the MWS /api/pair stream open after reading the PIN: closing
        # it before the Sunshine /api/pin POST can abort the MWS side of the
        # pairing (the previous helper version did this and left NotPaired).
        pair_response = mws_opener.open(request, timeout=10)
        for raw in pair_response:
            line = raw.decode("utf-8", "replace").strip()
            if not line:
                continue
            try:
                message = json.loads(line)
            except Exception:
                continue
            if isinstance(message, dict) and "Pin" in message:
                pin = str(message["Pin"])
                break
    except Exception as exc:
        log(f"ERROR: MWS PIN stream failed: {exc}")
        return 1
    if not pin:
        log("ERROR: MWS PIN not found")
        return 1
    log(f"MWS PIN: received length={len(pin)}")

    # Poll for the fresh pending pairing, then submit the MWS PIN.
    pairing = None
    deadline = time.time() + args.timeout
    while time.time() < deadline:
        status, body = sun_request("/api/pin")
        if status == 200:
            try:
                pairings = json.loads(body).get("pairings", [])
            except Exception:
                pairings = []
            if pairings:
                pairing = pairings[-1]
                break
        time.sleep(0.5)
    if pairing is None:
        log("ERROR: no Sunshine pending pairing appeared")
        return 1
    pairing_id = pairing.get("id")
    pairing_name = pairing.get("name") or args.host_name
    log(f"Sunshine pending pairing: id={pairing_id} name={pairing_name}")
    status, body = sun_request("/api/pin",
                              json.dumps({"pairing_id": pairing_id, "pin": pin,
                                          "name": pairing_name}).encode())
    if status != 200 or '"status":true' not in body.decode("utf-8", "replace"):
        log(f"ERROR: Sunshine /api/pin rejected: HTTP {status}: {body[:500]!r}")
        return 1
    log("Sunshine /api/pin: accepted")

    # Verify MWS Paired and apps.
    deadline = time.time() + args.timeout
    paired = False
    while time.time() < deadline:
        status, body = mws_request("/api/hosts", timeout=10)
        if status == 200:
            payload = parse_json_body(body)
            hosts = payload.get("hosts", []) if isinstance(payload, dict) else []
            host = next((h for h in hosts if int(h.get("host_id", -1)) == int(host_id)), None)
            if host and host.get("paired") == "Paired":
                paired = True
                break
        time.sleep(0.5)
    if pair_response is not None:
        try:
            pair_response.close()
        except Exception:
            pass
        pair_response = None
    if not paired:
        log("ERROR: MWS host did not become Paired (check that the MWS /api/pair stream stayed open through the Sunshine POST)")
        return 1
    status, body = mws_request(f"/api/apps?host_id={host_id}", timeout=10)
    if status != 200:
        log(f"ERROR: MWS /api/apps failed: HTTP {status}: {body[:300]!r}")
        return 1
    payload = parse_json_body(body)
    if not isinstance(payload, dict):
        log(f"ERROR: MWS /api/apps non-JSON: {body[:300]!r}")
        return 1
    apps = payload.get("apps", [])
    if not apps:
        log("ERROR: MWS /api/apps returned no apps")
        return 1
    app = apps[0]
    log("MWS host: paired=Paired")
    log(f"MWS apps: {len(apps)} (first app_id={app.get('app_id')} title={app.get('title')!r})")
    log("QUICKSTART PAIR: PASS")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except KeyboardInterrupt:
        sys.exit(130)