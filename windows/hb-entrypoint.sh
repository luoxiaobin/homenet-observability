#!/bin/sh
# Wrapper that runs the UNCHANGED scripts/heartbeat.sh inside a container, once a minute.
# It adapts three things without editing the kit:
#   1. CRLF line endings (Windows editors/checkouts) are stripped from the script and site.env.
#   2. The container's hostname is a random id, so a `hostname` shim returns HOST_LABEL from site.env.
#      Healthchecks slug = <SITE>-<HOST_LABEL> (same rule as the native install).
#   3. heartbeat.sh checks Gatus at 127.0.0.1:$GATUS_PORT; here Gatus is another container,
#      so MON_URL is rewritten to http://gatus:8080/ in the private copy (the original is untouched).
set -u
SRC_SCRIPT=/app/heartbeat.sh
SRC_CONF=/config/site.env
RUN=/run/hb
STATE=/state

die() { echo "hb-entrypoint: $*" >&2; exit 2; }
[ -r "$SRC_SCRIPT" ] || die "$SRC_SCRIPT missing (mount ../scripts/heartbeat.sh)"
[ -r "$SRC_CONF" ]   || die "$SRC_CONF missing (copy site.env.example to site.env first)"
mkdir -p "$RUN/bin" "$STATE/logs"

# stripped, MON_URL-rewritten copy of the script (done once; the script itself does not change at runtime)
tr -d '\r' <"$SRC_SCRIPT" | sed 's#^MON_URL=.*#MON_URL="http://gatus:8080/"#' >"$RUN/heartbeat.sh"
grep -q '^MON_URL="http://gatus:8080/"$' "$RUN/heartbeat.sh" || die "could not rewrite MON_URL; has heartbeat.sh changed?"

export HB_CONF="$RUN/site.env" HB_STATE_DIR="$STATE" HB_LOG_DIR="$STATE/logs"
export PATH="$RUN/bin:$PATH"

echo "hb-entrypoint: started; running heartbeat.sh about every 60 s (state in $STATE)"
while :; do
  start="$(date +%s)"
  # re-read site.env each round so edits (e.g. HB_SIMULATE_DOWN) apply within a minute, no restart needed
  # (copy via a temp file: if the read fails, e.g. mid-save, keep the last good copy instead of an empty config)
  if tr -d '\r' <"$SRC_CONF" >"$RUN/site.env.new" 2>/dev/null; then mv "$RUN/site.env.new" "$RUN/site.env"
  else echo "hb-entrypoint: cannot read $SRC_CONF; keeping previous copy" >&2; fi
  [ -s "$RUN/site.env" ] || { echo "hb-entrypoint: no usable site.env yet; retrying in 15 s" >&2; sleep 15; continue; }
  label="$( ( . "$RUN/site.env" >/dev/null 2>&1; printf '%s' "${HOST_LABEL:-pc}" ) )"
  label="$(printf '%s' "$label" | tr 'A-Z' 'a-z' | tr -c 'a-z0-9_-' '-')"
  printf '#!/bin/sh\necho %s\n' "$label" >"$RUN/bin/hostname"; chmod 755 "$RUN/bin/hostname"
  sh "$RUN/heartbeat.sh" || echo "hb-entrypoint: heartbeat.sh exited $?" >&2
  elapsed=$(( $(date +%s) - start ))
  [ "$elapsed" -lt 60 ] && sleep $((60 - elapsed))
done
