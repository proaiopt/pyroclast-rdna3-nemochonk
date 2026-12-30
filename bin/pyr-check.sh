#!/usr/bin/env bash
# pyroclast-nemochonk: controleer of de LXC klaar is voor NemoChonk Nano 95B met Pyroclast op een RX 7900 XTX. Verandert niets.
. "$(dirname "$(readlink -f "$0")")/pyr-lib.sh"
fails=0
bad() { warn "$*"; fails=$((fails + 1)); }

say "container"
ok "virtualisatie: $(systemd-detect-virt -c 2>/dev/null || echo onbekend); kernel $(uname -r) (= de Proxmox-host: amdgpu/KFD komen van daar)"
. /etc/os-release; ok "OS: $PRETTY_NAME, $(nproc) CPU's"
grep -q avx2 /proc/cpuinfo && ok "CPU: AVX2$(grep -q avx512f /proc/cpuinfo && echo ' + AVX-512')" || bad "CPU zonder AVX2"

say "GPU-toegang"
if [ -e /dev/kfd ]; then
  ls -l /dev/kfd | awk '{print "  ok  /dev/kfd " $1 " " $3 ":" $4}'
else bad "/dev/kfd ontbreekt: geef het door in de LXC-config (host/proxmox-lxc.conf)"; fi
rn=$(ls /dev/dri/renderD* 2>/dev/null | head -1)
[ -n "$rn" ] && ls -l /dev/dri/ | sed 's/^/      /' || bad "/dev/dri/renderD* ontbreekt"
if id "$SERVICE_USER" >/dev/null 2>&1; then
  for d in /dev/kfd $rn; do
    [ -e "$d" ] || continue
    if runuser -u "$SERVICE_USER" -- test -r "$d" -a -w "$d" 2>/dev/null; then ok "$SERVICE_USER kan $d openen"
    else bad "$SERVICE_USER kan $d niet openen: gid van het device ($(stat -c %g "$d")) moet render/video in de container zijn"; fi
  done
fi
n=0
for node in /sys/class/kfd/kfd/topology/nodes/*; do
  [ -f "$node/properties" ] || continue
  gid=$(awk '/gfx_target_version/{print $2}' "$node/properties"); [ "${gid:-0}" = 0 ] && continue
  n=$((n + 1))
  ok "KFD node $(basename "$node"): gfx_target_version $gid ($([ "$gid" = 110000 ] && echo 'gfx1100 = RX 7900 XT/XTX/GRE' || echo 'andere kaart'))"
  [ "$gid" = 110000 ] || bad "dit is geen gfx1100: deze installatie is alleen voor de RX 7900 XT/XTX"
done
[ "$n" -ge 1 ] || bad "geen GPU in /sys/class/kfd (amdgpu niet geladen op de host, of /dev/kfd niet doorgegeven)"
[ "$n" -le 1 ] || warn "$n GPU's zichtbaar: de config gebruikt er één (GPU 0)"
for card in /sys/class/drm/card*/device; do
  [ -f "$card/vendor" ] && [ "$(cat "$card/vendor")" = 0x1002 ] || continue
  vr=$(cat "$card/mem_info_vram_total" 2>/dev/null)
  ok "$(basename "$(readlink -f "$card")"): VRAM $((${vr:-0} >> 20)) MiB; PCIe $(cat "$card/current_link_speed" 2>/dev/null) x$(cat "$card/current_link_width" 2>/dev/null)"
done

vu=$(vram_used_mib)
if ! systemctl is-active -q "$SERVICE" 2>/dev/null && [ "$vu" -gt 2048 ]; then
  bad "er is al $vu MiB VRAM in gebruik: draait er nog een engine in een andere container (Strata, Carnelian, Avalon)? Stop die eerst"
else ok "VRAM in gebruik: $vu MiB"; fi

say "processor"
pc=$(phys_cores); ok "$pc rekenthreads (fysieke cores die deze container mag gebruiken, max 16)"
gov=$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor 2>/dev/null); [ -n "$gov" ] && ok "governor: $gov"

say "geheugen"
mt=$(awk '/MemTotal/{print int($2/1048576)}' /proc/meminfo)
ok "MemTotal ${mt} GiB"
# experts die vergrendeld worden + beeldlezer en buffers + lucht; met minder RAM zet Pyroclast de zeldzaamste experts op de SSD
case "$MODEL" in gsq-iq3s) ex=38 ;; gsq-iq2xxs) ex=27 ;; *) ex=47 ;; esac
if [ "$mt" -lt $((ex + 9)) ]; then warn "$mt GiB RAM is krap voor '$MODEL' (vanaf $((ex + 9)), liever $((ex + 25))): een deel van de experts komt op de SSD en lezen wordt trager. Alternatief: MODEL=gsq-iq3s"
elif [ "$mt" -lt $((ex + 17)) ]; then warn "$mt GiB RAM kan, $((ex + 25)) GiB geeft ruimte voor gesprekken in RAM"; fi
ml1=$(awk '/Max locked memory/{print $5}' /proc/1/limits 2>/dev/null)
if [ "$ml1" = unlimited ]; then ok "memlock (container-init): unlimited"
else bad "memlock van de container = ${ml1:-?}: zet op de Proxmox-host 'lxc.prlimit.memlock: unlimited' in /etc/pve/lxc/<CTID>.conf en herstart de container"; fi
ca=$(cat /proc/sys/vm/compact_unevictable_allowed 2>/dev/null)
if [ "$ca" = 0 ]; then ok "vm.compact_unevictable_allowed=0 (hostinstelling): het vergrendelde expert-gebied wordt niet verplaatst"
elif [ -n "$ca" ]; then warn "vm.compact_unevictable_allowed=$ca (hostinstelling): de kernel mag het vergrendelde expert-gebied verplaatsen ; dat gaf bij Strata haperingen van 0,4-1,4 s; zet op de Proxmox-host: echo 'vm.compact_unevictable_allowed = 0' > /etc/sysctl.d/60-llm-compaction.conf && sysctl --system"; fi
sw=$(awk '/SwapTotal/{print int($2/1048576)}' /proc/meminfo); [ "$sw" -eq 0 ] && ok "geen swap" || warn "swap ${sw} GiB: zet swap: 0 voor de LXC"

say "opslag"
mkdir -p "$DATA_DIR" 2>/dev/null
fs=$(findmnt -no FSTYPE,SOURCE -T "$DATA_DIR" 2>/dev/null); ok "$DATA_DIR op: $fs"
df -h "$DATA_DIR" | tail -1 | awk '{print "  ok  vrij: " $4 " van " $2}'
avail=$(df -Pk "$DATA_DIR" | awk 'NR==2{print int($4/1048576)}')
# fris: ROCm-archief + uitgepakt ~15 GB, Rust + bouwen ~5 GB, model + draft-kop + beeldlezer, marge
case "$MODEL" in gsq-iq3s) md=47 ;; gsq-iq2xxs) md=36 ;; *) md=61 ;; esac
if [ -f "$MODEL_ENV" ]; then need=8; else need=$((md + 28)); fi
[ "${avail:-0}" -ge $need ] || bad "minder dan ~$need GB vrij op $DATA_DIR (nu ${avail:-?} GB): vergroot de rootfs van de container"

say "software"
for t in git gcc python3 curl jq; do
  command -v $t >/dev/null && ok "$t $($t --version 2>&1 | head -1 | grep -oE '[0-9]+\.[0-9]+(\.[0-9]+)?' | head -1)" || bad "$t ontbreekt (pyr-tools.sh)"
done
echo
[ $fails -eq 0 ] && ok "geen blokkerende problemen" || { warn "$fails blokkerend(e) probleem/problemen"; exit 1; }
