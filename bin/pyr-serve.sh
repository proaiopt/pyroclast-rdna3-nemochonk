#!/usr/bin/env bash
# pyroclast-nemochonk: start de engine met de instellingen uit pyr.conf en de meting (ExecStart van de service).
. "$(dirname "$(readlink -f "$0")")/pyr-lib.sh"
[ -r "$MODEL_ENV" ] || die "$MODEL_ENV ontbreekt: het model '$MODEL' is nog niet opgehaald (pyr-apply)"
# shellcheck disable=SC1090
. "$MODEL_ENV"
settings
args=(serve --model "$MODEL_PATH" --draft "$DRAFT_DIR" --port "$PORT" --bind "$HOST" --threads "$R_THREADS")
if [ "$PICTURES" = yes ] && [ -n "$EYES_PATH" ]; then args+=(--eyes "$EYES_PATH"); else args+=(--eyes off); fi
[ -n "$R_RESERVE" ] && args+=(--reserve "$R_RESERVE")
[ -n "$CTX" ] && args+=(--ctx "$CTX")
[ -n "$PARK" ] && args+=(--park "$PARK")
[ -n "$HOSTNAMES" ] && args+=(--hosts "$HOSTNAMES")
read -ra extra <<<"$EXTRA_ARGS"
export PYROCLAST_ROCM="$ROCM_DIR" LD_LIBRARY_PATH="$ROCM_DIR/lib"
[ "$R_HUGE" = yes ] && export PYROCLAST_HUGEPAGES=1
echo "start: $ENGINE ${args[*]} ${extra[*]} (hugepages: $R_HUGE)"
exec "$ENGINE" "${args[@]}" "${extra[@]}"
