#!/usr/bin/env bash
# pyroclast-nemochonk: alles achter elkaar, zonder tussenkomst (draait in de container; install.sh start dit).
here=$(dirname "$(readlink -f "$0")")
. "$here/pyr-lib.sh"
need_root
say "AUTO 1/3: installatie"
bash "$here/pyr-bootstrap.sh" || die "installatie mislukte (zie hierboven; hetzelfde commando opnieuw gaat verder waar het stopte)"
say "AUTO 2/3: afstellen op deze machine (15-30 min)"
bash "$here/pyr-tune.sh" || warn "afstellen mislukte; de engine draait met de veilige standaard"
say "AUTO 3/3: meting (5-10 min)"
bash "$here/pyr-bench.sh" || die "de meting mislukte (de engine zelf is geïnstalleerd; opnieuw meten: $CMD_PREFIX-bench)"
ip=$(hostname -I 2>/dev/null | awk '{print $1}')
ok "Pyroclast: http://${ip:-<lxc-ip>}:$PORT (pagina) en http://${ip:-<lxc-ip>}:$PORT/v1 (OpenAI-API)"
ok "AUTO KLAAR."
