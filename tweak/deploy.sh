#!/usr/bin/env bash
# Deploy UG Revival to a jailbroken iOS 6 device over SSH.
#
#   ./deploy.sh <device-ip> [user] [password]     # install dylib + fixtures
#   ./deploy.sh --remove <device-ip> [user] [password]
#   ./pull-log.sh <device-ip>                      # fetch the probe log
#
# Safety rules carried over from imdb-revival:
#   1. A dylib with no filter plist loads into every process, SpringBoard
#      included, and drops the device into safe mode. So the filter plist is
#      written first and the pair is verified afterwards, with rollback.
#   2. The filter limits the dylib to the UG app, so no respring is needed:
#      killing the app is enough. SpringBoard is never touched.
#   3. The dylib must carry LC_CODE_SIGNATURE or iOS 6 SIGILLs the app.
#
# Theos rejects paths with spaces. Build through a space-free symlink:
#   ln -sfn "$PWD" /tmp/ugtweak && (cd /tmp/ugtweak && make)

set -uo pipefail

MODE=install
if [ "${1:-}" = "--remove" ]; then MODE=remove; shift; fi
IP="${1:?usage: ./deploy.sh [--remove] <device-ip> [user] [password]}"
USER_="${2:-root}"
PW="${3:-alpine}"

DIR="$(cd "$(dirname "$0")" && pwd)"
NAME="UGRevival"
BID="com.ultimateguitar.tabs100"
DYLIB="$DIR/.theos/obj/debug/$NAME.dylib"
# SpringBoard part (iPad mode for the iPhone-only app). It loads only into
# SpringBoard, so a new build takes effect after the next respring, which this
# script never does on its own.
SB_NAME="UGRevivalSB"
SB_DYLIB="$DIR/.theos/obj/debug/$SB_NAME.dylib"
DEST="/Library/MobileSubstrate/DynamicLibraries"
FIXTURES_SRC="$DIR/layout/Library/UGRevival/fixtures"
FIXTURES_DEST="/Library/UGRevival/fixtures"

# iOS 6's OpenSSH only offers legacy key exchange and host-key algorithms.
# Remote commands avoid head/tail: some devices (an iPhone 4S here) lack them.
SSH_OPTS=(
  -o KexAlgorithms=+diffie-hellman-group1-sha1,diffie-hellman-group14-sha1
  -o HostKeyAlgorithms=+ssh-rsa
  -o PubkeyAcceptedKeyTypes=+ssh-rsa
  -o StrictHostKeyChecking=no
  -o UserKnownHostsFile=/dev/null
  -o ConnectTimeout=10
  -o LogLevel=QUIET
)
rsh() { sshpass -p "$PW" ssh "${SSH_OPTS[@]}" "${USER_}@${IP}" "$@"; }
rcp() { sshpass -p "$PW" scp -O "${SSH_OPTS[@]}" "$@"; }

pair_ok() {
  rsh "[ -s '$DEST/$NAME.dylib' ] && [ -s '$DEST/$NAME.plist' ] && grep -q '$BID' '$DEST/$NAME.plist'"
}

kill_app() { rsh 'killall -9 Tabs 2>/dev/null; true'; }

if [ "$MODE" = "remove" ]; then
  STAMP="$(date +%Y%m%d-%H%M%S)"
  rsh "mkdir -p /tmp/ugrevival-removed-$STAMP;
       for f in '$DEST/$NAME.dylib' '$DEST/$NAME.plist' '$DEST/UGRevivalSB.dylib' '$DEST/UGRevivalSB.plist'; do
         [ -e \"\$f\" ] && mv \"\$f\" /tmp/ugrevival-removed-$STAMP/ && echo \"moved \$f\";
       done; true"
  kill_app
  echo "removed (backup in /tmp/ugrevival-removed-$STAMP on the device)"
  exit 0
fi

[ -f "$DYLIB" ] || { echo "no dylib: build first" >&2; exit 1; }
otool -l "$DYLIB" | grep -q LC_CODE_SIGNATURE || ldid -S "$DYLIB"
otool -l "$DYLIB" | grep -q LC_CODE_SIGNATURE || { echo "REFUSING: dylib unsigned" >&2; exit 8; }

echo "== device =="
rsh 'sysctl -n hw.model; for a in /var/mobile/Applications/*/Tabs.app; do [ -d "$a" ] && echo "$a" && break; done' || exit 1

STAMP="$(date +%Y%m%d-%H%M%S)"
BACK="/tmp/ugrevival-backup-$STAMP"
rsh "mkdir -p '$BACK'; for f in '$DEST/$NAME.dylib' '$DEST/$NAME.plist'; do
       [ -e \"\$f\" ] && cp -p \"\$f\" '$BACK/'; done; true" || { echo "backup failed" >&2; exit 5; }

restore_backup() {
  rsh "for f in '$NAME.dylib' '$NAME.plist'; do
         if [ -f \"$BACK/\$f\" ]; then cp -p \"$BACK/\$f\" \"$DEST/\$f\"; else rm -f \"$DEST/\$f\"; fi;
       done"
}

echo "== fixtures =="
rsh "mkdir -p '$FIXTURES_DEST'" || exit 3
rcp "$FIXTURES_SRC"/*.xml "${USER_}@${IP}:$FIXTURES_DEST/" || { echo "fixture copy failed" >&2; exit 3; }
rsh "chmod 644 '$FIXTURES_DEST'/*.xml; ls '$FIXTURES_DEST'"

echo "== install (filter plist first) =="
rcp "$DIR/$NAME.plist" "${USER_}@${IP}:$DEST/$NAME.plist" || { echo "plist copy failed" >&2; exit 3; }
rcp "$DYLIB" "${USER_}@${IP}:$DEST/$NAME.dylib" || { echo "dylib copy failed, rolling back" >&2; restore_backup; exit 3; }
rsh "chown root:wheel '$DEST/$NAME.dylib' '$DEST/$NAME.plist'; chmod 755 '$DEST/$NAME.dylib'; chmod 644 '$DEST/$NAME.plist'"

if [ -f "$SB_DYLIB" ]; then
  otool -l "$SB_DYLIB" | grep -q LC_CODE_SIGNATURE || ldid -S "$SB_DYLIB"
  rcp "$DIR/$SB_NAME.plist" "${USER_}@${IP}:$DEST/$SB_NAME.plist" &&
  rcp "$SB_DYLIB" "${USER_}@${IP}:$DEST/$SB_NAME.dylib" &&
  rsh "chown root:wheel '$DEST/$SB_NAME.dylib' '$DEST/$SB_NAME.plist'; chmod 755 '$DEST/$SB_NAME.dylib'; chmod 644 '$DEST/$SB_NAME.plist'; grep -q com.apple.springboard '$DEST/$SB_NAME.plist'" ||
    { echo "SpringBoard part failed to install; removing it" >&2; rsh "rm -f '$DEST/$SB_NAME.dylib' '$DEST/$SB_NAME.plist'"; }
  echo "SpringBoard part installed: respring once for it to take effect"
fi

if pair_ok; then
  echo "verified: dylib + filter plist present"
else
  echo "VERIFY FAILED: rolling back" >&2
  restore_backup
  exit 7
fi

# Fresh log per deploy.
rsh 'rm -f /var/mobile/Applications/*/Documents/ug-probe.jsonl'
kill_app
echo "installed. Open Ultimate Guitar on the device, then run ./pull-log.sh $IP"
