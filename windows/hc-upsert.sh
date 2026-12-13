#!/bin/sh
# One-off: create/update the Healthchecks check for this host (same call as scripts/install.sh step 3).
# Run:  docker compose --env-file site.env run --rm -it hc-setup
# The API key is typed at the prompt (hidden), sent via stdin to curl, never saved or printed.
set -u
tr -d '\r' </config/site.env >/tmp/site.env
# shellcheck disable=SC1091
. /tmp/site.env
SITE="${SITE:-site}"
LABEL="$(printf '%s' "${HOST_LABEL:-pc}" | tr 'A-Z' 'a-z' | tr -c 'a-z0-9_-' '-')"
SLUG="$SITE-$LABEL"
echo "Healthchecks check '$SLUG' (period 60 s, grace 180 s, all integrations attached)"
[ -t 0 ] || { echo "No terminal. Run with: docker compose --env-file site.env run --rm -it hc-setup"; exit 1; }
printf 'Healthchecks API key (read-write; used once, not saved). Enter to skip: '
stty -echo 2>/dev/null || true; read -r KEY || KEY=""; stty echo 2>/dev/null || true; echo
[ -n "$KEY" ] || { echo "Skipped. Create the check by hand: slug '$SLUG', Period 1 min, Grace 3 min."; exit 0; }
JSON=$(printf '{"name":"%s","slug":"%s","timeout":60,"grace":180,"channels":"*","tags":"homenet %s","unique":["slug"],"desc":"HomeNet Sentinel heartbeat. Silence = host or line down; /fail = Gatus down."}' \
       "$SITE $LABEL heartbeat" "$SLUG" "$SITE")
CODE=$(printf 'X-Api-Key: %s\n' "$KEY" | curl -sS -o /dev/null -w '%{http_code}' -m 20 \
       -H @- -H 'Content-Type: application/json' -d "$JSON" https://healthchecks.io/api/v3/checks/)
KEY=""
case "$CODE" in 200) echo "check updated";; 201) echo "check created";; *) echo "Healthchecks API returned $CODE"; exit 1;; esac
