#!/usr/bin/env bash
# Drive UG Revival on the device for testing. Needs a debug build
# (make UGDEBUG=1, then ./deploy.sh) and /usr/bin/uglaunch (tools/uglaunch).
#
#   ./ugtest.sh <device-ip> step [step ...]
#
# Steps:
#   launch            kill and relaunch Ultimate Guitar
#   wait SECONDS      pause
#   anything else     a harness command, run inside the app:
#                     shot NAME | tab N | rotate p|u|l|r | type TEXT |
#                     button TITLE | row N [SECTION] | back | dump |
#                     tables | selfcheck | shell | css | recent |
#                     readpos | cache [prune] | stress [N] |
#                     focus | ivar NAME
#
# Example:
#   ./ugtest.sh 192.168.100.130 launch "wait 6" "shot home" "rotate l" "wait 2" "shot home-l"
#
# Screenshots land in ./shots/ (gitignored: they can contain tab text).
# Command results are in the probe log: ./pull-log.sh <ip>.
# Steps must not contain single quotes.

set -uo pipefail
IP="${1:?usage: ./ugtest.sh <device-ip> step...}"; shift
PW="${PW:-alpine}"
DIR="$(cd "$(dirname "$0")" && pwd)"
SHOTS="$DIR/shots"
SSH_OPTS=(
  -o KexAlgorithms=+diffie-hellman-group1-sha1,diffie-hellman-group14-sha1
  -o HostKeyAlgorithms=+ssh-rsa -o PubkeyAcceptedKeyTypes=+ssh-rsa
  -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null
  -o ConnectTimeout=10 -o LogLevel=QUIET
)
rsh() { sshpass -p "$PW" ssh "${SSH_OPTS[@]}" "root@${IP}" "$@"; }
rcp() { sshpass -p "$PW" scp -O "${SSH_OPTS[@]}" "$@"; }

APP="$(rsh 'for a in /var/mobile/Applications/*/Tabs.app; do [ -d "$a" ] && echo "$a" && break; done' | tr -d '\r')"
[ -n "$APP" ] || { echo "Ultimate Guitar not installed" >&2; exit 1; }
DOCS="$(dirname "$APP")/Documents"

# One remote script, so waits happen on the device.
script="rm -f '$DOCS'/ug-shot-*.png '$DOCS/ug-cmd.txt'"
for step in "$@"; do
  case "$step" in
    launch)  script+="; killall -9 Tabs 2>/dev/null; sleep 1; uglaunch com.ultimateguitar.tabs100" ;;
    wait\ *) script+="; sleep ${step#wait }" ;;
    # Appended, not overwritten: a slow screen (a huge tab can keep the main
    # thread busy for 15+ s on an iPad 2) must not drop queued steps.
    *)       script+="; printf '%s\n' '$step' >> '$DOCS/ug-cmd.txt'; chown mobile:mobile '$DOCS/ug-cmd.txt' 2>/dev/null; sleep 1" ;;
  esac
done
rsh "$script"

mkdir -p "$SHOTS"
for f in $(rsh "cd '$DOCS' && ls ug-shot-*.png 2>/dev/null" | tr -d '\r'); do
  rcp "root@${IP}:$DOCS/$f" "$SHOTS/${f#ug-shot-}"
  # The capture is the raw portrait framebuffer: turn landscape shots upright.
  # Name landscape shots *-l (landscape left) or *-r (landscape right).
  case "$f" in
    *-l.png) sips -r 270 "$SHOTS/${f#ug-shot-}" >/dev/null ;;
    *-r.png) sips -r 90  "$SHOTS/${f#ug-shot-}" >/dev/null ;;
  esac
done
ls -1 "$SHOTS" 2>/dev/null | sed 's/^/shot: /'
