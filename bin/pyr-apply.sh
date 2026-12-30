#!/usr/bin/env bash
# pyroclast-nemochonk: past wijzigingen in pyr.conf toe: haalt zo nodig het gekozen model op en herstart de service.
. "$(dirname "$(readlink -f "$0")")/pyr-lib.sh"
need_root; check_conf
fetch_model || die "model ophalen mislukte"
restart_wait || die "de service komt niet op: journalctl -u $SERVICE -n 100"
smoke_test || die "de service draait maar de rooktest mislukte"
ok "service draait met model '$MODEL'"
# shellcheck disable=SC1090
( [ -r "$TUNED_ENV" ] && . "$TUNED_ENV"; [ "${TUNED_MODEL:-}" = "$MODEL" ] ) || warn "voor dit model is nog niet afgesteld: $CMD_PREFIX-tune"
