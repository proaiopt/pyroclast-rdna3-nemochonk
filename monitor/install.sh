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
# meetgegevens op poort 8081 (alleen lezen), zodat de monitor ook vanaf Windows kan (monitor/pyr-mon.bat)
cat > /etc/systemd/system/pyr-mon.service <<UNIT
[Unit]
Description=Meetgegevens voor de Pyroclast-monitor (poort 8081, alleen lezen)
After=network-online.target

[Service]
User=pyroclast
ExecStart=/usr/bin/python3 -B $here/pyr-mon.py --serve
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
UNIT
systemctl daemon-reload
systemctl enable -q pyr-mon
systemctl restart pyr-mon
echo "klaar: in de container  pyr-mon , op Windows  monitor\\pyr-mon.bat  met adres $(hostname -I | awk '{print $1}')"
