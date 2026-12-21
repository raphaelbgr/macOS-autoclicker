#!/usr/bin/env bash
# Thin wrapper: scripts/appstore/asc.sh <subcommand> [args] [--dry-run]
# Credentials: env ASC_KEY_ID / ASC_ISSUER_ID or ~/.appstoreconnect/macos-autoclicker.env
exec python3 -I "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/asc.py" "$@"
