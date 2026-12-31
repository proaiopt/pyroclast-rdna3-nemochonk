#!/usr/bin/env bash
# pyroclast-nemochonk: installatie in de LXC. Idempotent: opnieuw draaien maakt af wat nog ontbreekt.
#   1 toolchain   2 gebruiker + controle   3 ROCm 10.2   4 Pyroclast bouwen voor gfx1100   5 model   6 service, rooktest, beeldtest
# Opties: --skip-check (doorgaan ondanks problemen uit pyr-check)
. "$(dirname "$(readlink -f "$0")")/pyr-lib.sh"
need_root
SKIP=0; for a in "$@"; do case "$a" in --skip-check) SKIP=1 ;; *) die "onbekende optie $a" ;; esac; done
install -d -m 0755 "/etc/$PYR_NAME" "$LOG_DIR" "$STATE_DIR"
exec > >(tee -a "$LOG_DIR/bootstrap-$(date +%Y%m%d-%H%M%S).log") 2>&1
[ -f "$PYR_CONF" ] || { cp "$PYR_DIR/pyr.conf.example" "$PYR_CONF"; ok "nieuw: $PYR_CONF (standaardwaarden)"; }
check_conf
chmod +x "$PYR_DIR"/bin/*.sh "$PYR_DIR"/host/*.sh 2>/dev/null
[ -d "$PYR_DIR/.git" ] && git -C "$PYR_DIR" config core.fileMode false   # anders blokkeert die chmod een latere git pull

say "1/6 toolchain"
bash "$PYR_DIR/bin/pyr-tools.sh" || die "toolchain installeren mislukte"

say "2/6 gebruiker en controle"
for g in render video; do getent group $g >/dev/null || groupadd -r $g; done
id "$SERVICE_USER" >/dev/null 2>&1 || useradd -r -m -d "/home/$SERVICE_USER" -s /bin/bash "$SERVICE_USER"
usermod -aG render,video "$SERVICE_USER"
for d in /dev/kfd /dev/dri/renderD*; do   # de gid van het doorgegeven device kan afwijken van de groepen in de container
  [ -e "$d" ] || continue
  gn=$(getent group "$(stat -c %g "$d")" | cut -d: -f1)
  if [ -n "$gn" ] && [ "$gn" != root ]; then usermod -aG "$gn" "$SERVICE_USER"; fi
done
install -d -o "$SERVICE_USER" -g "$SERVICE_USER" "$DATA_DIR"
systemctl stop "$SERVICE" 2>/dev/null
for c in $CONFLICTS; do systemctl is-active -q "$c.service" 2>/dev/null && { warn "$c.service gestopt (dezelfde GPU)"; systemctl stop "$c.service"; }; done
if [ $SKIP -eq 0 ]; then bash "$PYR_DIR/bin/pyr-check.sh" || die "los eerst de punten met !! hierboven op en start de installatie opnieuw (doorgaan ondanks: bash $PYR_DIR/bin/pyr-bootstrap.sh --skip-check)"; fi

say "3/6 ROCm 10.2"
rocm_install || die "ROCm ophalen of uitpakken mislukte ($ROCM_URL)"
ok "ROCm: $ROCM_DIR, $("$(rocm_clang)" --version 2>/dev/null | head -1)"

say "4/6 Pyroclast bouwen"
bash "$PYR_DIR/bin/pyr-engine.sh" || die "engine bouwen mislukte"
commit=$(cat "$STATE_DIR/built-commit"); ln -sfn "$BIN_ROOT/$commit" "$BIN_ROOT/current"
say "GPU-proef zonder model (pyroclast probe)"
if user_run env PYROCLAST_ROCM="$ROCM_DIR" LD_LIBRARY_PATH="$ROCM_DIR/lib" timeout 300 "$ENGINE" probe > "$STATE_DIR/probe.txt" 2>&1; then head -4 "$STATE_DIR/probe.txt" | sed 's/^/      /'
else tail -20 "$STATE_DIR/probe.txt" >&2; die "de engine kan de GPU niet gebruiken (volledig: $STATE_DIR/probe.txt)"; fi

say "5/6 model '$MODEL' (de eerste keer 28 tot 60 GB downloaden)"
[ -x "$VENV/bin/python" ] || { install -d -o "$SERVICE_USER" -g "$SERVICE_USER" "$VENV"; user_run python3 -m venv "$VENV" || die "venv maken mislukte"; }
user_run "$VENV/bin/python" -m pip install -q --disable-pip-version-check 'huggingface_hub>=0.30' || die "huggingface_hub installeren mislukte"
fetch_model || die "model ophalen mislukte (opnieuw starten gaat verder waar het stopte)"

say "6/6 service"
unit=/etc/systemd/system/$SERVICE
sed -e "s#/opt/ai/pyroclast-nemochonk/#$PYR_DIR/#; s#^WorkingDirectory=.*#WorkingDirectory=$DATA_DIR#; s#^User=.*#User=$SERVICE_USER#; s#^Group=.*#Group=$SERVICE_USER#" \
  "$PYR_DIR/systemd/pyroclast-nemochonk.service" > "$unit" || die "service schrijven mislukte"
for c in $CONFLICTS; do
  systemctl cat "$c.service" >/dev/null 2>&1 || continue
  sed -i "/^\[Unit\]/a Conflicts=$c.service" "$unit"
  systemctl is-enabled -q "$c.service" 2>/dev/null && { systemctl disable -q "$c.service"; warn "$c.service start niet meer automatisch (terug: systemctl disable --now $SERVICE; systemctl enable --now $c)"; }
done
systemctl daemon-reload; systemctl enable -q "$SERVICE"
for f in "$PYR_DIR"/bin/pyr-*.sh; do
  n=$(basename "$f" .sh); case "$n" in pyr-lib|pyr-serve|pyr-auto|pyr-tools|pyr-engine|pyr-bootstrap) continue ;; esac
  printf '#!/bin/sh\nexec bash "%s" "$@"\n' "$f" > "/usr/local/bin/$CMD_PREFIX-${n#pyr-}"; chmod 755 "/usr/local/bin/$CMD_PREFIX-${n#pyr-}"
done
bash "$PYR_DIR/monitor/install.sh" || warn "monitor niet geinstalleerd; later: bash $PYR_DIR/monitor/install.sh"
say "model laden (de eerste keer 1-5 minuten)"
restart_wait || { journalctl -u "$SERVICE" -n 40 --no-pager | sed 's/^/      | /' >&2; die "het model laadde niet: journalctl -u $SERVICE"; }
smoke_test || die "rooktest mislukte"
ok "rooktest: het antwoord klopt"
if [ "$PICTURES" = yes ]; then vision_test && ok "beeldtest: vier kleuren goed gelezen" || warn "beeldtest mislukte; tekst werkt wel. Uitzetten: PICTURES=no in $PYR_CONF"; fi
ok "Pyroclast draait: $(health | jq -r '"\(.vram_experts) van \(.total_experts) experts in VRAM, context \(.max_ctx)"')"
