#!/usr/bin/env bash
# pyroclast-nemochonk: meet de draaiende server.
#   pyr-bench [--sizes 4k,16k,64k] [--runs 3] [--quick]     --quick = zonder de proef van Pyroclast zelf
# 1) dezelfde meting als bij strata-rdna3-qwen4-q6 (vergelijkbaar), 2) Pyroclast's eigen protocol met 12 controlevragen.
# Resultaten: /var/lib/pyroclast-nemochonk/bench/<datum>/
. "$(dirname "$(readlink -f "$0")")/pyr-lib.sh"
need_root
SIZES=4k,16k,64k; RUNS=3; QUICK=0
while [ $# -gt 0 ]; do
  case "$1" in --sizes) SIZES="$2"; shift ;; --runs) RUNS="$2"; shift ;; --quick) QUICK=1 ;; *) die "onbekende optie $1" ;; esac; shift
done
[ "$(health | jq -r .status 2>/dev/null)" = ok ] || die "de server is niet klaar (systemctl status $SERVICE)"
settings
dir="$STATE_DIR/bench/$(date +%Y%m%d-%H%M%S)"; install -d "$dir"
cpu=$(awk -F': ' '/model name/{print $2; exit}' /proc/cpuinfo); ram=$(awk '/MemTotal/{print int($2/1048576)}' /proc/meminfo)
{ echo "datum: $(date -Is)"; echo "pyroclast: $(basename "$(readlink -f "$BIN_ROOT/current")")"; echo "model: $MODEL"
  echo "instelling: reserve ${R_RESERVE:-automatisch}, threads $R_THREADS, hugepages $R_HUGE"
  echo "CPU: $cpu"; echo "RAM (container): $ram GiB"; echo "server: $(health)"; } > "$dir/machine.txt"
python3 "$PYR_DIR/bin/pyr-bench.py" --url "$BASE_URL" --label "$MODEL" --out "$dir/results.jsonl" --sizes "$SIZES" --runs "$RUNS" | tee "$dir/summary.txt" \
  || die "meting mislukte"
if [ $QUICK -eq 0 ]; then
  say "protocol van Pyroclast zelf + 12 controlevragen"
  python3 "$SRC_DIR/tools/bench.py" --base "$BASE_URL" --rounds 3 --gpu "AMD Radeon RX 7900 XTX" --cpu "$cpu" --ram-gib "$ram" --out "$dir/upstream" \
    | tee "$dir/upstream.txt" || warn "de proef van Pyroclast zelf had fouten (zie $dir/upstream.txt)"
fi
say "samenvatting"; grep mediaan "$dir/summary.txt"
[ -f "$dir/upstream.txt" ] && grep -o 'sanity [0-9]*/[0-9]*' "$dir/upstream.txt" | tail -1 | sed 's/^sanity/controlevragen goed:/'
ok "resultaten: $dir"
