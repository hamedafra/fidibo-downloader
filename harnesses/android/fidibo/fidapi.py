#!/usr/bin/env python3
"""Fidibo API probe — hit api.fidibo.com with the device's JWT and dump shapes.

    fidapi.py GET /flex/user/library?offset=0&limit=3&sort=newest
    fidapi.py GET /flex/book/item/<uuid> --out book.json
    fidapi.py POST /flex/... '{"json":...}'

Token: --jwt file (default /tmp/jwt0.txt), or FIDJWT env.
Device headers follow DeviceInfoServiceImpl.toMap from the Flutter app.
"""
import sys, os, json, urllib.request, urllib.error, gzip, io

BASE = os.environ.get("FIDBASE", "https://api.fidibo.com")
UA = "Dalvik/2.1.0 (Linux; U; Android 13; SM-G991B Build/TP1A.220624.014)"

DEVICE_HEADERS = {
    "x-app-name": "fidibo",
    "x-app-package-name": "com.fidibo.app",
    "x-app-version": "2.4.6",
    "x-app-build-number": "246",
    "x-app-build-signature": "",
    "x-app-signature": "",
    "x-debug-mode": "false",
    "x-device-id": "probe",
    "x-device-name": "SM-G991B",
    "x-device-brand-name": "samsung",
    "x-device-brand-model": "SM-G991B",
    "x-device-os": "android",
    "x-device-os-version": "13",
    "x-device-target-platform": "android",
    "Device-Uuid": "bd83a400-f543-11f1-878b-f16a093a8627",
}


def get_token():
    p = os.environ.get("FIDJWT", "/tmp/jwt0.txt")
    with open(p) as f:
        return f.read().strip()


def request(method, path, body=None, token=True):
    url = path if path.startswith("http") else BASE + path
    h = {
        "User-Agent": UA,
        "Accept": "application/json",
        "Content-Type": "application/json",
    }
    h.update(DEVICE_HEADERS)
    if token:
        h["Authorization"] = "Bearer " + get_token()
    data = body.encode() if isinstance(body, str) else body
    req = urllib.request.Request(url, data=data, headers=h, method=method)
    try:
        with urllib.request.urlopen(req, timeout=40) as r:
            raw = r.read()
            if r.headers.get("Content-Encoding") == "gzip":
                raw = gzip.decompress(raw)
            return r.status, raw
    except urllib.error.HTTPError as e:
        raw = e.read()
        return e.code, raw
    except Exception as e:
        return None, str(e).encode()


def shape(o, depth=0, max_depth=3):
    """Compact structural sketch of a JSON value."""
    pad = "  " * depth
    if isinstance(o, dict):
        if depth >= max_depth:
            return "{…%d keys}" % len(o)
        out = []
        for k, v in o.items():
            out.append("%s%s: %s" % (pad, k, shape(v, depth + 1, max_depth)))
        return "\n".join(out)
    if isinstance(o, list):
        if not o:
            return "[]"
        return "[%d] of %s" % (len(o), shape(o[0], depth + 1, max_depth))
    s = json.dumps(o, ensure_ascii=False)
    return s[:60] + ("…" if len(s) > 60 else "")


def main():
    args = sys.argv[1:]
    method = "GET"
    out = None
    body = None
    shape_only = False
    raw_out = None
    if args and args[0] in ("GET", "POST", "PUT", "DELETE"):
        method = args[0]
        args = args[1:]
    rest = []
    i = 0
    while i < len(args):
        a = args[i]
        if a == "--out":
            out = args[i + 1]; i += 2; continue
        if a == "--shape":
            shape_only = True; i += 1; continue
        if a == "--body":
            body = args[i + 1]; i += 2; continue
        if a == "--rawout":
            raw_out = args[i + 1]; i += 2; continue
        rest.append(a); i += 1
    path = rest[0]
    if body is None and len(rest) > 1:
        body = rest[1]
    status, raw = request(method, path, body)
    print("HTTP", status, "bytes", len(raw))
    if out:
        with open(out, "wb") as f:
            f.write(raw)
        print("saved ->", out)
    try:
        o = json.loads(raw)
    except Exception:
        print(raw[:800].decode("utf8", "replace"))
        return
    if raw_out:
        with open(raw_out, "w") as f:
            json.dump(o, f, ensure_ascii=False, indent=1)
        print("pretty ->", raw_out)
    if shape_only:
        print(shape(o))
    else:
        text = json.dumps(o, ensure_ascii=False, indent=1)
        print(text[:4000])
        if len(text) > 4000:
            print("… (%d chars total, --rawout for all)" % len(text))


if __name__ == "__main__":
    main()