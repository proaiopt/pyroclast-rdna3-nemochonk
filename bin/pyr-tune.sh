#!/usr/bin/env bash
# pyroclast-nemochonk: zoekt de snelste instellingen voor deze machine door te meten (15-30 min; de service herstart telkens).
# Meet: VRAM-reserve 4 -> 3 -> 2 GiB, aantal rekenthreads, grote geheugenpagina's. Bewaart alleen wat aantoonbaar sneller is.
# Wat in pyr.conf een vaste waarde heeft, wordt niet gemeten.   --reset = terug naar de standaard
. "$(dirname "$(readlink -f "$0")")/pyr-lib.sh"
need_root; check_conf
if [ "${1:-}" = --reset ]; then rm -f "$TUNED_ENV"; restart_wait && ok "standaardinstellingen terug" || die "de service start niet"; exit; fi
[ $# -eq 0 ] || die "onbekende optie $1"
systemctl is-active -q "$SERVICE" || restart_wait || die "$SERVICE start niet"
install -d "$STATE_DIR"
python3 "$PYR_DIR/bin/pyr-tune.py" --url "$BASE_URL" --service "$SERVICE" --env "$TUNED_ENV" --model "$MODEL" --cores "$(phys_cores)" \
  --reserve "$RESERVE" --threads "$THREADS" --hugepages "$HUGEPAGES" --pictures "$PICTURES" --timeout "$LOAD_TIMEOUT" --log "$STATE_DIR/tune.jsonl"
rc=$?
if [ $rc -ne 0 ] || ! smoke_test; then
  warn "afstellen brak af: terug naar de standaard"; rm -f "$TUNED_ENV"; restart_wait || die "de service start niet: journalctl -u $SERVICE"; exit 1
fi
