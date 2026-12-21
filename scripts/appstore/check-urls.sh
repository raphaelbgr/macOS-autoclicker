#!/usr/bin/env bash
# check-urls.sh
# URLS_OK iff SUPPORT_URL and PRIVACY_URL (from urls.env) both return HTTP 200 and contain APP_NAME.
# URLS_FAIL <which> <why> otherwise (exit 1). Parses urls.env as text, never sources it.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
envf="${URLS_ENV:-$here/urls.env}"
get() { sed -n "s/^$1=//p" "$envf" | head -1; }
name=$(get APP_NAME); support=$(get SUPPORT_URL); privacy=$(get PRIVACY_URL)
[ -n "$name" ] && [ -n "$support" ] && [ -n "$privacy" ] || { echo "URLS_FAIL urls.env missing APP_NAME, SUPPORT_URL or PRIVACY_URL"; exit 1; }
tmp=$(mktemp "${TMPDIR:-/tmp}/asc-urls.XXXXXX") || exit 1
trap 'rm -f "$tmp"' EXIT
bad=0
for pair in "support:$support" "privacy:$privacy"; do
  label=${pair%%:*}; url=${pair#*:}
  code=$(curl -s -L --max-time 20 -o "$tmp" -w '%{http_code}' "$url" 2>/dev/null) || code=000
  if [ "$code" != "200" ]; then echo "URLS_FAIL $label $url HTTP $code"; bad=1; continue; fi
  if ! grep -qF "$name" "$tmp"; then echo "URLS_FAIL $label $url HTTP 200 but page does not contain '$name'"; bad=1; fi
done
[ "$bad" = 0 ] && echo "URLS_OK" || exit 1
