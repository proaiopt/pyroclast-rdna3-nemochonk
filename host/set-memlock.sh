#!/usr/bin/env bash
# pyroclast-nemochonk: draai dit op de PROXMOX-HOST, eenmalig per container:  bash set-memlock.sh CTID
# Zet 'lxc.prlimit.memlock: unlimited' (nodig) en 'lxc.prlimit.nice: 25' (rekenthreads mogen voorrang vragen) bovenaan de
# LXC-config, boven elke [sectie]. Werkt vanaf de volgende start van de container. Geen stop/start, installeert niets op de host.
CT=${1:-}
die() { echo "FOUT: $*" >&2; exit 1; }
[[ "$CT" =~ ^[0-9]+$ ]] || die "gebruik: bash set-memlock.sh CTID"
CONF=/etc/pve/lxc/$CT.conf
[ -f "$CONF" ] || die "geen $CONF (draait dit op de Proxmox-host?)"
for line in 'lxc.prlimit.nice: 25' 'lxc.prlimit.memlock: unlimited'; do
  key=${line%%:*}
  if grep -q "^$key:" "$CONF"; then echo "staat er al: $(grep -m1 "^$key:" "$CONF")"
  else sed -i "1i $line" "$CONF" && echo "toegevoegd: $line"; fi
done
echo "nu: pct stop $CT; pct start $CT"
