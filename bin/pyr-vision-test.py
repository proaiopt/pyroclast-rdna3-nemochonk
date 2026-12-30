#!/usr/bin/env python3
"""pyroclast-nemochonk: beeldtest. Maakt een PNG van vier gekleurde vlakken, stuurt die naar de server en kijkt of het antwoord
alle vier de kleuren in de goede volgorde noemt. Exit 0 = geslaagd, 1 = fout, 2 = server draait zonder beelden."""
import argparse
import base64
import json
import struct
import sys
import urllib.request
import zlib

QUADS = {"red": (230, 25, 25), "green": (25, 190, 40), "blue": (30, 60, 230), "yellow": (250, 230, 20)}


def png_four_quadrants(size=448):
    half = size // 2
    top = bytes(v for c in (QUADS["red"], QUADS["green"]) for _ in range(half) for v in c)
    bottom = bytes(v for c in (QUADS["blue"], QUADS["yellow"]) for _ in range(half) for v in c)
    raw = b"".join(b"\x00" + (top if y < half else bottom) for y in range(size))

    def chunk(tag, data):
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", size, size, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b""))


def call(path, body=None, timeout=600):
    req = urllib.request.Request(BASE + path, data=None if body is None else json.dumps(body).encode(),
                                 headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return json.loads(r.read().decode())


BASE = ""


def main():
    global BASE
    ap = argparse.ArgumentParser()
    ap.add_argument("--url", default="http://127.0.0.1:8080")
    BASE = ap.parse_args().url.rstrip("/")
    try:
        health = call("/health", timeout=10)
    except Exception as e:  # noqa: BLE001
        print(f"geen antwoord van {BASE}/health: {e}")
        return 1
    if health.get("vision") is False:
        print("de server meldt vision: false (draait zonder vision)")
        return 2
    data_uri = "data:image/png;base64," + base64.b64encode(png_four_quadrants()).decode()
    body = {"messages": [{"role": "user", "content": [
        {"type": "image_url", "image_url": {"url": data_uri}},
        {"type": "text", "text": "The image has four coloured quadrants. Name the colour of the top-left, top-right, bottom-left and "
                                 "bottom-right quadrant, in that order."}]}],
        "max_tokens": 120, "temperature": 0, "reasoning_effort": "none"}
    try:
        out = call("/v1/chat/completions", body)
    except Exception as e:  # noqa: BLE001
        detail = e.read().decode()[:400] if hasattr(e, "read") else ""
        print(f"beeldverzoek mislukte: {e} {detail}")
        return 1
    text = out["choices"][0]["message"].get("content") or ""
    low = text.lower()
    print("antwoord: " + " ".join(text.split())[:300])
    missing = [c for c in QUADS if c not in low]
    if missing:
        print("kleuren niet genoemd: " + ", ".join(missing))
        return 1
    # volgorde: rood vóór groen vóór blauw vóór geel (linksboven, rechtsboven, linksonder, rechtsonder)
    pos = [low.index(c) for c in ("red", "green", "blue", "yellow")]
    if pos != sorted(pos):
        print("alle kleuren genoemd, maar niet in de verwachte volgorde")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
