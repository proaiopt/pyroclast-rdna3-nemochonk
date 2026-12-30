#!/usr/bin/env python3
"""pyroclast-nemochonk: meet instellingen op deze machine en bewaart de snelste (aangeroepen door pyr-tune.sh, als root).

Werkwijze: begin bij de standaard, wijzig één instelling tegelijk, neem een wijziging alleen over als de score minstens 2%
beter is. Score = schrijven^0,7 x lezen^0,3 (meetkundig). Aan het eind wordt de standaard opnieuw gemeten: is de winnaar dan
niet minstens 1% sneller, dan was het ruis en blijft de standaard. De winnaar moet ook een lange prompt (~100K tokens) en de
beeldtest doorstaan; zo niet, dan krijgt hij 1 GiB VRAM-reserve terug.
"""
import argparse
import json
import math
import statistics
import subprocess
import sys
import time
import urllib.request
import uuid
from pathlib import Path

CHATS = ["Explain to a curious teenager why the sky is blue and sunsets are red, then write a short story about a lighthouse keeper.",
         "Write a complete, well commented Python module with an LRU cache class, a TTL cache class, and unit tests for both.",
         "Leg stap voor stap uit hoe je een moestuin aanlegt in het eerste jaar, met een planning per maand."]


def post(base, body, timeout=1800):
    rq = urllib.request.Request(base + "/v1/chat/completions", json.dumps(body).encode(), {"Content-Type": "application/json"})
    with urllib.request.urlopen(rq, timeout=timeout) as r:
        return json.loads(r.read())


def ask(base, text, n):
    r = post(base, {"messages": [{"role": "user", "content": f"[{uuid.uuid4().hex[:8]}] {text}"}], "max_tokens": n,
                    "temperature": 0, "seed": 1, "reasoning_effort": "low"})
    return r.get("timings") or {}


def long_text(tokens):
    return "\n".join(f"record{i:06d}: alpha beta gamma delta epsilon zeta eta theta." for i in range(tokens // 14)) + "\nSummarize these records in one sentence."


def score(write, read):
    return math.exp(0.7 * math.log(write) + 0.3 * math.log(read))


class Tuner:
    def __init__(self, a):
        self.a, self.env, self.seen = a, Path(a.env), {}

    def write_env(self, s):
        tmp = self.env.with_suffix(".tmp")
        tmp.write_text("# geschreven door pyr-tune: gemeten op deze machine; opnieuw meten: pyr-tune, standaard terug: pyr-tune --reset\n"
                       f"TUNED_MODEL={self.a.model}\nTUNED_RESERVE={s['reserve']}\nTUNED_THREADS={s['threads']}\nTUNED_HUGEPAGES={s['hugepages']}\n")
        tmp.chmod(0o644)
        tmp.replace(self.env)

    def start(self, s):
        """Herstart de service met s; False als hij niet laadt."""
        self.write_env(s)
        subprocess.run(["systemctl", "reset-failed", self.a.service], stderr=subprocess.DEVNULL)
        if subprocess.run(["systemctl", "restart", self.a.service]).returncode:
            return False
        end = time.monotonic() + self.a.timeout
        while time.monotonic() < end:
            time.sleep(2)
            try:
                with urllib.request.urlopen(self.a.url + "/health", timeout=5) as r:
                    if json.loads(r.read()).get("status") == "ok":
                        return True
            except OSError:
                pass
            n = subprocess.run(["systemctl", "show", "-p", "NRestarts", "--value", self.a.service], capture_output=True, text=True).stdout.strip()
            if n.isdigit() and int(n) >= 2:
                return False
        return False

    def measure(self, s, again=False):
        key = json.dumps(s, sort_keys=True)
        if key in self.seen and not again:
            return self.seen[key]
        name = f"reserve {s['reserve'] or 'standaard'}, {s['threads']} threads, hugepages {s['hugepages']}"
        res = 0.0
        if not self.start(s):
            print(f"  {name}: start niet", flush=True)
        else:
            try:
                for c in CHATS:                                    # opwarmen: de engine leert welke experts in VRAM horen
                    ask(self.a.url, c, 200)
                w = [ask(self.a.url, c, 350)["predicted_per_second"] for _ in range(2) for c in CHATS]
                r = [ask(self.a.url, long_text(16000), 8)["prompt_per_second"] for _ in range(2)]
                write, read = statistics.median(w), statistics.median(r)
                res = score(write, read)
                print(f"  {name}: schrijven {write:.1f}, lezen {read:.0f} tok/s", flush=True)
                with open(self.a.log, "a") as f:
                    f.write(json.dumps({"at": int(time.time()), **s, "write": write, "read": read, "writes": w, "reads": r}) + "\n")
            except (OSError, KeyError, ValueError) as e:
                print(f"  {name}: meting mislukte ({type(e).__name__}: {e})", flush=True)
        self.seen[key] = res
        return res

    def healthy(self):
        """Zwaarste geval voor het VRAM: een lange prompt, daarna een beeld."""
        try:
            t = ask(self.a.url, long_text(100000), 64)
            if not t.get("predicted_n"):
                return False
        except (OSError, ValueError) as e:
            print(f"  lange prompt mislukte: {type(e).__name__}: {e}", flush=True)
            return False
        if self.a.pictures == "yes":
            v = subprocess.run([sys.executable, str(Path(__file__).with_name("pyr-vision-test.py")), "--url", self.a.url], capture_output=True, text=True)
            if v.returncode == 1:
                print("  beeldtest mislukte: " + v.stdout.strip()[-200:], flush=True)
                return False
        return True


def main():
    ap = argparse.ArgumentParser()
    for x in ("url", "service", "env", "model", "reserve", "threads", "hugepages", "pictures", "log"):
        ap.add_argument("--" + x, required=True)
    ap.add_argument("--cores", type=int, required=True)
    ap.add_argument("--timeout", type=int, default=1200)
    a = ap.parse_args()
    t = Tuner(a)
    base = {"reserve": "", "threads": str(a.cores), "hugepages": "no"}
    if a.reserve != "auto":
        base["reserve"] = a.reserve
    if a.threads != "auto":
        base["threads"] = a.threads
    if a.hugepages != "auto":
        base["hugepages"] = a.hugepages
    steps = []
    if a.reserve == "auto":
        steps += [("reserve", "3"), ("reserve", "2")]
    if a.threads == "auto":
        steps += [("threads", str(n)) for n in sorted({a.cores - 1, a.cores // 2 if a.cores >= 12 else a.cores - 2}, reverse=True) if n >= 2]
    if a.hugepages == "auto":
        steps.append(("hugepages", "yes"))

    print("  standaard:", flush=True)
    first = top = t.measure(base)
    if not first:
        return 1
    best = dict(base)
    for k, v in steps:
        s = {**best, k: v}
        got = t.measure(s)
        if got > top * 1.02:
            best, top = s, got
    if best != base:
        print("  controle: standaard nog een keer", flush=True)
        again = t.measure(base, again=True)
        if top < max(first, again) * 1.01:
            print("  het verschil was ruis: de standaard blijft", flush=True)
            best = dict(base)
    while True:
        if t.start(best) and t.healthy():
            break
        if best["reserve"] in ("", "4") or a.reserve != "auto":
            if best == base:
                return 1
            print("  de gekozen instelling houdt geen stand: terug naar de standaard", flush=True)
            best = dict(base)
            continue
        best = {**best, "reserve": "3" if best["reserve"] == "2" else ""}
        print(f"  te krap met een lange prompt: reserve wordt {best['reserve'] or 'standaard'}", flush=True)
    gain = (top / first - 1) * 100 if best != base else 0
    print(f"  gekozen: reserve {best['reserve'] or 'standaard (4 GiB)'}, {best['threads']} threads, hugepages {best['hugepages']} "
          f"({gain:+.0f}% t.o.v. de standaard)", flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
