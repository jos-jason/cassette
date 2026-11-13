#!/usr/bin/env bash
# Runs `flutter test`. Flutter's test runner breaks when the project path
# contains an apostrophe (it writes the path into generated Dart code
# unescaped), so in that case this mirrors the project to a temp folder
# and runs the tests there.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
if [[ "$root" != *"'"* ]]; then
  cd "$root" && exec flutter test "$@"
fi
mirror="${TMPDIR:-/tmp}/cassette-flutter-test"
rsync -a --delete --exclude build --exclude .dart_tool "$root/" "$mirror/"
cd "$mirror"
status=0
flutter test "$@" || status=$?
# With --update-goldens the new images land in the mirror; bring them back.
if [[ " $* " == *" --update-goldens "* ]]; then
  rsync -a --include '*/' --include 'goldens/*.png' --exclude '*' "$mirror/test/" "$root/test/"
fi
exit $status
