#!/usr/bin/env python3
"""pyroclast-nemochonk: haalt het gekozen NemoChonk-model, de draft-kop en de beeldlezer van Hugging Face.

Hervatbaar. Elk bestand wordt tegen de SHA-256 van Hugging Face gecontroleerd (één keer; daarna telt grootte + tijdstempel).
Schrijft <data-dir>/model-<naam>.env met de paden voor pyr-serve.sh.
"""
import argparse
import hashlib
import json
import os
import re
import sys
import threading
import time
from pathlib import Path

ATOMIC = "AtomicChat/NemoChonk-Nano-95B-A7B-Uncensored-GGUF"
GGML = "ggml-org/NemoChonk-Nano-95B-A7B-Preview-GGUF"
UNSLOTH = "unsloth/NemoChonk-Nano-95B-A7B-Preview-GGUF"
ISTA = "ISTA-DASLab/NemoChonk-Nano-95B-A7B-Preview-GSQ-RCO-GGUF"
MODELS = {   # naam: (repo, patroon van de modelbestanden)
    "origineel": (GGML, r"NemoChonk-Nano-95B-A7B-Preview-MXFP4\.gguf"),
    "uncensored": (ATOMIC, r"NemoChonk-Nano-95B-A7B-Preview-Uncensored-MXFP4_MOE/.*\.gguf"),
    "gsq-iq3s": (ISTA, r"NemoChonk-Nano-95B-A7B-Preview-GSQ-RCO-IQ3_S\.gguf"),
    "gsq-iq2xxs": (ISTA, r"NemoChonk-Nano-95B-A7B-Preview-GSQ-RCO-IQ2_XXS\.gguf"),
}
DRAFT = (UNSLOTH, r"mtp-NemoChonk-Nano-95B-A7B-Preview-Q8_0\.gguf")   # past bij alle bestanden van dit model
EYES = (UNSLOTH, r"mmproj-BF16\.gguf")
GB = 1e9


def log(m):
    print(f"[pyr-model {time.strftime('%H:%M:%S')}] {m}", flush=True)


def die(m):
    print(f"FOUT: {m}", file=sys.stderr, flush=True)
    sys.exit(1)


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for b in iter(lambda: f.read(8 << 20), b""):
            h.update(b)
    return h.hexdigest()


def retry(what, fn, tries=8):
    for i in range(1, tries + 1):
        try:
            return fn()
        except Exception as e:  # noqa: BLE001 - netwerkfouten komen in vele soorten
            if i == tries:
                die(f"{what}: {type(e).__name__}: {e}")
            log(f"{what}: {type(e).__name__}, poging {i}/{tries}")
            time.sleep(min(60, 5 * i))


def shards_ok(names):
    """Alle delen aanwezig? Een los bestand zonder nummer is ook goed."""
    m = [re.search(r"-(\d{5})-of-(\d{5})\.gguf$", n) for n in names]
    if len(names) == 1 and not m[0]:
        return True
    return all(m) and [int(x[1]) for x in m] == list(range(1, int(m[0][2]) + 1))


def fetch(hub, api, repo, pattern, dest, ledger):
    """Downloadt wat bij pattern hoort naar dest en geeft de lokale paden terug."""
    entry = ledger.setdefault(repo + "|" + pattern, {})
    if not entry.get("files"):
        info = retry(f"bestandslijst van {repo}", lambda: api.model_info(repo, files_metadata=True))
        files = {s.rfilename: {"size": s.size, "sha256": s.lfs.sha256 if s.lfs else None}
                 for s in info.siblings if re.fullmatch(pattern, s.rfilename)}
        if not files or not shards_ok(sorted(files)):
            die(f"{repo}: verwachte bestanden niet (compleet) gevonden voor {pattern}: {sorted(files) or 'geen'}")
        entry.update(revision=info.sha, files=files)
    todo = []
    for name, f in entry["files"].items():
        p = dest / name
        if not (p.is_file() and f.get("ok") == [p.stat().st_size, int(p.stat().st_mtime)]):
            todo.append(name)
    need = sum(entry["files"][n]["size"] for n in todo if not (dest / n).is_file())
    dest.mkdir(parents=True, exist_ok=True)
    st = os.statvfs(dest)
    if need and st.f_bavail * st.f_frsize < need + 3 * GB:
        die(f"te weinig ruimte in {dest}: {st.f_bavail * st.f_frsize / GB:.0f} GB vrij, {need / GB + 3:.0f} GB nodig")
    for name in todo:
        f, p = entry["files"][name], dest / name
        for attempt in (1, 2):
            if not p.is_file() or p.stat().st_size != f["size"]:
                log(f"downloaden: {name} ({f['size'] / GB:.1f} GB)")
                stop = threading.Event()

                def beat():
                    while not stop.wait(60):
                        got = sum(x.stat().st_blocks * 512 for x in dest.rglob("*.incomplete"))
                        log(f"  bezig: {got / GB:.1f} van {f['size'] / GB:.1f} GB")
                threading.Thread(target=beat, daemon=True).start()
                try:
                    retry(name, lambda: hub.hf_hub_download(repo, name, revision=entry["revision"], local_dir=str(dest)))
                finally:
                    stop.set()
            if f["sha256"] is None or sha256(p) == f["sha256"]:
                f["ok"] = [p.stat().st_size, int(p.stat().st_mtime)]
                log(f"gecontroleerd: {name}")
                break
            log(f"{name} is beschadigd en wordt opnieuw opgehaald")
            p.unlink()
        else:
            die(f"{name} klopt na twee downloads nog niet met zijn SHA-256")
    return [dest / n for n in sorted(entry["files"])]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--model", required=True, choices=MODELS)
    ap.add_argument("--pictures", required=True, choices=("yes", "no"))
    ap.add_argument("--data-dir", required=True, type=Path)
    a = ap.parse_args()
    import huggingface_hub as hub
    api = hub.HfApi()
    root = a.data_dir / "models"
    ledger_file = a.data_dir / "downloads.json"
    ledger = json.loads(ledger_file.read_text()) if ledger_file.is_file() else {}

    def get(spec, sub):
        try:
            return fetch(hub, api, *spec, root / sub, ledger)
        finally:
            tmp = ledger_file.with_suffix(".tmp")
            tmp.write_text(json.dumps(ledger, indent=1))
            tmp.replace(ledger_file)

    files = get(MODELS[a.model], a.model)
    draft = get(DRAFT, "NemoChonk-MTP")
    eyes = get(EYES, "NemoChonk-eyes") if a.pictures == "yes" else None
    env = {"MODEL_PATH": files[0].parent if len(files) > 1 else files[0], "DRAFT_DIR": draft[0].parent, "EYES_PATH": eyes[0] if eyes else ""}
    out = a.data_dir / f"model-{a.model}.env"
    out.write_text("".join(f"{k}='{v}'\n" for k, v in env.items()))
    log(f"klaar: {out}")


if __name__ == "__main__":
    main()
