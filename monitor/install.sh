#!/usr/bin/env bash
# pyroclast-nemochonk: zet de terminalmonitor van Strata klaar als het commando pyr-mon. Opnieuw uitvoeren mag.
set -euo pipefail
here=$(dirname "$(readlink -f "$0")")
venv=/opt/ai/pyr-monitor/venv
[ "$(id -u)" = 0 ] || { echo "voer dit uit als root" >&2; exit 1; }
python3 -c 'import ensurepip' 2>/dev/null || { apt-get update -qq && apt-get install -y -qq python3-venv; }
"$venv/bin/python3" -m pip --version >/dev/null 2>&1 || python3 -m venv --clear "$venv"
"$venv/bin/pip" install -q textual==8.2.8
printf '#!/bin/sh\nexec "%s/bin/python3" "%s/pyr-mon.py" "$@"\n' "$venv" "$here" > /usr/local/bin/pyr-mon
chmod 755 /usr/local/bin/pyr-mon
echo "klaar: start de monitor met  pyr-mon  (stoppen met q)"
