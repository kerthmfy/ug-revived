#!/usr/bin/env bash
# Fetch the probe log from the UG app's container.
#
#   ./pull-log.sh <device-ip> [user] [password]
#
# Writes ug-probe.jsonl next to this script. It is gitignored: served
# responses are logged by size only, but request URLs can still contain
# search terms.

set -uo pipefail
IP="${1:?usage: ./pull-log.sh <device-ip> [user] [password]}"
USER_="${2:-root}"
PW="${3:-alpine}"
OUT="$(cd "$(dirname "$0")" && pwd)/ug-probe.jsonl"

sshpass -p "$PW" ssh \
  -o KexAlgorithms=+diffie-hellman-group1-sha1,diffie-hellman-group14-sha1 \
  -o HostKeyAlgorithms=+ssh-rsa -o PubkeyAcceptedKeyTypes=+ssh-rsa \
  -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
  -o ConnectTimeout=10 -o LogLevel=QUIET \
  "${USER_}@${IP}" '
    APP=$(for a in /var/mobile/Applications/*/Tabs.app; do [ -d "$a" ] && echo "$a" && break; done)
    [ -n "$APP" ] && cat "$(dirname "$APP")/Documents/ug-probe.jsonl" 2>/dev/null' > "$OUT"

echo "$(wc -l < "$OUT" | tr -d ' ') lines -> $OUT"
