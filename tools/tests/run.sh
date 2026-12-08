#!/bin/sh
# Builds and runs the tests on this Mac: the tweak's own pure logic, taken
# from tweak/src as it is. No device and no app are needed.
#
#   tools/tests/run.sh
#
# Needs python3 and Xcode's command line tools (clang).
set -e
DIR="$(cd "$(dirname "$0")" && pwd)"
python3 "$DIR/extract.py"
clang -fobjc-arc -Wno-deprecated-declarations -framework Foundation \
      "$DIR/build/tests.m" -o "$DIR/build/tests"
"$DIR/build/tests"
