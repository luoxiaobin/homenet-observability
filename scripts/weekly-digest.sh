#!/bin/sh
# Weekly summary to ntfy, built by the local status page (/api/v1/digest). Read-only; one ntfy message per run.
# HB_DRY_RUN=1 prints instead of sending. The ntfy topic is read from site.env and never printed.
set -u
CONF="${HB_CONF:-$HOME/.config/homenet-sentinel/site.env}"
DRY="${HB_DRY_RUN:-0}"   # remember the caller's flag: site.env also defines HB_DRY_RUN and would override it
SITE=site; NTFY_TOPIC=""; NTFY_URL=https://ntfy.sh; DASH_PORT=8787; HB_DRY_RUN=0
[ -r "$CONF" ] || { echo "digest: config not found" >&2; exit 2; }
# shellcheck disable=SC1090
. "$CONF"
[ "$DRY" = 1 ] && HB_DRY_RUN=1
MSG="$(curl -fsS -m 15 "http://127.0.0.1:$DASH_PORT/api/v1/digest")" || { echo "digest: status page not answering" >&2; exit 1; }
if [ "$HB_DRY_RUN" = 1 ]; then printf 'DRY RUN ntfy: %s weekly report\n%s\n' "$SITE" "$MSG"; exit 0; fi
[ -n "$NTFY_TOPIC" ] || exit 0
curl -fsS -m 10 -o /dev/null -H "Title: $SITE weekly report" -H "Tags: bar_chart" -d "$MSG" "$NTFY_URL/$NTFY_TOPIC"
