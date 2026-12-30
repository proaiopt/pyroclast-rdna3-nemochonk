#!/usr/bin/env bash
# pyroclast-nemochonk: gedeelde functies. Wordt ge-"source"d door de andere pyr-* scripts.
set -o pipefail

PYR_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck disable=SC1091
. "$PYR_DIR/variant.env"
PYR_CONF="${PYR_CONF:-/etc/$PYR_NAME/pyr.conf}"

# --- standaardwaarden (overschreven door pyr.conf) ---
SRC_DIR=/opt/ai/Pyroclast                 # clone van upstream
BIN_ROOT=/opt/ai/pyroclast-bin            # één map per gebouwde commit, 'current' wijst naar de actieve
DATA_DIR=/opt/ai/Pyroclast-data           # modellen
VENV=/opt/ai/pyroclast-venv               # alleen voor de modeldownload
SERVICE_USER=pyroclast
PYRO_URL=$UPSTREAM_URL_DEFAULT
PYRO_REF=
ROCM_DIR=/opt/rocm-10.2
ROCM_URL=https://stable.repo.amd.com/rocm/core/tarball/therock-dist-linux-gfx110X-all-10.2.0.tar.gz
GFX=gfx1100
MODEL=origineel
PICTURES=yes
RESERVE=auto
THREADS=auto
HUGEPAGES=auto
CTX=
PARK=
EXTRA_ARGS=
HOST=0.0.0.0
PORT=8080
HOSTNAMES=
HF_TOKEN=
LOAD_TIMEOUT=1200

# shellcheck disable=SC1090
[ -f "$PYR_CONF" ] && . "$PYR_CONF"
[ -n "$PYRO_REF" ] || PYRO_REF=$UPSTREAM_REF_DEFAULT

SERVICE=$PYR_NAME.service
LOG_DIR=/var/log/$PYR_NAME
STATE_DIR=/var/lib/$PYR_NAME
TUNED_ENV=/etc/$PYR_NAME/tuned.env        # geschreven door pyr-tune
MODEL_ENV=$DATA_DIR/model-$MODEL.env      # geschreven door pyr-model.py: MODEL_PATH, DRAFT_DIR, EYES_PATH
ENGINE=$BIN_ROOT/current/pyroclast
BASE_URL=http://127.0.0.1:$PORT

c_b=$'\e[1m'; c_g=$'\e[32m'; c_y=$'\e[33m'; c_r=$'\e[31m'; c_0=$'\e[0m'
[ -t 1 ] || { c_b=; c_g=; c_y=; c_r=; c_0=; }
say()  { printf '%s\n' "${c_b}==>${c_0} $*"; }
ok()   { printf '%s\n' "  ${c_g}ok${c_0}  $*"; }
warn() { printf '%s\n' "  ${c_y}!!${c_0}  $*" >&2; }
die()  { printf '%s\n' "  ${c_r}FOUT${c_0} $*" >&2; exit 1; }

need_root() {
  [ "$(id -u)" -eq 0 ] || die "draai dit als root"
  if [ -d /etc/pve ] && command -v pveversion >/dev/null 2>&1; then die "dit is de Proxmox-host: draai dit in de container"; fi
}

as_user() { if [ "$(id -un)" = "$SERVICE_USER" ]; then "$@"; else runuser -u "$SERVICE_USER" -- "$@"; fi; }
git_p() { as_user git -C "$SRC_DIR" "$@"; }   # git altijd als SERVICE_USER: geen root-bestanden in de clone

user_run() {   # commando als SERVICE_USER met een schone omgeving (cargo, python, downloads)
  local home v envs; home=$(getent passwd "$SERVICE_USER" | cut -d: -f6)
  envs=("LANG=C.UTF-8" "HOME=$home" "PYTHONUNBUFFERED=1" "PATH=$home/.cargo/bin:/usr/local/bin:/usr/bin:/bin"
        "HF_HOME=$DATA_DIR/hf-cache" "HF_HUB_DISABLE_TELEMETRY=1" "HF_HUB_DISABLE_PROGRESS_BARS=1")
  [ -n "$HF_TOKEN" ] && envs+=("HF_TOKEN=$HF_TOKEN")
  for v in HTTPS_PROXY HTTP_PROXY NO_PROXY https_proxy http_proxy no_proxy SSL_CERT_FILE REQUESTS_CA_BUNDLE PIP_CERT CURL_CA_BUNDLE GIT_SSL_CAINFO; do
    [ -n "${!v:-}" ] && envs+=("$v=${!v}")
  done
  ( cd "${RUN_IN:-/}" && as_user env -i "${envs[@]}" "$@" )
}

set_conf() {   # set_conf SLEUTEL WAARDE
  if grep -q "^$1=" "$PYR_CONF"; then sed -i "s|^$1=.*|$1=$2|" "$PYR_CONF"; else printf '%s=%s\n' "$1" "$2" >> "$PYR_CONF"; fi
}

phys_cores() {   # fysieke cores waar DEZE container op mag draaien (niet die van de host), max 16
  python3 - <<'P'
import os
seen = set()
for c in os.sched_getaffinity(0):
    try:
        seen.add(open(f"/sys/devices/system/cpu/cpu{c}/topology/thread_siblings_list").read().strip())
    except OSError:
        seen.add(str(c))
print(max(1, min(16, len(seen))))
P
}

vram_used_mib() {   # VRAM in gebruik op de grootste AMD-kaart, ook door andere containers
  local d t best=0 used=0
  for d in /sys/class/drm/card*/device; do
    [ "$(cat "$d/vendor" 2>/dev/null)" = 0x1002 ] || continue
    t=$(cat "$d/mem_info_vram_total" 2>/dev/null || echo 0)
    [ "$t" -gt "$best" ] && { best=$t; used=$(cat "$d/mem_info_vram_used" 2>/dev/null || echo 0); }
  done
  echo $((used >> 20))
}

settings() {   # vult R_RESERVE, R_THREADS, R_HUGE: pyr.conf gaat voor, dan de meting, dan een veilige standaard
  local TUNED_RESERVE='' TUNED_THREADS='' TUNED_HUGEPAGES='' TUNED_MODEL=''
  # shellcheck disable=SC1090
  [ -r "$TUNED_ENV" ] && . "$TUNED_ENV"
  [ "$TUNED_MODEL" = "$MODEL" ] || { TUNED_RESERVE=''; TUNED_THREADS=''; TUNED_HUGEPAGES=''; }   # gemeten met een ander model
  R_RESERVE=$RESERVE; [ "$RESERVE" = auto ] && R_RESERVE=$TUNED_RESERVE            # leeg = Pyroclast kiest zelf (4 GiB)
  R_THREADS=$THREADS; [ "$THREADS" = auto ] && R_THREADS=${TUNED_THREADS:-$(phys_cores)}
  R_HUGE=$HUGEPAGES;  [ "$HUGEPAGES" = auto ] && R_HUGE=${TUNED_HUGEPAGES:-no}
  return 0
}

# --- ROCm 10.2 (AMD's tarball, zoals in de andere projecten) ---
rocm_clang() { local d; for d in lib/llvm/bin llvm/bin bin; do [ -x "$ROCM_DIR/$d/clang++" ] && { echo "$ROCM_DIR/$d/clang++"; return 0; }; done; return 1; }
rocm_ok() { rocm_clang >/dev/null && compgen -G "$ROCM_DIR/lib/libamdhip64.so*" >/dev/null; }

rocm_install() {
  rocm_ok && return 0
  local tmp="$ROCM_DIR.part" tgz="$ROCM_DIR.tar.gz.part" i rc=1
  say "ROCm downloaden (~2,7 GB, hervat bij een afgebroken verbinding) en uitpakken in $ROCM_DIR"
  install -d "$(dirname "$ROCM_DIR")"
  for i in $(seq 1 40); do
    curl -fsSL -C - --connect-timeout 30 --speed-limit 51200 --speed-time 60 -o "$tgz" "$ROCM_URL" && rc=0 || rc=$?
    if gzip -t "$tgz" 2>/dev/null; then rc=0; break; fi
    if [ $rc -eq 33 ] || [ $rc -eq 0 ]; then rm -f "$tgz"; fi     # niet te hervatten, of compleet maar kapot: vanaf nul
    [ $rc -eq 22 ] && [ "$i" -ge 3 ] && return 1                  # server zegt nee (404/403): blijven proberen heeft geen zin
    rc=1; warn "download niet compleet, poging $i/40"; sleep 5
  done
  [ $rc -eq 0 ] || return 1
  rm -rf "$tmp"; install -d "$tmp"
  tar -xzf "$tgz" -C "$tmp" || { rm -rf "$tmp"; return 1; }
  rm -rf "$ROCM_DIR"; mv "$tmp" "$ROCM_DIR"; rm -f "$tgz"; chmod -R a+rX "$ROCM_DIR"
  rocm_ok
}

health() { curl -sS -m 5 "$BASE_URL/health" 2>/dev/null; }

wait_loaded() {   # wacht tot het model geladen is (max $1 s); 2 = de service is stuk
  local end=$((SECONDS + ${1:-$LOAD_TIMEOUT})) n
  while [ $SECONDS -lt $end ]; do
    [ "$(health | jq -r '.status // empty' 2>/dev/null)" = ok ] && return 0
    systemctl is-failed -q "$SERVICE" && return 2
    # na een mislukte start vergrendelt Pyroclast zelf minder RAM: een paar herstarts zijn dus normaal, meer niet
    n=$(systemctl show -p NRestarts --value "$SERVICE" 2>/dev/null); [ "${n:-0}" -ge 4 ] && return 2
    sleep 3
  done
  return 1
}

restart_wait() { systemctl reset-failed "$SERVICE" 2>/dev/null; systemctl restart "$SERVICE" && wait_loaded; }

smoke_test() {
  local out
  out=$(curl -fsS -m 300 "$BASE_URL/v1/chat/completions" -H 'Content-Type: application/json' \
    -d '{"messages":[{"role":"user","content":"What is the capital of France? Answer with one word."}],"max_tokens":64,"temperature":0,"reasoning_effort":"none"}' 2>&1) \
    || { warn "rooktest: $out"; return 1; }
  grep -qi paris <<<"$(jq -r '.choices[0].message.content // empty' <<<"$out" 2>/dev/null)" && return 0
  warn "rooktest: onverwacht antwoord: ${out:0:400}"; return 1
}

vision_test() { python3 "$PYR_DIR/bin/pyr-vision-test.py" --url "$BASE_URL"; }

fetch_model() {   # downloadt en controleert het gekozen model (klaar = een paar seconden)
  user_run "$VENV/bin/python" "$PYR_DIR/bin/pyr-model.py" --model "$MODEL" --pictures "$PICTURES" --data-dir "$DATA_DIR"
}

check_conf() {
  case "$MODEL" in origineel|uncensored|gsq-iq3s|gsq-iq2xxs) ;; *) die "MODEL='$MODEL' ken ik niet (zie $PYR_CONF)" ;; esac
  case "$PICTURES" in yes|no) ;; *) die "PICTURES moet yes of no zijn" ;; esac
  case "$HUGEPAGES" in yes|no|auto) ;; *) die "HUGEPAGES moet yes, no of auto zijn" ;; esac
  [[ "$RESERVE" =~ ^(auto|[0-9]+(\.[0-9]+)?)$ ]] || die "RESERVE moet auto of een getal zijn"
  [[ "$THREADS" =~ ^(auto|[0-9]+)$ ]] || die "THREADS moet auto of een getal zijn"
  [[ "$PORT" =~ ^[0-9]+$ ]] || die "PORT moet een getal zijn"
}
