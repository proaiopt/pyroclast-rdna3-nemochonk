#!/usr/bin/env bash
# pyroclast-nemochonk: haalt een Pyroclast-commit op en bouwt die voor deze kaart, in een eigen map. Zet hem nog niet actief.
#   pyr-engine.sh [REF]     (standaard PYRO_REF). Schrijft de gebouwde commit in $STATE_DIR/built-commit.
. "$(dirname "$(readlink -f "$0")")/pyr-lib.sh"
need_root
ref=${1:-$PYRO_REF}
install -d "$(dirname "$SRC_DIR")" "$STATE_DIR"
install -d -o "$SERVICE_USER" -g "$SERVICE_USER" "$SRC_DIR" "$BIN_ROOT"
[ -d "$SRC_DIR/.git" ] || { git_p init -q && git_p remote add origin "$PYRO_URL"; } || die "git init mislukte in $SRC_DIR"
git_p remote set-url origin "$PYRO_URL"
git_p fetch -q --depth 1 origin "$ref" || die "fetch van '$ref' uit $PYRO_URL mislukte (een commit moet volledig zijn, 40 tekens)"
git_p checkout -q -f --detach FETCH_HEAD || die "checkout mislukte"
commit=$(git_p rev-parse HEAD); out=$BIN_ROOT/$commit
ok "Pyroclast: $(git_p log -1 --format='%h %cs %s')"
# eigen aanpassingen in patches/: komt er een bij of verandert er een, dan wordt er opnieuw gebouwd
patches=$(cat "$PYR_DIR"/patches/*.patch 2>/dev/null | sha256sum | cut -c1-12)
if [ -x "$out/pyroclast" ] && [ "$(cat "$out/rocm" 2>/dev/null)" = "$ROCM_DIR" ] && [ "$(cat "$out/patches" 2>/dev/null)" = "$patches" ]; then ok "al gebouwd: $out"; echo "$commit" > "$STATE_DIR/built-commit"; exit 0; fi

home=$(getent passwd "$SERVICE_USER" | cut -d: -f6)
if [ ! -x "$home/.cargo/bin/rustup" ]; then
  say "Rust installeren (rustup, voor $SERVICE_USER)"
  t=$(mktemp -d); chmod 755 "$t"
  curl -fsSL --retry 5 -o "$t/rustup-init" https://static.rust-lang.org/rustup/dist/x86_64-unknown-linux-gnu/rustup-init || die "rustup downloaden mislukte"
  curl -fsSL --retry 5 -o "$t/sum" https://static.rust-lang.org/rustup/dist/x86_64-unknown-linux-gnu/rustup-init.sha256 || die "rustup-controlegetal downloaden mislukte"
  [ "$(cut -d' ' -f1 "$t/sum")" = "$(sha256sum "$t/rustup-init" | cut -d' ' -f1)" ] || die "rustup-init klopt niet met zijn SHA-256"
  chmod 755 "$t/rustup-init"
  user_run "$t/rustup-init" -y -q --profile minimal --default-toolchain none --no-modify-path || die "rustup installeren mislukte"
  rm -rf "$t"
fi
tc=$(sed -n 's/^channel *= *"\(.*\)"/\1/p' "$SRC_DIR/rust-toolchain.toml")   # de versie die Pyroclast zelf vastlegt
user_run rustup toolchain install "${tc:-stable}" --profile minimal || die "Rust ${tc:-stable} installeren mislukte"

# de checkout hierboven zette de broncode terug, dus elke patch gaat op een schone versie
compgen -G "$PYR_DIR/patches/*.patch" >/dev/null || warn "geen patches gevonden in $PYR_DIR/patches: ik bouw Pyroclast zoals hij is"
for p in "$PYR_DIR"/patches/*.patch; do
  [ -f "$p" ] || continue
  git_p apply --whitespace=nowarn "$p" || die "patch $(basename "$p") past niet op deze Pyroclast-versie (haal hem weg uit patches/ om zonder te bouwen)"
  ok "patch: $(basename "$p")"
done

say "bouwen voor $GFX, alleen de NemoChonk-kernels"
RUN_IN="$SRC_DIR" user_run env PYROCLAST_ROCM="$ROCM_DIR" PYROCLAST_CHIPS="$GFX" PYROCLAST_KERNELS=nemochonk,nemochonka,nemochonki,nemochonkm,probe \
  cargo build --release --locked || die "bouwen mislukte (fout hierboven)"
install -d -o "$SERVICE_USER" -g "$SERVICE_USER" "$out"   # de engine schrijft page-lock.txt en expert-use naast zichzelf
# wordt dezelfde commit opnieuw gebouwd (andere patch), bewaar dan het vorige programma om op terug te vallen
[ -x "$out/pyroclast" ] && cp -p "$out/pyroclast" "$out/pyroclast.prev"
install -o "$SERVICE_USER" -g "$SERVICE_USER" -m 755 "$SRC_DIR/target/release/pyroclast" "$out/pyroclast.new" && mv "$out/pyroclast.new" "$out/pyroclast" || die "installeren mislukte"
echo "$ROCM_DIR" > "$out/rocm"; echo "$patches" > "$out/patches"; echo "$commit" > "$STATE_DIR/built-commit"
ok "gebouwd: $out/pyroclast"
