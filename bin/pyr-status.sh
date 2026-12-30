#!/usr/bin/env bash
# pyroclast-nemochonk: kort overzicht - versie, instellingen, service, laatste snelheid.
. "$(dirname "$(readlink -f "$0")")/pyr-lib.sh"
settings
c=$(basename "$(readlink -f "$BIN_ROOT/current")")
echo "engine     : Pyroclast ${c:0:8}"
echo "model      : $MODEL"
echo "instelling : reserve ${R_RESERVE:-automatisch} GiB, $R_THREADS threads, hugepages $R_HUGE $([ -r "$TUNED_ENV" ] && echo '(gemeten)' || echo '(niet gemeten: pyr-tune)')"
echo "service    : $(systemctl is-active "$SERVICE") ($(systemctl is-enabled "$SERVICE" 2>/dev/null)), VRAM in gebruik $(vram_used_mib) MiB"
h=$(health) && echo "server     : $(jq -r '"\(.status), \(.vram_experts)/\(.total_experts) experts in VRAM, context \(.max_ctx), beelden \(.vision)"' <<<"$h")"
f=$(ls -1d "$STATE_DIR"/bench/*/summary.txt 2>/dev/null | tail -1)
[ -n "$f" ] && { echo "laatste meting ($(basename "$(dirname "$f")")):"; grep mediaan "$f" | sed 's/^/  /'; }
if grep -q '^most' "$BIN_ROOT/current/page-lock.txt" 2>/dev/null; then
  warn "de engine vergrendelt minder RAM na een mislukte start ($(grep '^most' "$BIN_ROOT/current/page-lock.txt") GiB); opnieuw proberen: rm $BIN_ROOT/current/page-lock.txt"
fi
exit 0
