#!/usr/bin/env bash
# pyroclast-nemochonk: installeert de toolchain in de LXC (compiler voor het linken, git, python + Pillow voor beelden).
. "$(dirname "$(readlink -f "$0")")/pyr-lib.sh"
need_root
export DEBIAN_FRONTEND=noninteractive LC_ALL=C.UTF-8
command -v apt-get >/dev/null || die "deze scripts verwachten Ubuntu/Debian (apt-get)"
PKGS=(git build-essential pkg-config python3 python3-venv python3-pip python3-pil curl ca-certificates jq
      libnuma1 libdrm2 libdrm-amdgpu1 libelf1 zlib1g libzstd1 pciutils kmod procps psmisc util-linux iproute2)
apt-get update -qq || die "apt-get update mislukte"
have=()
for p in "${PKGS[@]}"; do   # libelf1 heet libelf1t64 op nieuwere Ubuntu-versies
  if apt-cache show "$p" >/dev/null 2>&1; then have+=("$p"); elif apt-cache show "${p}t64" >/dev/null 2>&1; then have+=("${p}t64"); else warn "pakket $p bestaat hier niet, overgeslagen"; fi
done
apt-get install -y -qq --no-install-recommends "${have[@]}" >/dev/null || die "apt-get install mislukte"
python3 -c 'import PIL, venv, ensurepip' || die "python3 mist PIL, venv of ensurepip"
ok "git $(git --version | awk '{print $3}'), gcc $(gcc -dumpversion), python $(python3 -V | awk '{print $2}')"
