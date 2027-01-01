#!/usr/bin/env bash
# pyroclast-nemochonk: één commando in een SCHONE container; bouwt Pyroclast voor de RX 7900 XTX, haalt NemoChonk Nano 95B op,
# stelt de engine op deze machine af en meet hem (als losse service 'pyr-install'):
#   apt-get update -qq && apt-get install -y -qq curl ca-certificates && curl -fsSL https://raw.githubusercontent.com/proaiopt/pyroclast-rdna3-nemochonk/HEAD/install.sh | bash
# Voorwaarde: memlock van de container staat op unlimited (eenmalig op de host, zie host/set-memlock.sh).
# Sluit je het venster, dan gaat de installatie door. Log: /var/log/pyr-install.log. Opnieuw uitvoeren is veilig.
# Heet je repo anders? Zet PYR_REPO=https://github.com/<naam>/<repo>.git voor 'bash', of pas de regel hieronder aan.
set -u
REPO=${PYR_REPO:-https://github.com/proaiopt/pyroclast-rdna3-nemochonk.git}
DIR=/opt/ai/pyroclast-nemochonk
LOG=/var/log/pyr-install.log
die() { echo "FOUT: $*" >&2; exit 1; }
[ "$(id -u)" -eq 0 ] || die "draai als root"
if [ -d /etc/pve ] && command -v pveversion >/dev/null 2>&1; then die "dit is de Proxmox-host: draai dit in de container"; fi
command -v systemd-run >/dev/null 2>&1 || die "systemd ontbreekt in deze container"
ml=$(awk '/Max locked memory/{print $4}' /proc/1/limits)
[ "$ml" = unlimited ] || die "memlock van deze container is '$ml', niet unlimited: zet op de Proxmox-host de regel 'lxc.prlimit.memlock: unlimited' bovenaan /etc/pve/lxc/<CTID>.conf en herstart de container (pct stop <CTID>; pct start <CTID>); zie host/set-memlock.sh"
if systemctl is-active -q pyr-install 2>/dev/null; then
  echo "er loopt al een installatie; ik kijk mee (Ctrl+C stopt alleen het meekijken)"; exec tail -n 50 -f "$LOG"
fi
export DEBIAN_FRONTEND=noninteractive
{ apt-get update -qq && apt-get install -y -qq git ca-certificates; } </dev/null >/dev/null || die "apt mislukte"
if [ -d "$DIR/.git" ]; then git -C "$DIR" pull -q --ff-only </dev/null || die "git pull mislukte in $DIR"
else git clone -q "$REPO" "$DIR" </dev/null || die "git clone van $REPO mislukte (bestaat de repo en is hij openbaar?)"; fi
[ -f "$DIR/bin/pyr-auto.sh" ] || die "bin/pyr-auto.sh ontbreekt in de repo: upload de mappen bin, host, patches en systemd mee, niet alleen de losse bestanden"
systemctl reset-failed pyr-install 2>/dev/null
echo "=== start $(date -Is)" >> "$LOG"
from=$(wc -l < "$LOG")
systemd-run --unit=pyr-install --collect -p StandardOutput=append:"$LOG" -p StandardError=append:"$LOG" \
  /bin/bash "$DIR/bin/pyr-auto.sh" </dev/null || die "starten mislukte"
echo "installatie + afstelling + meting gestart. Log volgen (Ctrl+C stopt alleen het meekijken). Klaar = regel 'AUTO KLAAR'."
exec tail -n +"$from" -f "$LOG"
