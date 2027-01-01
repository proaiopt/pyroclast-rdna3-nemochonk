#!/usr/bin/env bash
# pyroclast-nemochonk: nieuwste Pyroclast binnenhalen, bouwen, testen en meten. Lukt de start niet, dan gaat hij vanzelf terug.
#   pyr-update              bijwerken naar de nieuwste commit van main (UPDATE_REF in pyr.conf wijzigt dat)
#   pyr-update --check      alleen tonen of er iets nieuws is
#   pyr-update --back       terug naar de vorige engine
#   pyr-update --no-bench   zonder meting achteraf
here=$(dirname "$(readlink -f "$0")")
. "$here/pyr-lib.sh"
need_root
MODE=update; BENCH=1
for a in "$@"; do case "$a" in --check) MODE=check ;; --back) MODE=back ;; --no-bench) BENCH=0 ;; *) die "onbekende optie $a" ;; esac; done
[ -L "$BIN_ROOT/current" ] || die "nog niet geïnstalleerd: draai eerst het installatiecommando"
PREV="$STATE_DIR/previous-commit"
old=$(basename "$(readlink -f "$BIN_ROOT/current")")

activate() {   # activate COMMIT: 0 = geladen en antwoordt goed
  ln -sfn "$BIN_ROOT/$1" "$BIN_ROOT/current"
  restart_wait && smoke_test
}

if [ "$MODE" = back ]; then
  p=$(cat "$PREV" 2>/dev/null); [ -n "$p" ] && [ -x "$BIN_ROOT/$p/pyroclast" ] || die "geen vorige engine bewaard"
  activate "$p" || die "de vorige engine start ook niet: journalctl -u $SERVICE"
  set_conf PYRO_REF "$p"; echo "$old" > "$PREV"; ok "terug op ${p:0:8}"; exit 0
fi

if [ -d "$PYR_DIR/.git" ] && [ -z "${PYR_REEXEC:-}" ] && [ "$MODE" = update ]; then   # eerst deze scripts zelf
  b=$(git -C "$PYR_DIR" rev-parse HEAD)
  git -C "$PYR_DIR" pull -q --ff-only </dev/null || die "git pull van deze scripts mislukte (lokale wijzigingen in $PYR_DIR?)"
  [ "$b" = "$(git -C "$PYR_DIR" rev-parse HEAD)" ] || PYR_REEXEC=1 exec bash "$here/pyr-update.sh" "$@"
fi
new=$(git ls-remote "$PYRO_URL" "${UPDATE_REF:-main}" | awk 'NR==1{print $1}'); [ -n "$new" ] || die "kan ${UPDATE_REF:-main} niet vinden in $PYRO_URL"
say "Pyroclast: nu ${old:0:8}, nieuwste ${new:0:8}"
patches=$(cat "$PYR_DIR"/patches/*.patch 2>/dev/null | sha256sum | cut -c1-12)
[ "$old" = "$new" ] && [ "$(cat "$BIN_ROOT/$old/patches" 2>/dev/null)" = "$patches" ] && { ok "al bijgewerkt"; exit 0; }
[ "$MODE" = check ] && { echo "  bijwerken: $CMD_PREFIX-update"; exit 0; }
bash "$here/pyr-engine.sh" "$new" || die "bouwen mislukte; de huidige engine draait gewoon door"
if activate "$new"; then
  [ "$PICTURES" = yes ] && { vision_test || warn "beeldtest mislukte met de nieuwe versie (terug: $CMD_PREFIX-update --back)"; }
  set_conf PYRO_REF "$new"
  if [ "$old" != "$new" ]; then   # bij alleen een andere patch blijft de vorige engine bewaard
    echo "$old" > "$PREV"
    for d in "$BIN_ROOT"/*/; do n=$(basename "$d"); case "$n" in "$new"|"$old"|current) ;; *) [[ "$n" =~ ^[0-9a-f]{40}$ ]] && rm -rf "${BIN_ROOT:?}/$n" ;; esac; done
  fi
  ok "bijgewerkt naar ${new:0:8}"
  [ $BENCH -eq 1 ] && bash "$here/pyr-bench.sh" --quick
  exit 0
fi
journalctl -u "$SERVICE" -n 30 --no-pager | sed 's/^/      | /' >&2
warn "de nieuwe engine werkt niet; terug naar ${old:0:8}"
if [ "$old" = "$new" ] && [ -x "$BIN_ROOT/$old/pyroclast.prev" ]; then
  mv -f "$BIN_ROOT/$old/pyroclast.prev" "$BIN_ROOT/$old/pyroclast"; rm -f "$BIN_ROOT/$old/patches"
fi
activate "$old" || die "ook de oude engine start niet meer: journalctl -u $SERVICE"
die "niet bijgewerkt; ${old:0:8} draait weer"
