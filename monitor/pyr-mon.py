#!/usr/bin/env python3
"""pyroclast-nemochonk: de terminalmonitor van Strata (strata-monitor.pyz, MIT), aangesloten op Pyroclast.

Een klein hulpservertje vertaalt de tellers van Pyroclast en de sensoren naar het formaat dat de monitor van Strata leest.

  pyr-mon.py                        in de container: monitor in deze terminal (stoppen met q)
  pyr-mon.py --serve                in de container, als service: geeft de meetgegevens door op poort 8081 (alleen lezen)
  pyr-mon.py --connect http://IP:8081   op een andere computer (Windows: pyr-mon.bat): monitor van die container
"""
import glob
import json
import os
import re
import sys
import threading
import time
import urllib.error
import urllib.request
from collections import deque
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

HERE = Path(__file__).resolve().parent
CONF = os.environ.get("PYR_CONF", "/etc/pyroclast-nemochonk/pyr.conf")


def conf(key, default):
    try:
        for line in Path(CONF).read_text().splitlines():
            if line.startswith(key + "="):
                words = line[len(key) + 1:].split("#")[0].split()
                return words[0].strip("\"'") if words else default
    except OSError:
        pass
    return default


_host = conf("HOST", "0.0.0.0")
if _host in ("0.0.0.0", "::", ""):
    _host = "127.0.0.1"
ENGINE = os.environ.get("ENGINE_URL") or f"http://{_host}:{conf('PORT', '8080')}"
KEY = conf("API_KEY", "")
HISTORY = ("tok_s", "gpu_util", "gpu_mem_used", "gpu_temp", "gpu_power", "cpu", "disk_read_mb")


def get(path):
    rq = urllib.request.Request(ENGINE + path, headers={"Authorization": "Bearer " + KEY} if KEY else {})
    try:
        with urllib.request.urlopen(rq, timeout=1) as r:
            return json.loads(r.read())
    except urllib.error.HTTPError as e:     # /health geeft 503 zolang het model laadt
        try:
            return json.loads(e.read())
        except (OSError, ValueError):
            return None
    except (urllib.error.URLError, OSError, ValueError):
        return None


def num(path, scale=1.0):
    try:
        return int(Path(path).read_text()) * scale
    except (OSError, ValueError):
        return None


def text(path):
    try:
        return Path(path).read_text().strip()
    except OSError:
        return ""


def card():
    """De AMD-kaart met het meeste VRAM (niet de ingebouwde graphics van een processor)."""
    found = [d for d in sorted(glob.glob("/sys/class/drm/card[0-9]*/device")) if text(d + "/vendor") == "0x1002"]
    return max(found, key=lambda d: num(d + "/mem_info_vram_total") or 0, default=None)


def gpu():
    d = card()
    if not d:
        return {}
    h = (glob.glob(d + "/hwmon/hwmon*") or [""])[0]
    temps = {text(f): num(f.replace("_label", "_input"), 0.001) for f in glob.glob(h + "/temp*_label")}
    gens = {"2.5": 1, "5.0": 2, "8.0": 3, "16.0": 4, "32.0": 5}
    width = text(d + "/current_link_width")
    return {"util": num(d + "/gpu_busy_percent"), "mem_used": num(d + "/mem_info_vram_used"),
            "mem_total": num(d + "/mem_info_vram_total"), "temp": temps.get("junction") or temps.get("edge"),
            "power": num(h + "/power1_average", 1e-6) or num(h + "/power1_input", 1e-6),
            "power_limit": num(h + "/power1_cap", 1e-6),
            "pcie_gen": gens.get((text(d + "/current_link_speed").split() or [""])[0]),
            "pcie_width": int(width) if width.isdigit() else None}


def ram():
    try:
        m = {k: int(v.split()[0]) * 1024 for k, v in (l.split(":", 1) for l in Path("/proc/meminfo").read_text().splitlines())}
        return {"used": m["MemTotal"] - m["MemAvailable"], "total": m["MemTotal"]}
    except (OSError, ValueError, KeyError, IndexError):
        return {}


def disk_bytes():
    """(gelezen, geschreven) bytes van deze container sinds de start; None als het systeem het niet bijhoudt."""
    stat = text("/sys/fs/cgroup/io.stat")
    if stat:
        pairs = [w.split("=") for w in stat.split() if "=" in w]
        return tuple(sum(int(v) for k, v in pairs if k == key) for key in ("rbytes", "wbytes"))
    whole = [f for f in (line.split() for line in text("/proc/diskstats").splitlines())
             if len(f) > 9 and re.fullmatch(r"sd[a-z]+|vd[a-z]+|nvme\d+n\d+", f[2])]
    return (sum(int(f[5]) for f in whole) * 512, sum(int(f[9]) for f in whole) * 512) if whole else None


class Adapter:
    """Meet elke seconde en maakt er de twee antwoorden van die de monitor van Strata vraagt."""

    def __init__(self):
        self.started = time.time()
        self.recent = deque(maxlen=50)
        self.history = {k: deque(maxlen=60) for k in HISTORY}
        self.last = None
        self.prev = None          # (tijd, geschreven tokens)
        self.cpu_prev = None
        self.disk_prev = None     # (tijd, gelezen, geschreven)
        self.prefill = None       # laatste leessnelheid: blijft staan tot de volgende
        self.totals = {"since": self.started, "requests": 0, "prompt_tokens": 0, "output_tokens": 0}
        self.telemetry = self.metrics = None

    def cpu(self):
        try:
            v = [int(x) for x in Path("/proc/stat").read_text().split("\n", 1)[0].split()[1:9]]
        except (OSError, ValueError):
            return None
        total, idle = sum(v), v[3] + v[4]
        prev, self.cpu_prev = self.cpu_prev, (total, idle)
        if not prev or total <= prev[0]:
            return None
        return round(100 * (1 - (idle - prev[1]) / (total - prev[0])), 1)

    def disk(self, now):
        """MB/s gelezen en geschreven sinds de vorige meting."""
        b = disk_bytes()
        prev, self.disk_prev = self.disk_prev, (now, *b) if b else None
        if not b or not prev or now <= prev[0]:
            return None, None
        return tuple(round(max(0, b[i] - prev[i + 1]) / (now - prev[0]) / 1e6, 1) for i in (0, 1))

    def add(self, t, now):
        prompt = (t.get("prompt_n") or 0) + (t.get("cache_n") or 0)
        ms = (t.get("prompt_ms") or 0) + (t.get("predicted_ms") or 0)
        self.totals["requests"] += 1
        self.totals["prompt_tokens"] += prompt
        self.totals["output_tokens"] += t.get("predicted_n") or 0
        if t.get("prompt_n", 0) >= 64:
            self.prefill = t.get("prompt_per_second")
        self.recent.appendleft({"id": str(self.totals["requests"]), "time": now, "duration_s": ms / 1000, "finish": "stop",
                                "prompt_tokens": prompt, "reused": t.get("cache_n"), "output_tokens": t.get("predicted_n"),
                                "prompt_ms": t.get("prompt_ms"), "decode_ms": t.get("predicted_ms")})

    def sample(self):
        health, stats, now = get("/health"), get("/stats"), time.time()
        if not health:            # server weg: de monitor toont dan DISCONNECTED
            self.telemetry = self.metrics = None
            self.prev = self.last = None
            return
        ready = health.get("status") == "ok"
        stats = stats if stats and "tokens_total" in stats else {}
        write, prompt, slots = None, stats.get("prompt"), []
        if stats:
            tokens = stats["tokens_total"]
            if self.prev and tokens > self.prev[1] and now > self.prev[0]:
                write = (tokens - self.prev[1]) / (now - self.prev[0])
            self.prev = (now, tokens)
            last = stats.get("last")
            # het antwoord van voor de start van de monitor heeft geen bekende tijd: niet in de lijst
            if self.last is not None and last and last != self.last:
                self.add(last, now)
            self.last = last or {}
            if prompt and prompt[3] > 0 and prompt[0] > prompt[2]:
                self.prefill = (prompt[0] - prompt[2]) / prompt[3] * 1000
            agents = stats.get("agents") or []
            if agents:
                for a in agents:
                    doing = "reading" if a["state"].startswith("read") else "idle" if a["state"] == "idle" else "decoding"
                    slots.append({"slot": a["slot"], "state": doing, "prompt_tokens": a["prompt"], "prompt_read": a["read"],
                                  "generated": a["written"], "held_tokens": a["read"] + a["written"]})
            else:
                doing = "reading" if prompt else "decoding" if stats.get("active") else "idle"
                held = prompt[0] if prompt else sum(self.last.get(k) or 0 for k in ("cache_n", "prompt_n", "predicted_n"))
                slots = [{"slot": 0, "state": doing, "prompt_tokens": prompt[1] if prompt else None,
                          "prompt_read": prompt[0] if prompt else None, "held_tokens": held or None,
                          "tok_s": write if doing == "decoding" else None}]
        busy = [s for s in slots if s["state"] != "idle"]
        queued = stats.get("queued")
        state = "reading" if prompt else "generating" if busy else "idle"
        g, mem, load = gpu(), ram(), self.cpu()
        read_mb, write_mb = self.disk(now)
        for k, v in zip(HISTORY, (write or 0, g.get("util"), g.get("mem_used"), g.get("temp"), g.get("power"), load, read_mb)):
            self.history[k].append(v)
        name = health.get("model")
        server = f"Pyroclast {health.get('version')}"
        requests = [{"id": f"slot-{s['slot']}", "state": s["state"], "slot": s["slot"], "prompt_tokens": s.get("prompt_tokens"),
                     "prompt_read": s.get("prompt_read"), "generated": s.get("generated")} for s in busy]
        self.telemetry = {
            "schema_version": 1, "source": "pyroclast", "sampled_at": now,
            "instance": {"id": f"pyroclast-{int(self.started)}", "boot_time": self.started, "server": server,
                         "state": "ready" if ready else None},
            "model": {"id": name, "loaded": ready, "context": health.get("max_ctx")},
            "work": {"slots_effective": len(slots) or None, "active": len(busy), "queued": queued, "slots": slots, "requests": requests},
            "rates": {"answer_tok_s": write, "answer_window_s": 1.0 if write else None, "prefill_tok_s": self.prefill,
                      "output_tokens_server_counter": stats.get("tokens_total")},
            "devices": [{"index": 0, "name": "RX 7900 XTX", **g}] if g else [], "ram": mem,
            "recent": list(self.recent), "totals": self.totals}
        first = busy[0] if busy else {}
        self.metrics = {
            "time": now,
            "live": {"state": state, "queued": queued, "prompt_read": prompt[0] if prompt else None,
                     "prompt_total": prompt[1] if prompt else None, "generated": first.get("generated"),
                     "prompt_tokens": first.get("prompt_tokens"), "tok_s": write, "prefill_tok_s_mean": self.prefill},
            "engine": {"model": name, "max_context": health.get("max_ctx"), "expert_slots": health.get("vram_experts"),
                       "experts": health.get("total_experts"), "error": None if ready else "model wordt geladen"},
            "hardware": {"gpu_util": g.get("util"), "gpu_mem_used": g.get("mem_used"), "gpu_mem_total": g.get("mem_total"),
                         "gpu_temp": g.get("temp"), "gpu_power": g.get("power"), "gpu_power_limit": g.get("power_limit"),
                         "gpu_pcie_gen": g.get("pcie_gen"), "gpu_pcie_width": g.get("pcie_width"), "cpu_pct": load,
                         "disk_read_mb": read_mb, "disk_write_mb": write_mb,
                         "ram_used": mem.get("used"), "ram_total": mem.get("total")},
            "hardware_static": {"gpu_name": "AMD Radeon RX 7900 XTX", "gpu_count": 1, "threads": os.cpu_count()},
            "history": {k: list(v) for k, v in self.history.items()},
            "requests": list(self.recent)}

    def run(self):
        while True:
            try:
                self.sample()
            except Exception:     # noqa: BLE001 - een vreemd antwoord mag de monitor niet stilleggen
                self.telemetry = self.metrics = None
            time.sleep(1)


FILES = ("pyr-mon.bat", "pyr-mon.py", "strata-monitor.pyz")    # wat een andere computer mag ophalen


def listen(address, answer):
    """HTTP-servertje dat alleen de twee vragen van de monitor beantwoordt; answer(pad) geeft de bytes of None."""

    class Handler(BaseHTTPRequestHandler):
        def do_GET(self):
            if self.path.lstrip("/") in FILES:
                self.send_file(self.path.lstrip("/"))
                return
            known = self.path in ("/v1/telemetry", "/metrics")
            body = answer(self.path) if known else None
            if body is None:
                self.send_error(503 if known else 404)
                return
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def send_file(self, name):
            try:
                body = (HERE / name).read_bytes()
            except OSError:
                self.send_error(404)
                return
            host = self.headers.get("Host", "").rsplit(":", 1)[0]
            if name == "pyr-mon.bat" and re.fullmatch(r"[A-Za-z0-9.-]+", host):
                body = body.replace(b'set "STD="', f'set "STD={host}"'.encode())     # het adres staat er dan al in
            self.send_response(200)
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Content-Disposition", f'attachment; filename="{name}"')
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, *args):
            pass

    return ThreadingHTTPServer(address, Handler)


def measured():
    """Begint elke seconde te meten en geeft answer(pad) terug."""
    adapter = Adapter()
    adapter.sample()
    threading.Thread(target=adapter.run, daemon=True).start()

    def answer(path):
        data = adapter.telemetry if path == "/v1/telemetry" else adapter.metrics
        return None if data is None else json.dumps(data).encode()

    return answer


def forwarded(remote):
    """answer(pad) dat de meetgegevens van de container ophaalt. De monitor van Strata praat zonder HTTPS alleen met
    127.0.0.1; daarom loopt het via deze computer."""
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))

    def answer(path):
        try:
            with opener.open(remote + path, timeout=2) as r:
                return r.read()
        except (urllib.error.URLError, OSError, ValueError):
            return None

    return answer


def main():
    args = sys.argv[1:]
    if args[:1] == ["--serve"]:
        port = int(os.environ.get("PYR_MON_PORT", "8081"))
        print(f"meetgegevens op poort {port} (engine: {ENGINE})", flush=True)
        listen(("0.0.0.0", port), measured()).serve_forever()
        return 0
    if args[:1] == ["--connect"] and len(args) > 1:
        answer, args = forwarded(args[1].rstrip("/")), args[2:]
    else:
        answer = measured()
    for k in ("http_proxy", "https_proxy", "HTTP_PROXY", "HTTPS_PROXY"):
        os.environ.pop(k, None)
    server = listen(("127.0.0.1", 0), answer)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    sys.dont_write_bytecode = True
    sys.path.insert(0, str(HERE / "strata-monitor.pyz"))
    from strata_cli.monitor_commands import main as monitor
    return monitor(["monitor", "--url", f"http://127.0.0.1:{server.server_address[1]}", *args])


if __name__ == "__main__":
    sys.exit(main())
